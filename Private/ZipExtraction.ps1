function Read-ZipEntryBytesBounded
{
    <#
    .SYNOPSIS
    Reads a ZipArchiveEntry stream into memory up to MaxBytes, guarding against spoofed headers and zip bombs.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.IO.Compression.ZipArchiveEntry]$Entry,

        [Parameter(Mandatory = $true)]
        [long]$MaxBytes
    )

    if ($Entry.Length -gt $MaxBytes)
    {
        return @{
            Bytes     = $null
            ReadError = "Ignore file exceeds maximum allowed size of 1 MB ($($Entry.Length) bytes)."
        }
    }

    $inStream = $null
    $memStream = $null
    try
    {
        $inStream = $Entry.Open()
        $memStream = [System.IO.MemoryStream]::new()
        $buffer = New-Object byte[] 8192
        [long]$totalRead = 0L

        while (($read = $inStream.Read($buffer, 0, $buffer.Length)) -gt 0)
        {
            $totalRead += $read
            if ($totalRead -gt $MaxBytes)
            {
                return @{
                    Bytes     = $null
                    ReadError = 'Ignore file decompressed stream exceeds maximum allowed size of 1 MB.'
                }
            }
            $memStream.Write($buffer, 0, $read)
        }

        return @{
            Bytes     = $memStream.ToArray()
            ReadError = $null
        }
    }
    catch
    {
        return @{
            Bytes     = $null
            ReadError = "Failed to read ignore file stream from ZIP: $($_.Exception.Message)"
        }
    }
    finally
    {
        if ($null -ne $memStream) { $memStream.Dispose() }
        if ($null -ne $inStream) { $inStream.Dispose() }
    }
}

