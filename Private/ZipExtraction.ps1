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
        [long]$MaxTotalBytes
    )

    $zip = $null
    $discoveredEntries = [System.Collections.Generic.List[PSCustomObject]]::new()
    try
    {
        try
        {
            $zip = [System.IO.Compression.ZipFile]::OpenRead($ArchivePath)
        }
        catch
        {
            throw [System.IO.InvalidDataException]::new(
                    "Failed to open ZIP archive '$ArchivePath'. The file may be corrupt, encrypted, or not a valid ZIP archive. Details: $( $_.Exception.Message )",
                    $_.Exception
            )
        }

        if ($zip.Entries.Count -gt $MaxEntryCount)
        {
            throw [System.InvalidOperationException]::new(
                    "Archive entry count ($( $zip.Entries.Count )) exceeds the configured safety limit of $MaxEntryCount entries (-MaxEntryCount)."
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
                    $dirTarget = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($normalizedRoot,$entryName.Replace('/', [System.IO.Path]::DirectorySeparatorChar)))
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
                $discoveredEntries.Add([PSCustomObject]@{ RelativePath = $entryName.Replace('\', '/'); SizeBytes = $entry.Length; IsReparse = $false })
                continue
            }

            $targetFilePath = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($normalizedRoot,$entryName.Replace('/', [System.IO.Path]::DirectorySeparatorChar)))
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
                        "Failed to extract entry '$entryName' from ZIP archive. The archive may be password-protected or corrupt. Details: $( $_.Exception.Message )",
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