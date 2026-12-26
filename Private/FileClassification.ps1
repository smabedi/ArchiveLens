function Test-MagicBinarySignature
{
    <#
    .SYNOPSIS
    Detects well-known binary magic headers in a byte buffer.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [byte[]]$Bytes
    )

    $len = $Bytes.Length
    if ($len -lt 2)
    {
        return $null
    }

    # MZ (Windows PE / DOS executable)
    if ($Bytes[0] -eq 0x4D -and $Bytes[1] -eq 0x5A)
    {
        # Ensure it's not a tiny text file starting with "MZ" by checking if file has NUL bytes in first 64 bytes
        $checkLen = [Math]::Min($len, 64)
        for ($i = 2; $i -lt $checkLen; $i++)
        {
            if ($Bytes[$i] -eq 0x00)
            {
                return 'Windows/DOS Executable signature (MZ)'
            }
        }
    }

    if ($len -ge 6)
    {
        # 7z: 37 7A BC AF 27 1C
        if ($Bytes[0] -eq 0x37 -and $Bytes[1] -eq 0x7A -and $Bytes[2] -eq 0xBC -and $Bytes[3] -eq 0xAF -and $Bytes[4] -eq 0x27 -and $Bytes[5] -eq 0x1C)
        {
            return '7-Zip archive signature'
        }
        # XZ: FD 37 7A 58 5A 00
        if ($Bytes[0] -eq 0xFD -and $Bytes[1] -eq 0x37 -and $Bytes[2] -eq 0x7A -and $Bytes[3] -eq 0x58 -and $Bytes[4] -eq 0x5A -and $Bytes[5] -eq 0x00)
        {
            return 'XZ compressed signature'
        }
    }

    if ($len -ge 4)
    {
        # ELF Binary: 7F 45 4C 46
        if ($Bytes[0] -eq 0x7F -and $Bytes[1] -eq 0x45 -and $Bytes[2] -eq 0x4C -and $Bytes[3] -eq 0x46)
        {
            return 'ELF binary signature'
        }
        # ZIP / JAR / Office OpenXML: 50 4B 03 04 or 50 4B 05 06
        if ($Bytes[0] -eq 0x50 -and $Bytes[1] -eq 0x4B -and (($Bytes[2] -eq 0x03 -and $Bytes[3] -eq 0x04) -or ($Bytes[2] -eq 0x05 -and $Bytes[3] -eq 0x06)))
        {
            return 'ZIP/PKArchive binary signature'
        }
        # RAR: 52 61 72 21
        if ($Bytes[0] -eq 0x52 -and $Bytes[1] -eq 0x61 -and $Bytes[2] -eq 0x72 -and $Bytes[3] -eq 0x21)
        {
            return 'RAR archive signature'
        }
        # Zstandard (.zst): 28 B5 2F FD
        if ($Bytes[0] -eq 0x28 -and $Bytes[1] -eq 0xB5 -and $Bytes[2] -eq 0x2F -and $Bytes[3] -eq 0xFD)
        {
            return 'Zstandard (ZST) compressed signature'
        }
        # PDF: 25 50 44 46 (%PDF)
        if ($Bytes[0] -eq 0x25 -and $Bytes[1] -eq 0x50 -and $Bytes[2] -eq 0x44 -and $Bytes[3] -eq 0x46)
        {
            return 'PDF document signature'
        }
        # PNG: 89 50 4E 47
        if ($Bytes[0] -eq 0x89 -and $Bytes[1] -eq 0x50 -and $Bytes[2] -eq 0x4E -and $Bytes[3] -eq 0x47)
        {
            return 'PNG image signature'
        }
        # GIF: 47 49 46 38
        if ($Bytes[0] -eq 0x47 -and $Bytes[1] -eq 0x49 -and $Bytes[2] -eq 0x46 -and $Bytes[3] -eq 0x38)
        {
            return 'GIF image signature'
        }
        # Java Class: CA FE BA BE
        if ($Bytes[0] -eq 0xCA -and $Bytes[1] -eq 0xFE -and $Bytes[2] -eq 0xBA -and $Bytes[3] -eq 0xBE)
        {
            return 'Compiled Java class signature'
        }
        # WebAssembly: 00 61 73 6D
        if ($Bytes[0] -eq 0x00 -and $Bytes[1] -eq 0x61 -and $Bytes[2] -eq 0x73 -and $Bytes[3] -eq 0x6D)
        {
            return 'WebAssembly binary signature'
        }
        # BZip2 (.bz2): 'BZh' + block size '1'..'9' + block magic (31 41 59 26) or empty-stream magic (17 72 45 38)
        if ($len -ge 8 -and $Bytes[0] -eq 0x42 -and $Bytes[1] -eq 0x5A -and $Bytes[2] -eq 0x68 -and $Bytes[3] -ge 0x31 -and $Bytes[3] -le 0x39)
        {
            $isBz2Block = ($Bytes[4] -eq 0x31 -and $Bytes[5] -eq 0x41 -and $Bytes[6] -eq 0x59 -and $Bytes[7] -eq 0x26)
            $isBz2Empty = ($Bytes[4] -eq 0x17 -and $Bytes[5] -eq 0x72 -and $Bytes[6] -eq 0x45 -and $Bytes[7] -eq 0x38)
            if ($isBz2Block -or $isBz2Empty)
            {
                return 'BZip2 compressed signature'
            }
        }
    }

    if ($len -ge 3)
    {
        # JPEG: FF D8 FF
        if ($Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xD8 -and $Bytes[2] -eq 0xFF)
        {
            return 'JPEG image signature'
        }
        # GZIP: 1F 8B 08
        if ($Bytes[0] -eq 0x1F -and $Bytes[1] -eq 0x8B -and $Bytes[2] -eq 0x08)
        {
            return 'GZIP compressed signature'
        }
    }

    if ($len -ge 16)
    {
        # SQLite 3 header: "SQLite format 3\0"
        $headerAscii = [System.Text.Encoding]::ASCII.GetString($Bytes, 0, 15)
        if ($headerAscii -eq 'SQLite format 3' -and $Bytes[15] -eq 0x00)
        {
            return 'SQLite 3 database signature'
        }
    }

    if ($len -ge 512)
    {
        # POSIX/GNU TAR header ('ustar\0' or 'ustar ' at offset 257..262 with NUL-padded header fields)
        if ($Bytes[257] -eq 0x75 -and $Bytes[258] -eq 0x73 -and $Bytes[259] -eq 0x74 -and $Bytes[260] -eq 0x61 -and $Bytes[261] -eq 0x72 -and
                ($Bytes[262] -eq 0x00 -or $Bytes[262] -eq 0x20))
        {
            for ($i = 0; $i -lt 257; $i++)
            {
                if ($Bytes[$i] -eq 0x00)
                {
                    return 'POSIX TAR archive signature'
                }
            }
        }
    }

    return $null
}

