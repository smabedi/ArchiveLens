function Format-SevenZipWin32Argument
{
    <#
    .SYNOPSIS
    Quotes a single command-line argument according to Win32 CommandLineToArgvW rules so passwords and paths
    containing spaces, quotes, backslashes, or Unicode characters pass identically on Windows PowerShell 5.1 and PowerShell 7+.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Value
    )

    if ($Value.Length -eq 0)
    {
        return '""'
    }

    if ($Value.IndexOfAny([char[]]@(' ', "`t", "`n", "`v", '"')) -lt 0)
    {
        return $Value
    }

    $sb = [System.Text.StringBuilder]::new($Value.Length + 8)
    [void]$sb.Append([char]'"')
    $backslashes = 0

    for ($i = 0; $i -lt $Value.Length; $i++)
    {
        $ch = $Value[$i]
        if ($ch -eq [char]'\')
        {
            $backslashes++
        }
        elseif ($ch -eq [char]'"')
        {
            if ($backslashes -gt 0)
            {
                [void]$sb.Append([char]'\', $backslashes * 2)
                $backslashes = 0
            }
            [void]$sb.Append('\"')
        }
        else
        {
            if ($backslashes -gt 0)
            {
                [void]$sb.Append([char]'\', $backslashes)
                $backslashes = 0
            }
            [void]$sb.Append($ch)
        }
    }

    if ($backslashes -gt 0)
    {
        [void]$sb.Append([char]'\', $backslashes * 2)
    }

    [void]$sb.Append([char]'"')
    return $sb.ToString()
}

function Test-SevenZipEncryptionErrorText
{
    <#
    .SYNOPSIS
    Detects whether captured 7-Zip error output indicates an encrypted archive or incorrect password.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$OutputText,

        [Parameter()]
        [bool]$PasswordWasSupplied = $false
    )

    if ([string]::IsNullOrWhiteSpace($OutputText))
    {
        return $false
    }

    if ($OutputText -match '(?i)(Wrong password|Can\s?not open encrypted archive|Data Error in encrypted file|CRC Failed in encrypted file|Encrypted)')
    {
        return $true
    }

    if ($PasswordWasSupplied -and ($OutputText -match '(?i)Headers Error'))
    {
        return $true
    }

    return $false
}

function New-ArchiveLensCryptoException
{
    <#
    .SYNOPSIS
    Creates a CryptographicException tagged with an internal ArchiveLensReason sentinel ('PasswordRequired' or 'WrongPassword')
    so callers can distinguish interactive prompt triggers from fatal wrong-password errors.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Message,

        [Parameter(Mandatory = $true)]
        [ValidateSet('PasswordRequired', 'WrongPassword')]
        [string]$Reason
    )

    $ex = [System.Security.Cryptography.CryptographicException]::new($Message)
    $ex.Data['ArchiveLensReason'] = $Reason
    return $ex
}

function Invoke-SevenZipProcess
{
    <#
    .SYNOPSIS
    Executes 7z.exe directly via System.Diagnostics.Process with UTF-8 stdout/stderr capture, closed stdin (deadlock-proof),
    Win32-safe argument quoting, minimal plaintext password lifetime, and output scrubbing.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SevenZipExe,

        [Parameter(Mandatory = $true)]
        [string[]]$PrefixArguments,

        [Parameter(Mandatory = $true)]
        [string[]]$SuffixArguments,

        [Parameter()]
        [AllowNull()]
        [System.Security.SecureString]$Password = $null
    )

    $utf8NoBom = [System.Text.UTF8Encoding]::new($false)

    $executeWithPlainPassword = {
        param([string]$plainPw)

        $allArgs = [System.Collections.Generic.List[string]]::new()
        foreach ($arg in $PrefixArguments) { $allArgs.Add($arg) }

        if ($null -ne $plainPw)
        {
            $allArgs.Add("-p$plainPw")
        }
        else
        {
            $allArgs.Add('-p-')
        }

        foreach ($arg in $SuffixArguments) { $allArgs.Add($arg) }

        $quotedParts = [System.Collections.Generic.List[string]]::new($allArgs.Count)
        foreach ($item in $allArgs)
        {
            $quotedParts.Add((Format-SevenZipWin32Argument -Value $item))
        }
        $argumentLine = $quotedParts -join ' '

        $proc = $null
        try
        {
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = $SevenZipExe
            $psi.Arguments = $argumentLine
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true
            $psi.RedirectStandardInput = $true
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.StandardOutputEncoding = $utf8NoBom
            $psi.StandardErrorEncoding = $utf8NoBom

            $proc = [System.Diagnostics.Process]::Start($psi)
            try { $proc.StandardInput.Close() } catch { }

            $outTask = $proc.StandardOutput.ReadToEndAsync()
            $errTask = $proc.StandardError.ReadToEndAsync()
            $proc.WaitForExit()

            $stdOut = $outTask.GetAwaiter().GetResult()
            $stdErr = $errTask.GetAwaiter().GetResult()
            $exitCode = [int]$proc.ExitCode

            $scrubbedOut = Remove-ArchiveLensSensitiveText -Text $stdOut -SecretValue $plainPw
            $scrubbedErr = Remove-ArchiveLensSensitiveText -Text $stdErr -SecretValue $plainPw
            $combined = if ([string]::IsNullOrWhiteSpace($scrubbedErr))
            {
                $scrubbedOut
            }
            elseif ([string]::IsNullOrWhiteSpace($scrubbedOut))
            {
                $scrubbedErr
            }
            else
            {
                $scrubbedOut + [Environment]::NewLine + $scrubbedErr
            }

            return @{
                ExitCode = $exitCode
                StdOut   = $scrubbedOut
                StdErr   = $scrubbedErr
                Combined = $combined
            }
        }
        finally
        {
            $argumentLine = $null
            $quotedParts = $null
            $allArgs = $null
            if ($null -ne $proc)
            {
                $proc.Dispose()
            }
        }
    }

    if ($null -ne $Password -and $Password.Length -gt 0)
    {
        return (Invoke-WithUnprotectedSecret -Secret $Password -Action $executeWithPlainPassword)
    }

    return (& $executeWithPlainPassword $null)
}

