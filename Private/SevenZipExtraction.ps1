function Invoke-SevenZipSinglePass
{
    <#
    .SYNOPSIS
    Pre-inspects and extracts a single archive layer via 7-Zip with entry count, size, symlink, and Zip-Slip checks.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter(Mandatory = $true)]
        [string]$DestinationDirectory,

        [Parameter(Mandatory = $true)]
        [string]$SevenZipExe,

        [Parameter(Mandatory = $true)]
        [string]$FormatLabel,

        [Parameter(Mandatory = $true)]
        [int]$MaxEntryCount,

        [Parameter(Mandatory = $true)]
        [long]$MaxTotalBytes,

        [Parameter()]
        [switch]$ListOnly
    )

    # Step 1: Pre-inspect archive entries using 7z technical listing ('l -slt')
    $listArgs = @('l', '-slt', '-p-', '-bd', '--', $ArchivePath)
    $listOutput = & $SevenZipExe @listArgs 2>&1
    $listExitCode = $LASTEXITCODE

    if ($listExitCode -ne 0)
    {
        $joinedOut = ($listOutput | ForEach-Object { "$_" }) -join [Environment]::NewLine
        if ($joinedOut -match 'Wrong password|Encrypted|Can not open encrypted archive')
        {
            throw [System.InvalidOperationException]::new(
                    "$FormatLabel archive '$ArchivePath' is encrypted/password-protected. Encrypted archives are not supported."
            )
        }
        throw [System.IO.InvalidDataException]::new(
                "7-Zip failed to inspect $FormatLabel archive '$ArchivePath' (Exit code: $listExitCode). Output: $joinedOut"
        )
    }

    $inHeader = $true
    $entryCount = 0
    $discoveredEntries = [System.Collections.Generic.List[PSCustomObject]]::new()
    [long]$cumulativeBytes = 0
    $currentEntry = $null

    $flushCurrentEntry = {
        if ($null -ne $currentEntry)
        {
            if (-not $currentEntry.IsDir -and $null -ne $currentEntry.Size)
            {
                [long]$sizeVal = $currentEntry.Size
                $cumulativeBytes += $sizeVal
                if ($cumulativeBytes -gt $MaxTotalBytes)
                {
                    $limitMB = [Math]::Round($MaxTotalBytes / 1MB, 2)
                    throw [System.InvalidOperationException]::new(
                            "$FormatLabel archive cumulative uncompressed size exceeds the configured safety limit of $limitMB MB (-MaxTotalSizeMB)."
                    )
                }

                $entryRelPath = if ( [string]::IsNullOrWhiteSpace($currentEntry.Path))
                {
                    [System.IO.Path]::GetFileNameWithoutExtension($ArchivePath)
                }
                else
                {
                    $currentEntry.Path.Replace('\', '/')
                }

                $discoveredEntries.Add([PSCustomObject]@{
                    RelativePath = $entryRelPath
                    SizeBytes = $sizeVal
                    IsReparse = $false
                })
            }

            $currentEntry = $null
        }
    }

    foreach ($lineObj in $listOutput)
    {
        $line = "$lineObj".Trim()
        if ($line -eq '----------')
        {
            $inHeader = $false
            continue
        }
        if ($inHeader)
        {
            continue
        }

        if ( [string]::IsNullOrWhiteSpace($line))
        {
            . $flushCurrentEntry
            continue
        }

        if ($line -match '^Path\s*=\s*(.*)$')
        {
            . $flushCurrentEntry

            $entryPath = $Matches[1].Trim()
            $entryCount++

            if ($entryCount -gt $MaxEntryCount)
            {
                throw [System.InvalidOperationException]::new(
                        "$FormatLabel archive entry count exceeds the configured safety limit of $MaxEntryCount entries (-MaxEntryCount)."
                )
            }

            # Single-stream formats (.gz, .bz2, .xz, .zst) without embedded filenames may report an empty Path or default to base name
            $isRootDot = ($entryPath -eq '.' -or $entryPath -eq './' -or $entryPath -eq '.\')
            if (-not [string]::IsNullOrWhiteSpace($entryPath) -and -not $isRootDot)
            {
                if (-not (Test-ChildPathSafe -RootDirectory $DestinationDirectory -CandidateRelativePath $entryPath))
                {
                    throw [System.Security.SecurityException]::new(
                            "Security violation: $FormatLabel archive entry '$entryPath' attempts path traversal or contains an unsafe path."
                    )
                }
            }

            $currentEntry = @{
                Path = $entryPath
                IsDir = $isRootDot
                Size = $null
            }
        }
        elseif ($null -ne $currentEntry)
        {
            if ($line -match '^Folder\s*=\s*\+$')
            {
                $currentEntry.IsDir = $true
            }
            elseif ($line -match '^Encrypted\s*=\s*\+$')
            {
                throw [System.InvalidOperationException]::new(
                        "$FormatLabel archive entry '$( $currentEntry.Path )' is encrypted. Encrypted $FormatLabel archives are not supported."
                )
            }
            elseif ($line -match '^Attributes\s*=\s*(.+)$')
            {
                $attr = $Matches[1].Trim()
                # Reject symbolic links / reparse points inside archives
                if ($attr -match 'l|L')
                {
                    throw [System.Security.SecurityException]::new(
                            "Security violation: $FormatLabel archive entry '$( $currentEntry.Path )' is a symbolic link or reparse point."
                    )
                }
                # Detect directory entries in formats (such as .7z) that omit 'Folder = +'
                if ($attr -cmatch '^D' -or $attr -cmatch '(^|\s)d[rwxstST-]{9}')
                {
                    $currentEntry.IsDir = $true
                }
            }
            elseif ($line -match '^Mode\s*=\s*(.+)$')
            {
                $mode = $Matches[1].Trim()
                if ($mode -cmatch '^l')
                {
                    throw [System.Security.SecurityException]::new(
                            "Security violation: $FormatLabel archive entry '$( $currentEntry.Path )' is a symbolic link (Mode: $mode)."
                    )
                }
                if ($mode -cmatch '^d')
                {
                    $currentEntry.IsDir = $true
                }
            }
            elseif ($line -match '^Symbolic\s*Link\s*=\s*(.+)$')
            {
                $symTarget = $Matches[1].Trim()
                if (-not [string]::IsNullOrWhiteSpace($symTarget))
                {
                    throw [System.Security.SecurityException]::new(
                            "Security violation: $FormatLabel archive entry '$( $currentEntry.Path )' is a symbolic link targeting '$symTarget'."
                    )
                }
            }
            elseif ($line -match '^Size\s*=\s*(\d+)$')
            {
                $currentEntry.Size = [long]$Matches[1]
            }
        }
    }

    . $flushCurrentEntry

    if ($ListOnly)
    {
        return $discoveredEntries
    }

    # Step 2: Extract safely into the destination directory
    $outArg = "-o$DestinationDirectory"
    $extractArgs = @('x', '-y', '-p-', '-bd', '-snl-', $outArg, '--', $ArchivePath)
    $extractOutput = & $SevenZipExe @extractArgs 2>&1
    $extractExitCode = $LASTEXITCODE

    if ($extractExitCode -ne 0)
    {
        $joinedOut = ($extractOutput | ForEach-Object { "$_" }) -join [Environment]::NewLine
        if ($joinedOut -match 'Wrong password|Encrypted|Can not open encrypted archive|Data Error in encrypted file')
        {
            throw [System.InvalidOperationException]::new(
                    "$FormatLabel archive '$ArchivePath' is encrypted/password-protected. Encrypted archives are not supported."
            )
        }
        throw [System.IO.InvalidDataException]::new(
                "7-Zip extraction failed for $FormatLabel archive '$ArchivePath' with exit code $extractExitCode. Details: $joinedOut"
        )
    }

    # Step 3: Post-extraction verification (guards against stream formats where uncompressed size was unknown before extraction)
    $extractedFiles = @(Get-ChildItem -LiteralPath $DestinationDirectory -File -Recurse -Force -ErrorAction Stop)
    if ($extractedFiles.Count -gt $MaxEntryCount)
    {
        throw [System.InvalidOperationException]::new(
                "$FormatLabel archive extracted file count ($( $extractedFiles.Count )) exceeds the configured safety limit of $MaxEntryCount entries (-MaxEntryCount)."
        )
    }

    [long]$actualExtractedBytes = 0
    foreach ($ef in $extractedFiles)
    {
        $actualExtractedBytes += $ef.Length
        if ($actualExtractedBytes -gt $MaxTotalBytes)
        {
            $limitMB = [Math]::Round($MaxTotalBytes / 1MB, 2)
            throw [System.InvalidOperationException]::new(
                    "$FormatLabel archive decompressed size on disk exceeds the configured safety limit of $limitMB MB (-MaxTotalSizeMB)."
            )
        }
    }
}

function Expand-SevenZipArchiveSafely
{
    <#
    .SYNOPSIS
    Extracts .rar, .7z, .tar, .gz, .tgz, .bz2, .xz, and .zst archives safely using 7-Zip,
    automatically performing a two-stage extraction when a compressed stream wraps a TAR archive.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter(Mandatory = $true)]
        [string]$DestinationDirectory,

        [Parameter()]
        [string]$SevenZipPath,

        [Parameter(Mandatory = $true)]
        [hashtable]$FormatInfo,

        [Parameter(Mandatory = $true)]
        [int]$MaxEntryCount,

        [Parameter(Mandatory = $true)]
        [long]$MaxTotalBytes,

        [Parameter()]
        [switch]$ListOnly
    )

    $formatLabel = $FormatInfo.Format
    $sevenZipExe = Find-SevenZipExecutable -ExplicitPath $SevenZipPath
    if ( [string]::IsNullOrWhiteSpace($sevenZipExe))
    {
        throw [System.InvalidOperationException]::new(
                "$formatLabel archive extraction requires 7-Zip (7z.exe), which was not found on PATH or in standard installation directories. Install 7-Zip from https://www.7-zip.org/ or provide its path via -SevenZipPath."
        )
    }

    if (-not $FormatInfo.IsStreamFormat)
    {
        # Direct container archive (.rar, .7z, .tar)
        $res = Invoke-SevenZipSinglePass `
            -ArchivePath $ArchivePath `
            -DestinationDirectory $DestinationDirectory `
            -SevenZipExe $sevenZipExe `
            -FormatLabel $formatLabel `
            -MaxEntryCount $MaxEntryCount `
            -MaxTotalBytes $MaxTotalBytes `
            -ListOnly:$ListOnly
        if ($ListOnly)
        {
            return $res
        }
        return
    }

    # Compressed stream format (.gz, .tgz, .bz2, .xz, .zst):
    # Extract outer stream to an isolated staging directory first so we can check if the payload is a TAR archive.
    $stageDir = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("ArchiveLens_StreamStage_" + [guid]::NewGuid().ToString('N'))
    [void][System.IO.Directory]::CreateDirectory($stageDir)

    try
    {
        Invoke-SevenZipSinglePass `
            -ArchivePath $ArchivePath `
            -DestinationDirectory $stageDir `
            -SevenZipExe $sevenZipExe `
            -FormatLabel $formatLabel `
            -MaxEntryCount $MaxEntryCount `
            -MaxTotalBytes $MaxTotalBytes

        $stageFiles = @(Get-ChildItem -LiteralPath $stageDir -File -Recurse -Force -ErrorAction Stop)

        if ($stageFiles.Count -eq 1)
        {
            $innerFile = $stageFiles[0]
            $isInnerTar = (
            $FormatInfo.IsCompoundTar -or
                    $innerFile.Extension.Equals('.tar', [System.StringComparison]::OrdinalIgnoreCase) -or
                    (Test-TarHeaderSignature -FilePath $innerFile.FullName)
            )

            if ($isInnerTar)
            {
                Write-Verbose "Detected inner TAR container '$( $innerFile.Name )' inside $formatLabel stream; performing second-stage TAR extraction..."
                $res = Invoke-SevenZipSinglePass `
                    -ArchivePath $innerFile.FullName `
                    -DestinationDirectory $DestinationDirectory `
                    -SevenZipExe $sevenZipExe `
                    -FormatLabel "$formatLabel (inner TAR)" `
                    -MaxEntryCount $MaxEntryCount `
                    -MaxTotalBytes $MaxTotalBytes `
                    -ListOnly:$ListOnly
                if ($ListOnly)
                {
                    return $res
                }
                return
            }
        }

        $normalizedStageRoot = [System.IO.Path]::GetFullPath($stageDir).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar

        if ($ListOnly)
        {
            $discoveredEntries = [System.Collections.Generic.List[PSCustomObject]]::new()
            foreach ($sf in $stageFiles)
            {
                $rel = $sf.FullName.Substring($normalizedStageRoot.Length).Replace('\', '/')
                $discoveredEntries.Add([PSCustomObject]@{ RelativePath = $rel; SizeBytes = $sf.Length; IsReparse = $false })
            }
            return $discoveredEntries
        }

        # Not a TAR container (e.g., standalone file.txt.gz, script.ps1.xz, data.json.zst):
        # Move decompressed file(s) preserving relative structure into $DestinationDirectory
        foreach ($sf in $stageFiles)
        {
            $rel = $sf.FullName.Substring($normalizedStageRoot.Length)
            if (-not (Test-ChildPathSafe -RootDirectory $DestinationDirectory -CandidateRelativePath $rel))
            {
                throw [System.Security.SecurityException]::new(
                        "Security violation: Decompressed stream entry '$rel' attempts path traversal."
                )
            }
            $targetPath = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($DestinationDirectory, $rel))
            $targetParent = [System.IO.Path]::GetDirectoryName($targetPath)
            if (-not (Test-Path -LiteralPath $targetParent -PathType Container))
            {
                [void][System.IO.Directory]::CreateDirectory($targetParent)
            }
            Move-Item -LiteralPath $sf.FullName -Destination $targetPath -Force -ErrorAction Stop
        }
    }
    finally
    {
        if (Test-Path -LiteralPath $stageDir)
        {
            Remove-Item -LiteralPath $stageDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }
}