function Test-DecodedTextPlausibility
{
    <#
    .SYNOPSIS
    Checks decoded text for binary control characters that shouldn't appear in human/LLM readable text.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$DecodedText
    )

    if ([string]::IsNullOrEmpty($DecodedText))
    {
        return $true
    }

    $inspectLimit = [Math]::Min($DecodedText.Length, 16384)
    $suspiciousCount = 0

    for ($i = 0; $i -lt $inspectLimit; $i++)
    {
        $code = [int][char]$DecodedText[$i]

        # NUL character in decoded text is a hard binary indicator
        if ($code -eq 0)
        {
            return $false
        }

        # Allowed control chars: \b (8), \t (9), \n (10), \v (11), \f (12), \r (13), ESC (27)
        if ($code -lt 32)
        {
            if ($code -notin @(8, 9, 10, 11, 12, 13, 27))
            {
                $suspiciousCount++
            }
        }
        elseif ($code -eq 0x7F)
        {
            # DEL character
            $suspiciousCount++
        }
        elseif ($code -ge 0x80 -and $code -le 0x9F)
        {
            # C1 control characters
            $suspiciousCount++
        }
        elseif ($code -eq 0xFFFD)
        {
            # Replacement character
            $suspiciousCount++
        }
    }

    # Reject if more than 1% of characters are suspicious control codes (or at least 1 suspicious char in very short <32 char binary stubs)
    if ($inspectLimit -lt 32)
    {
        return ($suspiciousCount -eq 0)
    }

    $ratio = $suspiciousCount / [double]$inspectLimit
    return ($ratio -le 0.01)
}