function Invoke-SevenZipSinglePass
{
    <#
    .SYNOPSIS
    Pre-inspects and extracts a single archive layer via 7-Zip with entry count, size, symlink, Zip-Slip,
    and graceful encrypted-archive handling (both content-encrypted and header-encrypted archives).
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
        [switch]$ListOnly,

        [Parameter()]
        [AllowNull()]
        [System.Security.SecureString]$Password = $null,

        [Parameter()]
        [AllowNull()]
        [hashtable]$EncryptionState = $null
    )

    $hasPassword = ($null -ne $Password -and $Password.Length -gt 0)
    $isHeaderEncrypted = $false
    $hasEncryptedEntries = $false

    # 1. Pre-inspect archive entries using 7z technical listing ('l -slt') with unencrypted-first probing
    $listResult = Invoke-SevenZipProcess `
        -SevenZipExe $SevenZipExe `
        -PrefixArguments @('l', '-slt', '-sccUTF-8') `
        -SuffixArguments @('-bd', '--', $ArchivePath) `
        -Password $null

    if ($listResult.ExitCode -ne 0)
    {
        if (Test-SevenZipEncryptionErrorText -OutputText $listResult.Combined -PasswordWasSupplied $false)
        {
            $isHeaderEncrypted = $true
            if ($null -ne $EncryptionState)
            {
                $EncryptionState.IsEncrypted = $true
            }

            if (-not $hasPassword)
            {
                throw (New-ArchiveLensCryptoException `
                    -Message "Archive '$ArchivePath' is encrypted and requires a password." `
                    -Reason 'PasswordRequired')
            }

            $listResult = Invoke-SevenZipProcess `
                -SevenZipExe $SevenZipExe `
                -PrefixArguments @('l', '-slt', '-sccUTF-8') `
                -SuffixArguments @('-bd', '--', $ArchivePath) `
                -Password $Password

            if ($listResult.ExitCode -ne 0)
            {
                if (Test-SevenZipEncryptionErrorText -OutputText $listResult.Combined -PasswordWasSupplied $true)
                {
                    throw (New-ArchiveLensCryptoException `
                        -Message "Decryption failed: Incorrect password provided for archive '$ArchivePath'." `
                        -Reason 'WrongPassword')
                }

                throw [System.IO.InvalidDataException]::new(
                    "7-Zip failed to inspect $FormatLabel archive '$ArchivePath' (Exit code: $($listResult.ExitCode)). Output: $($listResult.Combined)"
                )
            }

            if ($null -ne $EncryptionState)
            {
                $EncryptionState.WasDecrypted = $true
            }
        }
        else
        {
            throw [System.IO.InvalidDataException]::new(
                "7-Zip failed to inspect $FormatLabel archive '$ArchivePath' (Exit code: $($listResult.ExitCode)). Output: $($listResult.Combined)"
            )
        }
    }

    $listLines = $listResult.StdOut -split "\r\n|\n|\r"
    $inHeader = $true
    $entryCount = 0
    $discoveredEntries = [System.Collections.Generic.List[PSCustomObject]]::new()
    [long]$cumulativeBytes = 0
    $currentEntry = $null

    $flushCurrentEntry = {
        if ($null -ne $currentEntry)
        {
            if (-not $currentEntry.IsDir)
            {
                if ($currentEntry.Encrypted)
                {
                    $hasEncryptedEntries = $true
                }

                if ($null -ne $currentEntry.Size)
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

                    $entryRelPath = if ([string]::IsNullOrWhiteSpace($currentEntry.Path))
                    {
                        [System.IO.Path]::GetFileNameWithoutExtension($ArchivePath)
                    }
                    else
                    {
                        ConvertTo-ArchiveRelativePath -RelativePath $currentEntry.Path
                    }

                    $discoveredEntries.Add([PSCustomObject]@{
                        RelativePath = $entryRelPath
                        SizeBytes    = $sizeVal
                        IsReparse    = $false
                    })
                }
            }

            $currentEntry = $null
        }
    }

    foreach ($rawLine in $listLines)
    {
        $line = $rawLine.Trim()
        if ($line -eq '----------')
        {
            $inHeader = $false
            continue
        }
        if ($inHeader)
        {
            continue
        }

        if ([string]::IsNullOrWhiteSpace($line))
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
                Path      = $entryPath
                IsDir     = $isRootDot
                Size      = $null
                Encrypted = $false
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
                $currentEntry.Encrypted = $true
            }
            elseif ($line -match '^Attributes\s*=\s*(.+)$')
            {
                $attr = $Matches[1].Trim()
                # Reject symbolic links / reparse points inside archives
                if ($attr -match 'l|L')
                {
                    throw [System.Security.SecurityException]::new(
                        "Security violation: $FormatLabel archive entry '$($currentEntry.Path)' is a symbolic link or reparse point."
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
                        "Security violation: $FormatLabel archive entry '$($currentEntry.Path)' is a symbolic link (Mode: $mode)."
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
                        "Security violation: $FormatLabel archive entry '$($currentEntry.Path)' is a symbolic link targeting '$symTarget'."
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

    $archiveIsEncrypted = $isHeaderEncrypted -or $hasEncryptedEntries
    if ($archiveIsEncrypted -and $null -ne $EncryptionState)
    {
        $EncryptionState.IsEncrypted = $true
    }

    if ($ListOnly) { return $discoveredEntries }

    # 2. Extract safely into the destination directory
    $extractPassword = $null
    if ($archiveIsEncrypted)
    {
        if (-not $hasPassword)
        {
            throw (New-ArchiveLensCryptoException `
                -Message "Archive '$ArchivePath' is encrypted and requires a password." `
                -Reason 'PasswordRequired')
        }
        $extractPassword = $Password
    }

    $outArg = "-o$DestinationDirectory"
    $extractResult = Invoke-SevenZipProcess `
        -SevenZipExe $SevenZipExe `
        -PrefixArguments @('x', '-y', '-sccUTF-8') `
        -SuffixArguments @('-bd', '-snl-', $outArg, '--', $ArchivePath) `
        -Password $extractPassword

    if ($extractResult.ExitCode -ne 0)
    {
        if (Test-SevenZipEncryptionErrorText -OutputText $extractResult.Combined -PasswordWasSupplied ($null -ne $extractPassword))
        {
            if ($null -ne $EncryptionState)
            {
                $EncryptionState.IsEncrypted = $true
            }
            if ($null -eq $extractPassword)
            {
                throw (New-ArchiveLensCryptoException `
                    -Message "Archive '$ArchivePath' is encrypted and requires a password." `
                    -Reason 'PasswordRequired')
            }
            throw (New-ArchiveLensCryptoException `
                -Message "Decryption failed: Incorrect password provided for archive '$ArchivePath'." `
                -Reason 'WrongPassword')
        }

        throw [System.IO.InvalidDataException]::new(
            "7-Zip extraction failed for $FormatLabel archive '$ArchivePath' with exit code $($extractResult.ExitCode). Details: $($extractResult.Combined)"
        )
    }

    if ($archiveIsEncrypted -and $null -ne $EncryptionState)
    {
        $EncryptionState.WasDecrypted = $true
    }

    # 3. Post-extraction verification (guards against stream formats where uncompressed size was unknown before extraction)
    $extractedFiles = @(Get-ChildItem -LiteralPath $DestinationDirectory -File -Recurse -Force -ErrorAction Stop)
    if ($extractedFiles.Count -gt $MaxEntryCount)
    {
        throw [System.InvalidOperationException]::new(
            "$FormatLabel archive extracted file count ($($extractedFiles.Count)) exceeds the configured safety limit of $MaxEntryCount entries (-MaxEntryCount)."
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
    Extracts .rar, .7z, .tar, .gz, .tgz, .bz2, .xz, .zst, and encrypted .zip archives safely using 7-Zip,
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
        [switch]$ListOnly,

        [Parameter()]
        [AllowNull()]
        [System.Security.SecureString]$Password = $null,

        [Parameter()]
        [AllowNull()]
        [hashtable]$EncryptionState = $null
    )

    $formatLabel = $FormatInfo.Format
    $sevenZipExe = Find-SevenZipExecutable -ExplicitPath $SevenZipPath
    if ([string]::IsNullOrWhiteSpace($sevenZipExe))
    {
        throw [System.InvalidOperationException]::new(
            "$formatLabel archive extraction requires 7-Zip (7z.exe), which was not found on PATH or in standard installation directories. Install 7-Zip from https://www.7-zip.org/ or provide its path via -SevenZipPath."
        )
    }

    if (-not $FormatInfo.IsStreamFormat)
    {
        # Direct container archive (.rar, .7z, .tar, or encrypted .zip)
        $res = Invoke-SevenZipSinglePass `
            -ArchivePath $ArchivePath `
            -DestinationDirectory $DestinationDirectory `
            -SevenZipExe $sevenZipExe `
            -FormatLabel $formatLabel `
            -MaxEntryCount $MaxEntryCount `
            -MaxTotalBytes $MaxTotalBytes `
            -ListOnly:$ListOnly `
            -Password $Password `
            -EncryptionState $EncryptionState
        if ($ListOnly) { return $res }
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
            -MaxTotalBytes $MaxTotalBytes `
            -Password $Password `
            -EncryptionState $EncryptionState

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
                Write-Verbose "Detected inner TAR container '$($innerFile.Name)' inside $formatLabel stream; performing second-stage TAR extraction..."
                $res = Invoke-SevenZipSinglePass `
                    -ArchivePath $innerFile.FullName `
                    -DestinationDirectory $DestinationDirectory `
                    -SevenZipExe $sevenZipExe `
                    -FormatLabel "$formatLabel (inner TAR)" `
                    -MaxEntryCount $MaxEntryCount `
                    -MaxTotalBytes $MaxTotalBytes `
                    -ListOnly:$ListOnly `
                    -Password $Password `
                    -EncryptionState $EncryptionState
                if ($ListOnly) { return $res }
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