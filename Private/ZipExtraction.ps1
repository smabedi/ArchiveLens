function Test-ZipArchiveEncrypted
{
    <#
    .SYNOPSIS
    Deterministically detects whether a ZIP archive contains any encrypted entries (ZipCrypto or WinZip AES-128/192/256)
    by inspecting Central Directory General Purpose Bit Flags (bit 0 / bit 6) and Compression Method 99 (supports ZIP64).
    Returns $false if the archive is unencrypted or cannot be parsed as a valid ZIP (letting ZipFile.OpenRead report corruption).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath
    )

    $fs = $null
    try
    {
        $fs = [System.IO.File]::Open($ArchivePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        [long]$fileLen = $fs.Length
        if ($fileLen -lt 22L)
        {
            return $false
        }

        # 1. Locate End of Central Directory (EOCD: 0x06054B50) scanning backwards within max comment range (65557 bytes)
        $tailLen = [int][Math]::Min($fileLen, 65557L)
        [long]$tailStart = $fileLen - $tailLen
        [void]$fs.Seek($tailStart, [System.IO.SeekOrigin]::Begin)

        $tailBuf = New-Object byte[] $tailLen
        $offset = 0
        while ($offset -lt $tailLen)
        {
            $read = $fs.Read($tailBuf, $offset, $tailLen - $offset)
            if ($read -le 0) { break }
            $offset += $read
        }
        if ($offset -lt 22)
        {
            return $false
        }

        $eocdOffsetInBuf = -1
        [long]$eocdFilePos = -1L
        for ($i = $offset - 22; $i -ge 0; $i--)
        {
            if ($tailBuf[$i] -eq 0x50 -and $tailBuf[$i + 1] -eq 0x4B -and $tailBuf[$i + 2] -eq 0x05 -and $tailBuf[$i + 3] -eq 0x06)
            {
                $commentLen = [int][BitConverter]::ToUInt16($tailBuf, $i + 20)
                if (($offset - $i - 22) -eq $commentLen)
                {
                    $eocdOffsetInBuf = $i
                    $eocdFilePos = $tailStart + $i
                    break
                }
            }
        }

        if ($eocdOffsetInBuf -lt 0)
        {
            return $false
        }

        [long]$totalEntries = [long][BitConverter]::ToUInt16($tailBuf, $eocdOffsetInBuf + 10)
        [long]$cdSize = [long][BitConverter]::ToUInt32($tailBuf, $eocdOffsetInBuf + 12)
        [long]$cdOffset = [long][BitConverter]::ToUInt32($tailBuf, $eocdOffsetInBuf + 16)

        # 2. Resolve ZIP64 EOCD Locator (0x07064B50) and ZIP64 EOCD (0x06064B50) if standard fields overflow
        if (($totalEntries -eq 0xFFFFL -or $cdSize -eq 0xFFFFFFFFL -or $cdOffset -eq 0xFFFFFFFFL) -and $eocdFilePos -ge 20L)
        {
            [void]$fs.Seek($eocdFilePos - 20L, [System.IO.SeekOrigin]::Begin)
            $locBuf = New-Object byte[] 20
            if ($fs.Read($locBuf, 0, 20) -eq 20 -and
                    $locBuf[0] -eq 0x50 -and $locBuf[1] -eq 0x4B -and $locBuf[2] -eq 0x06 -and $locBuf[3] -eq 0x07)
            {
                [long]$z64Offset = [long][BitConverter]::ToUInt64($locBuf, 8)
                if ($z64Offset -ge 0L -and ($z64Offset + 56L) -le $fileLen)
                {
                    [void]$fs.Seek($z64Offset, [System.IO.SeekOrigin]::Begin)
                    $z64Buf = New-Object byte[] 56
                    if ($fs.Read($z64Buf, 0, 56) -eq 56 -and
                            $z64Buf[0] -eq 0x50 -and $z64Buf[1] -eq 0x4B -and $z64Buf[2] -eq 0x06 -and $z64Buf[3] -eq 0x06)
                    {
                        if ($totalEntries -eq 0xFFFFL) { $totalEntries = [long][BitConverter]::ToUInt64($z64Buf, 32) }
                        if ($cdSize -eq 0xFFFFFFFFL) { $cdSize = [long][BitConverter]::ToUInt64($z64Buf, 40) }
                        if ($cdOffset -eq 0xFFFFFFFFL) { $cdOffset = [long][BitConverter]::ToUInt64($z64Buf, 48) }
                    }
                }
            }
        }

        if ($cdOffset -lt 0L -or $cdSize -lt 0L -or ($cdOffset + $cdSize) -gt $fileLen)
        {
            return $false
        }

        # 3. Inspect Central Directory File Headers (0x02014B50) for encryption bit flags or WinZip AES method 99
        [void]$fs.Seek($cdOffset, [System.IO.SeekOrigin]::Begin)
        [long]$cdEnd = $cdOffset + $cdSize
        $hdr = New-Object byte[] 46
        [long]$entriesScanned = 0L

        while (($fs.Position + 46L) -le $cdEnd -and ($totalEntries -eq 0L -or $entriesScanned -lt $totalEntries))
        {
            if ($fs.Read($hdr, 0, 46) -ne 46)
            {
                break
            }

            if ($hdr[0] -ne 0x50 -or $hdr[1] -ne 0x4B -or $hdr[2] -ne 0x01 -or $hdr[3] -ne 0x02)
            {
                break
            }

            $gpFlags = [int][BitConverter]::ToUInt16($hdr, 8)
            $compMethod = [int][BitConverter]::ToUInt16($hdr, 10)
            if ((($gpFlags -band 0x0001) -ne 0) -or (($gpFlags -band 0x0040) -ne 0) -or ($compMethod -eq 99))
            {
                return $true
            }

            $nameLen = [long][BitConverter]::ToUInt16($hdr, 28)
            $extraLen = [long][BitConverter]::ToUInt16($hdr, 30)
            $entryCommentLen = [long][BitConverter]::ToUInt16($hdr, 32)
            [long]$skip = $nameLen + $extraLen + $entryCommentLen

            if (($fs.Position + $skip) -gt $cdEnd)
            {
                break
            }

            [void]$fs.Seek($skip, [System.IO.SeekOrigin]::Current)
            $entriesScanned++
        }

        return $false
    }
    catch
    {
        return $false
    }
    finally
    {
        if ($null -ne $fs)
        {
            $fs.Dispose()
        }
    }
}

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
        [switch]$NoRootIgnore,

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

        [long]$cumulativeBytes = 0L
        [long]$actualWrittenBytes = 0L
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

            $normalizedRelPath = ConvertTo-ArchiveRelativePath -RelativePath $entryName

            # Skip directory entries (trailing slash/backslash, empty name, or literal '.')
            $isDirectoryEntry = $entryName.EndsWith('/') -or $entryName.EndsWith('\') -or
                    ($entry.Length -eq 0 -and [string]::IsNullOrEmpty($entry.Name)) -or
                    [string]::IsNullOrEmpty($normalizedRelPath) -or
                    $normalizedRelPath -eq '.'

            if ($isDirectoryEntry)
            {
                if (-not $ListOnly -and -not [string]::IsNullOrEmpty($normalizedRelPath) -and $normalizedRelPath -ne '.')
                {
                    $dirTarget = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($normalizedRoot, $normalizedRelPath.Replace('/', [System.IO.Path]::DirectorySeparatorChar)))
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
                $discoveredEntries.Add([PSCustomObject]@{ RelativePath = $normalizedRelPath; SizeBytes = $entry.Length; IsReparse = $false })

                if ($CollectIgnoreFiles)
                {
                    $entryLeafName = [System.IO.Path]::GetFileName($normalizedRelPath)
                    if ((-not $NoRootIgnore -and [string]::Equals($entryLeafName, '.archivelensignore', [System.StringComparison]::OrdinalIgnoreCase)) -or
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

            $targetFilePath = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($normalizedRoot, $normalizedRelPath.Replace('/', [System.IO.Path]::DirectorySeparatorChar)))
            $targetParent = [System.IO.Path]::GetDirectoryName($targetFilePath)
            if (-not (Test-Path -LiteralPath $targetParent -PathType Container))
            {
                [void][System.IO.Directory]::CreateDirectory($targetParent)
            }

            # Extract stream with cumulative bounded copy check (guards against spoofed ZIP header lengths across multiple entries)
            $inStream = $null
            $outStream = $null
            [long]$writtenForEntry = 0L
            try
            {
                $inStream = $entry.Open()
                $outStream = [System.IO.File]::Open($targetFilePath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::Write, [System.IO.FileShare]::None)
                $buffer = New-Object byte[] 65536
                while (($read = $inStream.Read($buffer, 0, $buffer.Length)) -gt 0)
                {
                    $writtenForEntry += $read
                    $actualWrittenBytes += $read
                    if ($actualWrittenBytes -gt $MaxTotalBytes -or ($cumulativeBytes - $entry.Length + $writtenForEntry) -gt $MaxTotalBytes)
                    {
                        $limitMB = [Math]::Round($MaxTotalBytes / 1MB, 2)
                        throw [System.InvalidOperationException]::new(
                                "Decompressed stream size exceeded the safety limit of $limitMB MB (-MaxTotalSizeMB) while extracting '$entryName'."
                        )
                    }
                    $outStream.Write($buffer, 0, $read)
                }

                if ($writtenForEntry -gt $entry.Length)
                {
                    $cumulativeBytes = ($cumulativeBytes - $entry.Length) + $writtenForEntry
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
                        elseif (-not $NoRootIgnore -and [string]::Equals($cand.LeafName, '.archivelensignore', [System.StringComparison]::OrdinalIgnoreCase))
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