function Test-Utf16WithoutBom
{
    <#
    .SYNOPSIS
    Detects whether a byte buffer strongly matches BOM-less UTF-16 LE or UTF-16 BE.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [byte[]]$Bytes
    )

    if ($Bytes.Length -lt 4 -or ($Bytes.Length % 2) -ne 0)
    {
        return $null
    }

    $sampleBytes = [Math]::Min($Bytes.Length, 4096)
    $pairs = [int]($sampleBytes / 2)
    $evenZeros = 0
    $oddZeros = 0

    for ($i = 0; $i -lt $sampleBytes; $i += 2)
    {
        if ($Bytes[$i] -eq 0)
        {
            $evenZeros++
        }
        if ($Bytes[$i + 1] -eq 0)
        {
            $oddZeros++
        }
    }

    # In UTF-16 LE with significant ASCII/Latin punctuation/newlines, odd bytes are frequently 0x00 while even bytes are rarely 0x00
    if ($oddZeros -ge ($pairs * 0.30) -and $evenZeros -le ($pairs * 0.02))
    {
        return 'UTF-16LE-NoBOM'
    }
    if ($evenZeros -ge ($pairs * 0.30) -and $oddZeros -le ($pairs * 0.02))
    {
        return 'UTF-16BE-NoBOM'
    }

    return $null
}

function Get-FileMetadataExclusion
{
    <#
    .SYNOPSIS
    Evaluates metadata-based exclusion and skip rules (.git, sensitive patterns, user patterns,
    .archivelensignore/.gitignore rules, known binary extensions, and per-file size caps)
    shared across full scans and fast -ListOnly scans.
    Returns a hashtable with Status and Reason if excluded/skipped, or $null if eligible for text classification.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RelativePath,

        [Parameter(Mandatory = $true)]
        [string]$FileName,

        [Parameter(Mandatory = $true)]
        [long]$SizeBytes,

        [Parameter(Mandatory = $true)]
        [bool]$IncludeGit,

        [Parameter(Mandatory = $true)]
        [bool]$ExcludeSensitive,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$ExcludePattern = @(),

        [Parameter(Mandatory = $true)]
        [long]$MaxFileBytes,

        [Parameter()]
        [AllowNull()]
        [hashtable]$IgnoreRuleSet = $null
    )

    # 1. Check .git exclusion (authoritative unless -IncludeGit is set)
    if (-not $IncludeGit)
    {
        if ($RelativePath -match '(^|/)\.git(/|$)')
        {
            return @{
                Status = 'Excluded'
                Reason = 'Excluded by default (.git directory)'
            }
        }
    }

    # 2. Check sensitive file exclusion (-ExcludeSensitive is authoritative over ignore rules)
    if ($ExcludeSensitive)
    {
        foreach ($sensPattern in $script:SensitiveFilePatterns)
        {
            if ($FileName -like $sensPattern -or $RelativePath -like $sensPattern)
            {
                return @{
                    Status = 'Excluded'
                    Reason = "Excluded as potentially sensitive file ('$sensPattern')"
                }
            }
        }
    }

    # 3. Check user-supplied CLI exclusion patterns
    if ($null -ne $ExcludePattern -and $ExcludePattern.Count -gt 0)
    {
        foreach ($pattern in $ExcludePattern)
        {
            if ([string]::IsNullOrWhiteSpace($pattern))
            {
                continue
            }
            $normalizedPattern = $pattern.Replace('\', '/')
            if ($RelativePath -like $normalizedPattern -or $FileName -like $normalizedPattern)
            {
                return @{
                    Status = 'Excluded'
                    Reason = "Matched user exclusion pattern '$pattern'"
                }
            }
        }
    }

    # 4. Check .archivelensignore / .gitignore / -IgnoreFiles rules
    if ($null -ne $IgnoreRuleSet)
    {
        $ignoreDecision = Test-ArchiveLensIgnoreMatch -IgnoreRuleSet $IgnoreRuleSet -RelativePath $RelativePath
        if ($null -ne $ignoreDecision)
        {
            return $ignoreDecision
        }
    }

    # 5. Check known binary extension
    $ext = [System.IO.Path]::GetExtension($FileName)
    if (-not [string]::IsNullOrEmpty($ext) -and $script:KnownBinaryExtensions.Contains($ext))
    {
        return @{
            Status = 'Skipped'
            Reason = "Known binary file extension ($($ext.ToLowerInvariant()))"
        }
    }

    # 6. Check file size limit
    if ($SizeBytes -gt $MaxFileBytes)
    {
        $limitMB = [Math]::Round($MaxFileBytes / 1MB, 2)
        $actualMB = [Math]::Round($SizeBytes / 1MB, 2)
        return @{
            Status = 'Skipped'
            Reason = "File size ($actualMB MB) exceeds maximum per-file limit of $limitMB MB"
        }
    }

    return $null
}