function Expand-ZipArchiveSafely
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter()]
        [switch]$ListOnly,

        [Parameter(Mandatory = $true)]
        [string]$DestinationDirectory,

        [Parameter(Mandatory = $true)]
        [int]$MaxEntryCount,

        [Parameter(Mandatory = $true)]
        [long]$MaxTotalBytes,

        [Parameter()]
        [switch]$CollectIgnoreFiles,

        [Parameter()]
        [switch]$UseGitIgnore,

        [Parameter()]
        [switch]$NoIgnoreFile,

        [Parameter()]
        [AllowNull()]
        [ref]$CollectedIgnoreEntriesRef
    )

    $zip = $null
    $discoveredEntries = [System.Collections.Generic.List[PSCustomObject]]::new()
    $ignoreCandidates = [System.Collections.Generic.List[PSCustomObject]]::new()
    try
    {
        try
        {
            $zip = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
        }
        catch
        {
            throw [System.IO.InvalidDataException]::new(
                    "Failed to open ZIP archive '$ArchivePath'. The file may be corrupt, encrypted, or not a valid ZIP archive. Details: $($_.Exception.Message)",
                    $_.Exception
            )
        }

        if ($zip.Entries.Count -gt $MaxEntryCount)
        {
            throw [System.InvalidOperationException]::new(
                    "Archive entry count ($($zip.Entries.Count)) exceeds the configured safety limit of $MaxEntryCount entries (-MaxEntryCount)."
            )
        }

        [long]$cumulativeBytes = 0
        $normalizedRoot = [System.IO.Path]::GetFullPath($DestinationDirectory).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar

        foreach ($entry in $zip.Entries)
        {
            $entryName = $entry.FullName

            if (-not (Test-ChildPathSafe -RootDirectory $DestinationDirectory -CandidateRelativePath $entryName))
            {
                throw [System.Security.SecurityException]::new(
                        "Security violation: Archive entry '$entryName' attempts path traversal or contains an unsafe path outside the extraction root."
                )
            }

            # Skip directory entries (entries ending with / or \)
            if ($entryName.EndsWith('/') -or $entryName.EndsWith('\') -or ($entry.Length -eq 0 -and [string]::IsNullOrEmpty($entry.Name)))
            {
                if (-not $ListOnly)
                {
                    $dirTarget = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($normalizedRoot, $entryName.Replace('/', [System.IO.Path]::DirectorySeparatorChar)))
                    if (-not (Test-Path -LiteralPath $dirTarget -PathType Container))
                    {
                        [void][System.IO.Directory]::CreateDirectory($dirTarget)
                    }
                }
                continue
            }

            $cumulativeBytes += $entry.Length
            if ($cumulativeBytes -gt $MaxTotalBytes)
            {
                $limitMB = [Math]::Round($MaxTotalBytes / 1MB, 2)
                throw [System.InvalidOperationException]::new(
                        "Archive cumulative uncompressed size exceeds the configured safety limit of $limitMB MB (-MaxTotalSizeMB)."
                )
            }

            if ($ListOnly)
            {
                $normalizedRelPath = ConvertTo-ArchiveRelativePath -RelativePath $entryName
                $discoveredEntries.Add([PSCustomObject]@{ RelativePath = $normalizedRelPath; SizeBytes = $entry.Length; IsReparse = $false })

                if ($CollectIgnoreFiles)
                {
                    $entryLeafName = [System.IO.Path]::GetFileName($normalizedRelPath)
                    if ((-not $NoIgnoreFile -and [string]::Equals($entryLeafName, '.archivelensignore', [System.StringComparison]::OrdinalIgnoreCase)) -or
                            ($UseGitIgnore -and [string]::Equals($entryLeafName, '.gitignore', [System.StringComparison]::OrdinalIgnoreCase) -and $normalizedRelPath -notmatch '(^|/)\.git(/|$)'))
                    {
                        $ignoreCandidates.Add([PSCustomObject]@{
                            RelativePath = $normalizedRelPath
                            LeafName     = $entryLeafName
                            ZipEntry     = $entry
                        })
                    }
                }
                continue
            }

            $targetFilePath = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($normalizedRoot, $entryName.Replace('/', [System.IO.Path]::DirectorySeparatorChar)))
            $targetParent = [System.IO.Path]::GetDirectoryName($targetFilePath)
            if (-not (Test-Path -LiteralPath $targetParent -PathType Container))
            {
                [void][System.IO.Directory]::CreateDirectory($targetParent)
            }

            # Extract stream with bounded copy check (guards against spoofed ZIP header lengths)
            $inStream = $null
            $outStream = $null
            try
            {
                $inStream = $entry.Open()
                $outStream = [System.IO.File]::Open($targetFilePath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
                $buffer = New-Object byte[] 65536
                [long]$writtenForEntry = 0
                while (($read = $inStream.Read($buffer, 0, $buffer.Length)) -gt 0)
                {
                    $writtenForEntry += $read
                    if (($cumulativeBytes - $entry.Length + $writtenForEntry) -gt $MaxTotalBytes)
                    {
                        $limitMB = [Math]::Round($MaxTotalBytes / 1MB, 2)
                        throw [System.InvalidOperationException]::new(
                                "Decompressed stream size exceeded the safety limit of $limitMB MB (-MaxTotalSizeMB) while extracting '$entryName'."
                        )
                    }
                    $outStream.Write($buffer, 0, $read)
                }
            }
            catch [System.InvalidOperationException]
            {
                throw
            }
            catch
            {
                throw [System.IO.InvalidDataException]::new(
                        "Failed to extract entry '$entryName' from ZIP archive. The archive may be password-protected or corrupt. Details: $($_.Exception.Message)",
                        $_.Exception
                )
            }
            finally
            {
                if ($null -ne $outStream)
                {
                    $outStream.Dispose()
                }
                if ($null -ne $inStream)
                {
                    $inStream.Dispose()
                }
            }
        }

        if ($ListOnly)
        {
            if ($CollectIgnoreFiles -and $null -ne $CollectedIgnoreEntriesRef)
            {
                $collectedIgnore = [System.Collections.Generic.List[PSCustomObject]]::new()
                if ($ignoreCandidates.Count -gt 0)
                {
                    $allRelPaths = [string[]]@($discoveredEntries | ForEach-Object { $_.RelativePath })
                    $singleRootPrefix = Get-ArchiveSingleRootPrefix -RelativePaths $allRelPaths

                    $rootArchiveIgnore = $null
                    $wrappedArchiveIgnore = $null

                    foreach ($cand in $ignoreCandidates)
                    {
                        if ($UseGitIgnore -and [string]::Equals($cand.LeafName, '.gitignore', [System.StringComparison]::OrdinalIgnoreCase))
                        {
                            $slashIdx = $cand.RelativePath.LastIndexOf([char]'/')
                            $baseDir = if ($slashIdx -gt 0) { $cand.RelativePath.Substring(0, $slashIdx) } else { '' }
                            $readRes = Read-ZipEntryBytesBounded -Entry $cand.ZipEntry -MaxBytes $script:MaxIgnoreFileBytes
                            $collectedIgnore.Add([PSCustomObject]@{
                                RelativePath = $cand.RelativePath
                                BaseDir      = $baseDir
                                SourceType   = 'GitIgnore'
                                Bytes        = $readRes.Bytes
                                ReadError    = $readRes.ReadError
                            })
                        }
                        elseif (-not $NoIgnoreFile -and [string]::Equals($cand.LeafName, '.archivelensignore', [System.StringComparison]::OrdinalIgnoreCase))
                        {
                            if ([string]::Equals($cand.RelativePath, '.archivelensignore', [System.StringComparison]::OrdinalIgnoreCase))
                            {
                                $rootArchiveIgnore = $cand
                            }
                            elseif (-not [string]::IsNullOrWhiteSpace($singleRootPrefix) -and
                                    [string]::Equals($cand.RelativePath, "$singleRootPrefix/.archivelensignore", [System.StringComparison]::OrdinalIgnoreCase))
                            {
                                $wrappedArchiveIgnore = $cand
                            }
                        }
                    }

                    $chosenArchiveIgnore = if ($null -ne $rootArchiveIgnore) { $rootArchiveIgnore } else { $wrappedArchiveIgnore }
                    if ($null -ne $chosenArchiveIgnore)
                    {
                        $ignoreBaseDir = if ($null -ne $rootArchiveIgnore) { '' } else { $singleRootPrefix }
                        $readRes = Read-ZipEntryBytesBounded -Entry $chosenArchiveIgnore.ZipEntry -MaxBytes $script:MaxIgnoreFileBytes
                        $collectedIgnore.Add([PSCustomObject]@{
                            RelativePath = $chosenArchiveIgnore.RelativePath
                            BaseDir      = $ignoreBaseDir
                            SourceType   = 'ArchiveIgnore'
                            Bytes        = $readRes.Bytes
                            ReadError    = $readRes.ReadError
                        })
                    }
                }

                $CollectedIgnoreEntriesRef.Value = $collectedIgnore.ToArray()
            }

            return $discoveredEntries
        }
    }
    finally
    {
        if ($null -ne $zip)
        {
            $zip.Dispose()
        }
    }
}