function Read-AndClassifyFile
{
    <#
    .SYNOPSIS
    Inspects, classifies, and strictly decodes a candidate file.
    Returns a classification hashtable with Status, Encoding, Reason, Content, and optional EstimatedTokens.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [System.IO.FileInfo]$FileInfo,

        [Parameter(Mandatory = $true)]
        [string]$RelativePath,

        [Parameter(Mandatory = $true)]
        [bool]$IncludeGit,

        [Parameter(Mandatory = $true)]
        [bool]$ExcludeSensitive,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$ExcludePattern = @(),

        [Parameter(Mandatory = $true)]
        [long]$MaxFileBytes,

        [Parameter(Mandatory = $true)]
        [int]$FallbackEncodingCodePage,

        [Parameter()]
        [AllowNull()]
        [hashtable]$IgnoreRuleSet = $null,

        [Parameter()]
        [bool]$MetadataOnly = $false,

        [Parameter()]
        [switch]$EstimateTokens,

        [Parameter()]
        [ValidateSet('heuristic', 'cl100k_base', 'o200k_base', 'claude')]
        [string]$TokenizerModel = 'heuristic'
    )

    $result = @{
        RelativePath    = $RelativePath
        FullName        = $FileInfo.FullName
        SizeBytes       = $FileInfo.Length
        Status          = 'Skipped'
        Encoding        = '-'
        Reason          = ''
        Content         = $null
        LastWriteUtc    = $FileInfo.LastWriteTimeUtc
        EstimatedTokens = $null
    }

    # 1. Evaluate shared metadata-based exclusion and skip rules
    $metadataDecision = Get-FileMetadataExclusion `
        -RelativePath $RelativePath `
        -FileName $FileInfo.Name `
        -SizeBytes $FileInfo.Length `
        -IncludeGit $IncludeGit `
        -ExcludeSensitive $ExcludeSensitive `
        -ExcludePattern $ExcludePattern `
        -MaxFileBytes $MaxFileBytes `
        -IgnoreRuleSet $IgnoreRuleSet

    if ($null -ne $metadataDecision)
    {
        $result.Status = $metadataDecision.Status
        $result.Reason = $metadataDecision.Reason
        return $result
    }

    # 2. Handle empty file (0 bytes)
    if ($FileInfo.Length -eq 0)
    {
        $result.Status = 'Text'
        $result.Encoding = 'UTF-8 (Empty)'
        $result.Reason = 'Included (empty file)'
        $result.Content = ''
        if ($EstimateTokens)
        {
            $result.EstimatedTokens = 0
        }
        return $result
    }

    # 3. Read file bytes safely
    [byte[]]$bytes = $null
    try
    {
        $bytes = [System.IO.File]::ReadAllBytes($FileInfo.FullName)
    }
    catch
    {
        $result.Status = 'Failed'
        $result.Reason = "File read error: $($_.Exception.Message)"
        return $result
    }

    # 4. Check BOMs BEFORE magic bytes or raw NUL checks (since UTF-16/32 BOMs contain 0x00/0xFF)
    $bomEncoding = $null
    $bomOffset = 0
    $bomLabel = $null

    if ($bytes.Length -ge 4 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE -and $bytes[2] -eq 0x00 -and $bytes[3] -eq 0x00)
    {
        $bomEncoding = New-Object System.Text.UTF32Encoding($false, $true, $true)
        $bomOffset = 4
        $bomLabel = 'UTF-32 LE (BOM)'
    }
    elseif ($bytes.Length -ge 4 -and $bytes[0] -eq 0x00 -and $bytes[1] -eq 0x00 -and $bytes[2] -eq 0xFE -and $bytes[3] -eq 0xFF)
    {
        $bomEncoding = New-Object System.Text.UTF32Encoding($true, $true, $true)
        $bomOffset = 4
        $bomLabel = 'UTF-32 BE (BOM)'
    }
    elseif ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    {
        $bomEncoding = New-Object System.Text.UTF8Encoding($true, $true)
        $bomOffset = 3
        $bomLabel = 'UTF-8 (BOM)'
    }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFF -and $bytes[1] -eq 0xFE)
    {
        $bomEncoding = New-Object System.Text.UnicodeEncoding($false, $true, $true)
        $bomOffset = 2
        $bomLabel = 'UTF-16 LE (BOM)'
    }
    elseif ($bytes.Length -ge 2 -and $bytes[0] -eq 0xFE -and $bytes[1] -eq 0xFF)
    {
        $bomEncoding = New-Object System.Text.UnicodeEncoding($true, $true, $true)
        $bomOffset = 2
        $bomLabel = 'UTF-16 BE (BOM)'
    }

    if ($null -ne $bomEncoding)
    {
        try
        {
            $decoded = $bomEncoding.GetString($bytes, $bomOffset, $bytes.Length - $bomOffset)
            if (-not (Test-DecodedTextPlausibility -DecodedText $decoded))
            {
                $result.Status = 'Skipped'
                $result.Reason = "Binary control characters detected after $bomLabel decoding"
                return $result
            }
            $result.Status = 'Text'
            $result.Encoding = $bomLabel
            $result.Reason = 'Included'
            if ($EstimateTokens)
            {
                $result.EstimatedTokens = [int](Measure-ArchiveLensTokenCount -Text $decoded -TokenizerModel $TokenizerModel)
            }
            if (-not $MetadataOnly)
            {
                $result.Content = $decoded
            }
            return $result
        }
        catch
        {
            $result.Status = 'Failed'
            $result.Reason = "Decoding failed: Invalid byte sequence for declared $bomLabel"
            return $result
        }
    }

    # 5. Check Magic Binary Signatures
    $magicHit = Test-MagicBinarySignature -Bytes $bytes
    if ($null -ne $magicHit)
    {
        $result.Status = 'Skipped'
        $result.Reason = "Binary signature detected: $magicHit"
        return $result
    }

    # 6. Check BOM-less UTF-16 LE / BE heuristic before raw NUL rejection
    $utf16NoBomGuess = Test-Utf16WithoutBom -Bytes $bytes
    if ($null -ne $utf16NoBomGuess)
    {
        $isBigEndian = ($utf16NoBomGuess -eq 'UTF-16BE-NoBOM')
        $utf16Strict = New-Object System.Text.UnicodeEncoding($isBigEndian, $false, $true)
        try
        {
            $decoded16 = $utf16Strict.GetString($bytes)
            if (Test-DecodedTextPlausibility -DecodedText $decoded16)
            {
                $result.Status = 'Text'
                $result.Encoding = if ($isBigEndian) { 'UTF-16 BE (No BOM)' } else { 'UTF-16 LE (No BOM)' }
                $result.Reason = 'Included'
                if ($EstimateTokens)
                {
                    $result.EstimatedTokens = [int](Measure-ArchiveLensTokenCount -Text $decoded16 -TokenizerModel $TokenizerModel)
                }
                if (-not $MetadataOnly)
                {
                    $result.Content = $decoded16
                }
                return $result
            }
        }
        catch
        {
            # Fall through to NUL check
        }
    }

    # 7. Check for raw NUL (0x00) bytes in non-UTF-16/32 stream
    $nullCheckLimit = [Math]::Min($bytes.Length, 65536)
    for ($i = 0; $i -lt $nullCheckLimit; $i++)
    {
        if ($bytes[$i] -eq 0x00)
        {
            $result.Status = 'Skipped'
            $result.Reason = 'Unrecognized binary data (contains NUL bytes)'
            return $result
        }
    }

    # 8. Strict UTF-8 (without BOM) decoding
    $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
    try
    {
        $decodedUtf8 = $utf8Strict.GetString($bytes)
        if (-not (Test-DecodedTextPlausibility -DecodedText $decodedUtf8))
        {
            $result.Status = 'Skipped'
            $result.Reason = 'Unrecognized binary data (excessive non-printable control characters)'
            return $result
        }

        $result.Status = 'Text'
        $result.Encoding = 'UTF-8'
        $result.Reason = 'Included'
        if ($EstimateTokens)
        {
            $result.EstimatedTokens = [int](Measure-ArchiveLensTokenCount -Text $decodedUtf8 -TokenizerModel $TokenizerModel)
        }
        if (-not $MetadataOnly)
        {
            $result.Content = $decodedUtf8
        }
        return $result
    }
    catch
    {
        # Strict UTF-8 failed; proceed to fallback evaluation
    }

    # 9. Fallback single-byte code page (if enabled via -FallbackEncodingCodePage > 0)
    if ($FallbackEncodingCodePage -gt 0)
    {
        try
        {
            $fallbackEnc = [System.Text.Encoding]::GetEncoding(
                    $FallbackEncodingCodePage,
                    [System.Text.EncoderExceptionFallback]::new(),
                    [System.Text.DecoderExceptionFallback]::new()
            )
            $decodedFallback = $fallbackEnc.GetString($bytes)

            if (Test-DecodedTextPlausibility -DecodedText $decodedFallback)
            {
                $result.Status = 'Text'
                $result.Encoding = "Fallback-CP $FallbackEncodingCodePage"
                $result.Reason = "Included via fallback encoding (CodePage $FallbackEncodingCodePage; non-UTF-8 byte stream)"
                if ($EstimateTokens)
                {
                    $result.EstimatedTokens = [int](Measure-ArchiveLensTokenCount -Text $decodedFallback -TokenizerModel $TokenizerModel)
                }
                if (-not $MetadataOnly)
                {
                    $result.Content = $decodedFallback
                }
                return $result
            }
            else
            {
                $result.Status = 'Skipped'
                $result.Reason = 'Unrecognized binary data (failed UTF-8 and control character check)'
                return $result
            }
        }
        catch
        {
            $result.Status = 'Failed'
            $result.Reason = "Text decoding failed (invalid UTF-8 and invalid CodePage $FallbackEncodingCodePage byte sequence)"
            return $result
        }
    }
    else
    {
        $result.Status = 'Failed'
        $result.Reason = 'Text decoding failed (invalid UTF-8 byte sequence; fallback encoding disabled)'
        return $result
    }
}

function Read-VerifiedEntryContent
{
    <#
    .SYNOPSIS
    Re-verifies an extracted file's integrity (existence, size, timestamp) and performs full text decoding.
    Updates $Entry in-place if verification or decoding fails and returns $null; otherwise returns the classification result.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Entry,

        [Parameter(Mandatory = $true)]
        [bool]$IncludeGit,

        [Parameter(Mandatory = $true)]
        [bool]$ExcludeSensitive,

        [Parameter()]
        [AllowEmptyCollection()]
        [string[]]$ExcludePattern = @(),

        [Parameter(Mandatory = $true)]
        [long]$MaxFileBytes,

        [Parameter(Mandatory = $true)]
        [int]$FallbackEncodingCodePage,

        [Parameter()]
        [AllowNull()]
        [hashtable]$IgnoreRuleSet = $null,

        [Parameter()]
        [switch]$EstimateTokens,

        [Parameter()]
        [ValidateSet('heuristic', 'cl100k_base', 'o200k_base', 'claude')]
        [string]$TokenizerModel = 'heuristic'
    )

    $fInfo = [System.IO.FileInfo]::new($Entry.FullName)
    if (-not $fInfo.Exists)
    {
        $Entry.Status = 'Failed'
        $Entry.Encoding = '-'
        $Entry.Reason = 'File disappeared during report generation'
        $Entry.EstimatedTokens = $null
        return $null
    }

    if ($fInfo.Length -ne $Entry.SizeBytes -or $fInfo.LastWriteTimeUtc -ne $Entry.LastWriteUtc)
    {
        $Entry.Status = 'Failed'
        $Entry.Encoding = '-'
        $Entry.Reason = 'File size or timestamp changed unexpectedly between inventory and content passes'
        $Entry.EstimatedTokens = $null
        return $null
    }

    $fullRead = Read-AndClassifyFile `
        -FileInfo $fInfo `
        -RelativePath $Entry.RelativePath `
        -IncludeGit $IncludeGit `
        -ExcludeSensitive $ExcludeSensitive `
        -ExcludePattern $ExcludePattern `
        -MaxFileBytes $MaxFileBytes `
        -FallbackEncodingCodePage $FallbackEncodingCodePage `
        -IgnoreRuleSet $IgnoreRuleSet `
        -MetadataOnly $false `
        -EstimateTokens:$EstimateTokens `
        -TokenizerModel $TokenizerModel

    if ($fullRead.Status -ne 'Text')
    {
        $Entry.Status = $fullRead.Status
        $Entry.Encoding = $fullRead.Encoding
        $Entry.Reason = $fullRead.Reason
        $Entry.EstimatedTokens = $null
        return $null
    }

    if ($EstimateTokens)
    {
        $Entry.EstimatedTokens = $fullRead.EstimatedTokens
    }

    return $fullRead
}