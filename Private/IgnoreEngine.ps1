$script:MaxIgnoreFileBytes = 1048576L
$script:IgnoreEngineInitialized = $false
$script:IgnoreEngineUseNative = $false

function Initialize-ArchiveLensIgnoreMatcher
{
    <#
    .SYNOPSIS
    Lazily compiles a C# 5.0-compatible linear-time (ReDoS-proof) .gitignore glob matcher once per session.
    Falls back cleanly to an identical pure-PowerShell iterative matcher if Add-Type compilation is restricted.
    #>
    [CmdletBinding()]
    param()

    if ($script:IgnoreEngineInitialized)
    {
        return $script:IgnoreEngineUseNative
    }

    $script:IgnoreEngineInitialized = $true

    if ($null -ne ([System.Management.Automation.PSTypeName]'ArchiveLens.Internal.IgnoreMatcherEngine').Type)
    {
        $script:IgnoreEngineUseNative = $true
        return $true
    }

    $csharpSource = @'
using System;

namespace ArchiveLens.Internal
{
    public static class IgnoreMatcherEngine
    {
        private static bool CharsEqual(char a, char b, bool caseSensitive)
        {
            if (caseSensitive)
            {
                return a == b;
            }
            return char.ToLowerInvariant(a) == char.ToLowerInvariant(b);
        }

        private static bool TryMatchCharClass(
            char tc,
            string pattern,
            int startIdx,
            bool caseSensitive,
            out int nextPIdx,
            out bool matched)
        {
            int pLen = pattern.Length;
            int j = startIdx + 1;
            bool negate = false;

            if (j < pLen && (pattern[j] == '!' || pattern[j] == '^'))
            {
                negate = true;
                j++;
            }

            int classStart = j;
            if (j < pLen && pattern[j] == ']')
            {
                j++;
            }

            int closeIdx = -1;
            while (j < pLen)
            {
                if (pattern[j] == '\\' && j + 1 < pLen)
                {
                    j += 2;
                    continue;
                }
                if (pattern[j] == ']')
                {
                    closeIdx = j;
                    break;
                }
                j++;
            }

            if (closeIdx == -1)
            {
                nextPIdx = startIdx + 1;
                matched = false;
                return false;
            }

            char target = caseSensitive ? tc : char.ToLowerInvariant(tc);
            bool hit = false;
            int k = classStart;

            while (k < closeIdx)
            {
                char c1;
                if (pattern[k] == '\\' && k + 1 < closeIdx)
                {
                    c1 = pattern[k + 1];
                    k += 2;
                }
                else
                {
                    c1 = pattern[k];
                    k++;
                }

                if (k + 1 < closeIdx && pattern[k] == '-')
                {
                    k++;
                    char c2;
                    if (pattern[k] == '\\' && k + 1 < closeIdx)
                    {
                        c2 = pattern[k + 1];
                        k += 2;
                    }
                    else
                    {
                        c2 = pattern[k];
                        k++;
                    }

                    if (!hit)
                    {
                        char lo = caseSensitive ? c1 : char.ToLowerInvariant(c1);
                        char hi = caseSensitive ? c2 : char.ToLowerInvariant(c2);
                        if (lo <= hi)
                        {
                            if (target >= lo && target <= hi)
                            {
                                hit = true;
                            }
                        }
                        else
                        {
                            if (target >= hi && target <= lo)
                            {
                                hit = true;
                            }
                        }
                    }
                }
                else
                {
                    if (!hit)
                    {
                        char cmp = caseSensitive ? c1 : char.ToLowerInvariant(c1);
                        if (target == cmp)
                        {
                            hit = true;
                        }
                    }
                }
            }

            nextPIdx = closeIdx + 1;
            matched = negate ? !hit : hit;
            return true;
        }

        public static bool MatchSegment(string text, string pattern, bool caseSensitive)
        {
            if (text == null)
            {
                text = string.Empty;
            }
            if (pattern == null)
            {
                pattern = string.Empty;
            }

            int tLen = text.Length;
            int pLen = pattern.Length;
            int tIdx = 0;
            int pIdx = 0;
            int starPIdx = -1;
            int starTIdx = -1;

            while (tIdx < tLen)
            {
                if (pIdx < pLen)
                {
                    char pc = pattern[pIdx];

                    if (pc == '*')
                    {
                        while (pIdx < pLen && pattern[pIdx] == '*')
                        {
                            pIdx++;
                        }
                        starPIdx = pIdx - 1;
                        starTIdx = tIdx;
                        continue;
                    }

                    if (pc == '?')
                    {
                        pIdx++;
                        tIdx++;
                        continue;
                    }

                    if (pc == '[')
                    {
                        int nextPIdx;
                        bool classMatched;
                        if (TryMatchCharClass(text[tIdx], pattern, pIdx, caseSensitive, out nextPIdx, out classMatched))
                        {
                            if (classMatched)
                            {
                                pIdx = nextPIdx;
                                tIdx++;
                                continue;
                            }
                        }
                        else
                        {
                            if (text[tIdx] == '[')
                            {
                                pIdx++;
                                tIdx++;
                                continue;
                            }
                        }
                    }
                    else if (pc == '\\')
                    {
                        char literal = (pIdx + 1 < pLen) ? pattern[pIdx + 1] : '\\';
                        int step = (pIdx + 1 < pLen) ? 2 : 1;
                        if (CharsEqual(text[tIdx], literal, caseSensitive))
                        {
                            pIdx += step;
                            tIdx++;
                            continue;
                        }
                    }
                    else
                    {
                        if (CharsEqual(text[tIdx], pc, caseSensitive))
                        {
                            pIdx++;
                            tIdx++;
                            continue;
                        }
                    }
                }

                if (starPIdx != -1)
                {
                    starTIdx++;
                    tIdx = starTIdx;
                    pIdx = starPIdx + 1;
                    continue;
                }

                return false;
            }

            while (pIdx < pLen && pattern[pIdx] == '*')
            {
                pIdx++;
            }

            return pIdx == pLen;
        }

        public static bool MatchSegments(string[] pathSegments, string[] patternSegments, bool isAnchored, bool caseSensitive)
        {
            if (pathSegments == null || pathSegments.Length == 0 || patternSegments == null || patternSegments.Length == 0)
            {
                return false;
            }

            if (!isAnchored)
            {
                if (patternSegments.Length == 1 && patternSegments[0] == "**")
                {
                    return true;
                }
                return MatchSegment(pathSegments[pathSegments.Length - 1], patternSegments[0], caseSensitive);
            }

            int sLen = pathSegments.Length;
            int pLen = patternSegments.Length;

            if (pLen == 1 && patternSegments[0] == "**")
            {
                return true;
            }

            int sIdx = 0;
            int pIdx = 0;
            int starPIdx = -1;
            int starSIdx = -1;

            while (sIdx < sLen)
            {
                if (pIdx < pLen)
                {
                    string patSeg = patternSegments[pIdx];
                    if (patSeg == "**")
                    {
                        // Trailing '/**' (when pLen > 1) requires at least 1 remaining segment
                        if (pIdx == pLen - 1)
                        {
                            return true;
                        }
                        starPIdx = pIdx;
                        starSIdx = sIdx;
                        pIdx++;
                        continue;
                    }

                    if (MatchSegment(pathSegments[sIdx], patSeg, caseSensitive))
                    {
                        pIdx++;
                        sIdx++;
                        continue;
                    }
                }

                if (starPIdx != -1)
                {
                    starSIdx++;
                    sIdx = starSIdx;
                    pIdx = starPIdx + 1;
                    continue;
                }

                return false;
            }

            return pIdx == pLen;
        }
    }
}
'@

    try
    {
        Add-Type -TypeDefinition $csharpSource -Language CSharp -ErrorAction Stop
        $script:IgnoreEngineUseNative = $true
    }
    catch
    {
        $script:IgnoreEngineUseNative = $false
        Write-Verbose "ArchiveLens ignore matcher could not compile inline C# helper ($($_.Exception.Message)); using pure PowerShell fallback matcher."
    }

    return $script:IgnoreEngineUseNative
}

function Test-ArchiveLensGlobSegmentFallback
{
    <#
    .SYNOPSIS
    Pure PowerShell iterative single-segment glob matcher used only if Add-Type compilation is restricted.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Text,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Pattern,

        [Parameter(Mandatory = $true)]
        [bool]$CaseSensitive
    )

    $tLen = $Text.Length
    $pLen = $Pattern.Length
    $tIdx = 0
    $pIdx = 0
    $starPIdx = -1
    $starTIdx = -1

    while ($tIdx -lt $tLen)
    {
        if ($pIdx -lt $pLen)
        {
            $pc = $Pattern[$pIdx]

            if ($pc -eq '*')
            {
                while ($pIdx -lt $pLen -and $Pattern[$pIdx] -eq '*')
                {
                    $pIdx++
                }
                $starPIdx = $pIdx - 1
                $starTIdx = $tIdx
                continue
            }

            if ($pc -eq '?')
            {
                $pIdx++
                $tIdx++
                continue
            }

            if ($pc -eq '[')
            {
                $j = $pIdx + 1
                $negate = $false
                if ($j -lt $pLen -and ($Pattern[$j] -eq '!' -or $Pattern[$j] -eq '^'))
                {
                    $negate = $true
                    $j++
                }
                $classStart = $j
                if ($j -lt $pLen -and $Pattern[$j] -eq ']')
                {
                    $j++
                }

                $closeIdx = -1
                while ($j -lt $pLen)
                {
                    if ($Pattern[$j] -eq '\' -and ($j + 1) -lt $pLen)
                    {
                        $j += 2
                        continue
                    }
                    if ($Pattern[$j] -eq ']')
                    {
                        $closeIdx = $j
                        break
                    }
                    $j++
                }

                if ($closeIdx -ne -1)
                {
                    $targetChar = if ($CaseSensitive) { $Text[$tIdx] } else { [char]::ToLowerInvariant($Text[$tIdx]) }
                    $hit = $false
                    $k = $classStart
                    while ($k -lt $closeIdx)
                    {
                        if ($Pattern[$k] -eq '\' -and ($k + 1) -lt $closeIdx)
                        {
                            $c1 = $Pattern[$k + 1]
                            $k += 2
                        }
                        else
                        {
                            $c1 = $Pattern[$k]
                            $k++
                        }

                        if (($k + 1) -lt $closeIdx -and $Pattern[$k] -eq '-')
                        {
                            $k++
                            if ($Pattern[$k] -eq '\' -and ($k + 1) -lt $closeIdx)
                            {
                                $c2 = $Pattern[$k + 1]
                                $k += 2
                            }
                            else
                            {
                                $c2 = $Pattern[$k]
                                $k++
                            }

                            if (-not $hit)
                            {
                                $lo = if ($CaseSensitive) { $c1 } else { [char]::ToLowerInvariant($c1) }
                                $hi = if ($CaseSensitive) { $c2 } else { [char]::ToLowerInvariant($c2) }
                                if ($lo -le $hi)
                                {
                                    if ($targetChar -ge $lo -and $targetChar -le $hi) { $hit = $true }
                                }
                                else
                                {
                                    if ($targetChar -ge $hi -and $targetChar -le $lo) { $hit = $true }
                                }
                            }
                        }
                        else
                        {
                            if (-not $hit)
                            {
                                $cmp = if ($CaseSensitive) { $c1 } else { [char]::ToLowerInvariant($c1) }
                                if ($targetChar -eq $cmp) { $hit = $true }
                            }
                        }
                    }

                    $classMatched = if ($negate) { -not $hit } else { $hit }
                    if ($classMatched)
                    {
                        $pIdx = $closeIdx + 1
                        $tIdx++
                        continue
                    }
                }
                else
                {
                    if ($Text[$tIdx] -eq '[')
                    {
                        $pIdx++
                        $tIdx++
                        continue
                    }
                }
            }
            elseif ($pc -eq '\')
            {
                $literal = if (($pIdx + 1) -lt $pLen) { $Pattern[$pIdx + 1] } else { [char]'\' }
                $step = if (($pIdx + 1) -lt $pLen) { 2 } else { 1 }
                $tc = if ($CaseSensitive) { $Text[$tIdx] } else { [char]::ToLowerInvariant($Text[$tIdx]) }
                $lc = if ($CaseSensitive) { $literal } else { [char]::ToLowerInvariant($literal) }
                if ($tc -eq $lc)
                {
                    $pIdx += $step
                    $tIdx++
                    continue
                }
            }
            else
            {
                $tc = if ($CaseSensitive) { $Text[$tIdx] } else { [char]::ToLowerInvariant($Text[$tIdx]) }
                $lc = if ($CaseSensitive) { $pc } else { [char]::ToLowerInvariant($pc) }
                if ($tc -eq $lc)
                {
                    $pIdx++
                    $tIdx++
                    continue
                }
            }
        }

        if ($starPIdx -ne -1)
        {
            $starTIdx++
            $tIdx = $starTIdx
            $pIdx = $starPIdx + 1
            continue
        }

        return $false
    }

    while ($pIdx -lt $pLen -and $Pattern[$pIdx] -eq '*')
    {
        $pIdx++
    }

    return ($pIdx -eq $pLen)
}

function Test-ArchiveLensGlobSegmentsFallback
{
    <#
    .SYNOPSIS
    Pure PowerShell iterative multi-segment glob matcher used only if Add-Type compilation is restricted.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$PathSegments,

        [Parameter(Mandatory = $true)]
        [string[]]$PatternSegments,

        [Parameter(Mandatory = $true)]
        [bool]$IsAnchored,

        [Parameter(Mandatory = $true)]
        [bool]$CaseSensitive
    )

    $sLen = $PathSegments.Length
    $pLen = $PatternSegments.Length
    if ($sLen -eq 0 -or $pLen -eq 0)
    {
        return $false
    }

    if (-not $IsAnchored)
    {
        if ($pLen -eq 1 -and $PatternSegments[0] -eq '**')
        {
            return $true
        }
        return (Test-ArchiveLensGlobSegmentFallback -Text $PathSegments[$sLen - 1] -Pattern $PatternSegments[0] -CaseSensitive $CaseSensitive)
    }

    if ($pLen -eq 1 -and $PatternSegments[0] -eq '**')
    {
        return $true
    }

    $sIdx = 0
    $pIdx = 0
    $starPIdx = -1
    $starSIdx = -1

    while ($sIdx -lt $sLen)
    {
        if ($pIdx -lt $pLen)
        {
            $patSeg = $PatternSegments[$pIdx]
            if ($patSeg -eq '**')
            {
                if ($pIdx -eq ($pLen - 1))
                {
                    return $true
                }
                $starPIdx = $pIdx
                $starSIdx = $sIdx
                $pIdx++
                continue
            }

            if (Test-ArchiveLensGlobSegmentFallback -Text $PathSegments[$sIdx] -Pattern $patSeg -CaseSensitive $CaseSensitive)
            {
                $pIdx++
                $sIdx++
                continue
            }
        }

        if ($starPIdx -ne -1)
        {
            $starSIdx++
            $sIdx = $starSIdx
            $pIdx = $starPIdx + 1
            continue
        }

        return $false
    }

    return ($pIdx -eq $pLen)
}

function Get-ArchiveSingleRootPrefix
{
    <#
    .SYNOPSIS
    Detects if all discovered archive entries reside under a single common top-level directory (e.g., GitHub zipballs).
    Returns the common top-level folder name, or $null if files exist at root or across multiple top-level folders.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [string[]]$RelativePaths
    )

    if ($null -eq $RelativePaths -or $RelativePaths.Count -eq 0)
    {
        return $null
    }

    $commonTop = $null
    foreach ($relPath in $RelativePaths)
    {
        if ([string]::IsNullOrWhiteSpace($relPath))
        {
            continue
        }

        $slashIdx = $relPath.IndexOf([char]'/')
        if ($slashIdx -le 0)
        {
            # Entry is directly at archive root -> not a single-root wrapper archive
            return $null
        }

        $topSeg = $relPath.Substring(0, $slashIdx)
        if ($null -eq $commonTop)
        {
            $commonTop = $topSeg
        }
        elseif (-not [string]::Equals($commonTop, $topSeg, [System.StringComparison]::OrdinalIgnoreCase))
        {
            return $null
        }
    }

    return $commonTop
}

function ConvertFrom-ArchiveLensIgnoreBytes
{
    <#
    .SYNOPSIS
    Validates size cap and strictly decodes an untrusted ignore file byte buffer into text.
    Rejects oversized payloads (> 1 MB), binary/NUL content, and invalid UTF encodings.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [byte[]]$Bytes
    )

    if ($Bytes.Length -gt $script:MaxIgnoreFileBytes)
    {
        return @{
            Success = $false
            Text    = $null
            Error   = "Ignore file exceeds maximum allowed size of 1 MB ($($Bytes.Length) bytes)."
        }
    }

    if ($Bytes.Length -eq 0)
    {
        return @{
            Success = $true
            Text    = ''
            Error   = $null
        }
    }

    # 1. Check BOMs (UTF-32 LE/BE, UTF-8, UTF-16 LE/BE)
    $bomEncoding = $null
    $bomOffset = 0

    if ($Bytes.Length -ge 4 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE -and $Bytes[2] -eq 0x00 -and $Bytes[3] -eq 0x00)
    {
        $bomEncoding = New-Object System.Text.UTF32Encoding($false, $true, $true)
        $bomOffset = 4
    }
    elseif ($Bytes.Length -ge 4 -and $Bytes[0] -eq 0x00 -and $Bytes[1] -eq 0x00 -and $Bytes[2] -eq 0xFE -and $Bytes[3] -eq 0xFF)
    {
        $bomEncoding = New-Object System.Text.UTF32Encoding($true, $true, $true)
        $bomOffset = 4
    }
    elseif ($Bytes.Length -ge 3 -and $Bytes[0] -eq 0xEF -and $Bytes[1] -eq 0xBB -and $Bytes[2] -eq 0xBF)
    {
        $bomEncoding = New-Object System.Text.UTF8Encoding($true, $true)
        $bomOffset = 3
    }
    elseif ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFF -and $Bytes[1] -eq 0xFE)
    {
        $bomEncoding = New-Object System.Text.UnicodeEncoding($false, $true, $true)
        $bomOffset = 2
    }
    elseif ($Bytes.Length -ge 2 -and $Bytes[0] -eq 0xFE -and $Bytes[1] -eq 0xFF)
    {
        $bomEncoding = New-Object System.Text.UnicodeEncoding($true, $true, $true)
        $bomOffset = 2
    }

    if ($null -ne $bomEncoding)
    {
        try
        {
            $decoded = $bomEncoding.GetString($Bytes, $bomOffset, $Bytes.Length - $bomOffset)
            if (-not (Test-DecodedTextPlausibility -DecodedText $decoded))
            {
                return @{ Success = $false; Text = $null; Error = 'Ignore file contains binary control characters.' }
            }
            return @{ Success = $true; Text = $decoded; Error = $null }
        }
        catch
        {
            return @{ Success = $false; Text = $null; Error = "Ignore file has invalid encoded byte sequence: $($_.Exception.Message)" }
        }
    }

    # 2. Check magic binary signatures
    $magicHit = Test-MagicBinarySignature -Bytes $Bytes
    if ($null -ne $magicHit)
    {
        return @{ Success = $false; Text = $null; Error = "Ignore file appears to be binary ($magicHit)." }
    }

    # 3. Check BOM-less UTF-16 before NUL rejection
    $utf16Guess = Test-Utf16WithoutBom -Bytes $Bytes
    if ($null -ne $utf16Guess)
    {
        $isBigEndian = ($utf16Guess -eq 'UTF-16BE-NoBOM')
        $utf16Strict = New-Object System.Text.UnicodeEncoding($isBigEndian, $false, $true)
        try
        {
            $decoded16 = $utf16Strict.GetString($Bytes)
            if (Test-DecodedTextPlausibility -DecodedText $decoded16)
            {
                return @{ Success = $true; Text = $decoded16; Error = $null }
            }
        }
        catch
        {
            # Fall through to NUL check
        }
    }

    # 4. Reject raw NUL bytes
    $checkLimit = [Math]::Min($Bytes.Length, 65536)
    for ($i = 0; $i -lt $checkLimit; $i++)
    {
        if ($Bytes[$i] -eq 0x00)
        {
            return @{ Success = $false; Text = $null; Error = 'Ignore file contains NUL bytes (binary data).' }
        }
    }

    # 5. Strict UTF-8 decoding and plausibility check
    $utf8Strict = New-Object System.Text.UTF8Encoding($false, $true)
    try
    {
        $decodedUtf8 = $utf8Strict.GetString($Bytes)
        if (-not (Test-DecodedTextPlausibility -DecodedText $decodedUtf8))
        {
            return @{ Success = $false; Text = $null; Error = 'Ignore file contains excessive non-printable control characters.' }
        }
        return @{ Success = $true; Text = $decodedUtf8; Error = $null }
    }
    catch
    {
        return @{ Success = $false; Text = $null; Error = 'Ignore file is not valid UTF-8 text.' }
    }
}

function Read-ArchiveLensIgnoreFileFromDisk
{
    <#
    .SYNOPSIS
    Safely reads and validates an ignore file from disk with 1 MB size cap and binary/text validation.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath
    )

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf))
    {
        return @{ Exists = $false; Success = $false; Text = $null; Error = "Ignore file not found at '$FilePath'." }
    }

    try
    {
        $fInfo = [System.IO.FileInfo]::new($FilePath)
        if (($fInfo.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
        {
            return @{ Exists = $true; Success = $false; Text = $null; Error = "Ignore file '$FilePath' is a symbolic link or reparse point." }
        }

        if ($fInfo.Length -gt $script:MaxIgnoreFileBytes)
        {
            return @{ Exists = $true; Success = $false; Text = $null; Error = "Ignore file '$FilePath' exceeds maximum allowed size of 1 MB ($($fInfo.Length) bytes)." }
        }

        $bytes = [System.IO.File]::ReadAllBytes($FilePath)
        $decoded = ConvertFrom-ArchiveLensIgnoreBytes -Bytes $bytes
        return @{
            Exists  = $true
            Success = $decoded.Success
            Text    = $decoded.Text
            Error   = $decoded.Error
        }
    }
    catch
    {
        return @{ Exists = $true; Success = $false; Text = $null; Error = "Failed to read ignore file '$FilePath': $($_.Exception.Message)" }
    }
}

function ConvertFrom-ArchiveLensIgnoreContent
{
    <#
    .SYNOPSIS
    Parses .gitignore-syntax text into structured rule hashtables scoped to BaseDir.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Content,

        [Parameter()]
        [AllowEmptyString()]
        [string]$BaseDir = '',

        [Parameter(Mandatory = $true)]
        [ValidateSet('ArchiveIgnore', 'ExplicitIgnore', 'GitIgnore')]
        [string]$SourceType,

        [Parameter(Mandatory = $true)]
        [string]$SourceLabel
    )

    $rules = [System.Collections.Generic.List[hashtable]]::new()
    if ([string]::IsNullOrEmpty($Content))
    {
        return ,$rules
    }

    $normalizedBaseDir = ''
    if (-not [string]::IsNullOrWhiteSpace($BaseDir))
    {
        $normalizedBaseDir = (ConvertTo-ArchiveRelativePath -RelativePath $BaseDir).TrimEnd('/')
    }

    $lines = $Content -split "\r\n|\n|\r"
    foreach ($rawLine in $lines)
    {
        if ([string]::IsNullOrEmpty($rawLine))
        {
            continue
        }

        # 1. Strip unescaped trailing ASCII spaces (preserving '\ ')
        $end = $rawLine.Length
        while ($end -gt 0 -and $rawLine[$end - 1] -eq [char]' ')
        {
            $bsCount = 0
            $idx = $end - 2
            while ($idx -ge 0 -and $rawLine[$idx] -eq [char]'\')
            {
                $bsCount++
                $idx--
            }
            if (($bsCount % 2) -eq 1)
            {
                break
            }
            $end--
        }

        if ($end -eq 0)
        {
            continue
        }

        $line = $rawLine.Substring(0, $end)

        # 2. Skip comments (unescaped leading '#')
        if ($line[0] -eq [char]'#')
        {
            continue
        }

        $displayRule = $line

        # 3. Detect negation (unescaped leading '!')
        $isNegated = $false
        $pattern = $line
        if ($pattern[0] -eq [char]'!')
        {
            $isNegated = $true
            $pattern = $pattern.Substring(1)
            if ([string]::IsNullOrEmpty($pattern))
            {
                continue
            }
        }

        # 4. Detect directory-only rule (unescaped trailing '/')
        $directoryOnly = $false
        if ($pattern.Length -gt 0 -and $pattern[$pattern.Length - 1] -eq [char]'/')
        {
            $bsCount = 0
            $idx = $pattern.Length - 2
            while ($idx -ge 0 -and $pattern[$idx] -eq [char]'\')
            {
                $bsCount++
                $idx--
            }
            if (($bsCount % 2) -eq 0)
            {
                $directoryOnly = $true
                $pattern = $pattern.TrimEnd('/')
            }
        }

        if ([string]::IsNullOrEmpty($pattern))
        {
            continue
        }

        # 5. Detect anchoring (leading or internal '/' remaining after trailing '/' removal)
        $isAnchored = ($pattern.IndexOf([char]'/') -ge 0)
        if ($pattern[0] -eq [char]'/')
        {
            $pattern = $pattern.TrimStart('/')
        }

        if ([string]::IsNullOrEmpty($pattern))
        {
            continue
        }

        # 6. Split into segments and collapse redundant consecutive '**'
        $rawSegments = $pattern.Split([char[]]@('/'), [System.StringSplitOptions]::RemoveEmptyEntries)
        if ($rawSegments.Length -eq 0)
        {
            continue
        }

        $collapsed = [System.Collections.Generic.List[string]]::new($rawSegments.Length)
        foreach ($seg in $rawSegments)
        {
            if ($seg -eq '**' -and $collapsed.Count -gt 0 -and $collapsed[$collapsed.Count - 1] -eq '**')
            {
                continue
            }
            $collapsed.Add($seg)
        }

        $rules.Add(@{
            RawRule         = $displayRule
            BaseDir         = $normalizedBaseDir
            SourceType      = $SourceType
            SourceLabel     = $SourceLabel
            IsNegated       = $isNegated
            DirectoryOnly   = $directoryOnly
            IsAnchored      = $isAnchored
            PatternSegments = $collapsed.ToArray()
        })
    }

    return ,$rules
}

function Format-ArchiveLensIgnoreReason
{
    <#
    .SYNOPSIS
    Produces a consistent, greppable diagnostic reason string for files excluded by ignore rules.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$Rule
    )

    switch ($Rule.SourceType)
    {
        'ArchiveIgnore' {
            return "Excluded by .archivelensignore rule ('$($Rule.RawRule)')"
        }
        'ExplicitIgnore' {
            if (-not [string]::IsNullOrWhiteSpace($Rule.SourceLabel))
            {
                return "Excluded by .archivelensignore rule ('$($Rule.RawRule)'; -IgnoreFiles: $($Rule.SourceLabel))"
            }
            return "Excluded by .archivelensignore rule ('$($Rule.RawRule)'; -IgnoreFiles)"
        }
        'GitIgnore' {
            if ([string]::Equals($Rule.SourceLabel, '.gitignore', [System.StringComparison]::OrdinalIgnoreCase))
            {
                return "Excluded by .gitignore rule ('$($Rule.RawRule)')"
            }
            return "Excluded by .gitignore rule ('$($Rule.RawRule)'; $($Rule.SourceLabel))"
        }
        default {
            return "Excluded by .archivelensignore rule ('$($Rule.RawRule)')"
        }
    }
}

function New-ArchiveLensIgnoreRuleSet
{
    <#
    .SYNOPSIS
    Discovers, validates, and compiles ignore rules in strict precedence order:
      1. Archive .gitignore files (only when -UseGitIgnore is set, shallowest to deepest)
      2. Archive root (or single-root wrapper) .archivelensignore (unless -NoRootIgnore)
      3. Explicit -IgnoreFiles entries in exact left-to-right order (always applied last)
    Returns $null when zero rules are active.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [AllowEmptyCollection()]
        [object[]]$DiscoveredEntries = @(),

        [Parameter()]
        [AllowNull()]
        [string]$ExtractRootDirectory = $null,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$PreloadedArchiveIgnoreEntries = $null,

        [Parameter()]
        [switch]$UseGitIgnore,

        [Parameter()]
        [switch]$NoRootIgnore,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$ExplicitIgnoreFiles = $null,

        [Parameter()]
        [switch]$CaseSensitiveIgnore,

        [Parameter()]
        [switch]$SevenZipFastListOnly,

        [Parameter()]
        [string]$ArchiveFormat = '',

        [Parameter()]
        [switch]$DisableSingleRootWrapperDiscovery
    )

    $allRules = [System.Collections.Generic.List[hashtable]]::new()
    $loadedSources = [System.Collections.Generic.List[string]]::new()

    $relPaths = [System.Collections.Generic.List[string]]::new()
    if ($null -ne $DiscoveredEntries)
    {
        foreach ($de in $DiscoveredEntries)
        {
            if ($null -ne $de -and -not [string]::IsNullOrWhiteSpace($de.RelativePath))
            {
                $relPaths.Add([string]$de.RelativePath)
            }
        }
    }
    $singleRootPrefix = if ($DisableSingleRootWrapperDiscovery)
    {
        $null
    }
    else
    {
        Get-ArchiveSingleRootPrefix -RelativePaths $relPaths.ToArray()
    }

    # 1. Layer 1 & Layer 2: Archive-embedded .gitignore and .archivelensignore
    if ($SevenZipFastListOnly)
    {
        # Warn if archive-embedded ignore files were seen in 7-Zip listing without -DeepScan
        $skippedEmbedded = [System.Collections.Generic.List[string]]::new()
        foreach ($rp in $relPaths)
        {
            if ($rp -match '(^|/)\.git(/|$)')
            {
                continue
            }

            if ($UseGitIgnore)
            {
                $fName = [System.IO.Path]::GetFileName($rp)
                if ([string]::Equals($fName, '.gitignore', [System.StringComparison]::OrdinalIgnoreCase))
                {
                    $skippedEmbedded.Add($rp)
                    continue
                }
            }

            if (-not $NoRootIgnore)
            {
                $isRootArchiveIgnore = [string]::Equals($rp, '.archivelensignore', [System.StringComparison]::OrdinalIgnoreCase)
                $isWrappedArchiveIgnore = (-not [string]::IsNullOrWhiteSpace($singleRootPrefix)) -and
                        [string]::Equals($rp, "$singleRootPrefix/.archivelensignore", [System.StringComparison]::OrdinalIgnoreCase)
                if ($isRootArchiveIgnore -or $isWrappedArchiveIgnore)
                {
                    $skippedEmbedded.Add($rp)
                }
            }
        }

        if ($skippedEmbedded.Count -gt 0)
        {
            $foundSummary = ($skippedEmbedded | Select-Object -Unique) -join ', '
            Write-Warning "Archive-embedded ignore file(s) ($foundSummary) detected in $ArchiveFormat archive during fast -ListOnly scan. Pass -DeepScan to evaluate archive-embedded ignore rules for 7-Zip formats (explicit -IgnoreFiles rules still apply)."
        }
    }
    elseif ($null -ne $PreloadedArchiveIgnoreEntries)
    {
        # Fast -ListOnly ZIP mode (entries read directly from open ZipArchive stream in memory)
        $gitEntries = [System.Collections.Generic.List[object]]::new()
        $archiveIgnoreEntry = $null

        foreach ($entry in $PreloadedArchiveIgnoreEntries)
        {
            if ($entry.SourceType -eq 'GitIgnore')
            {
                $gitEntries.Add($entry)
            }
            elseif ($entry.SourceType -eq 'ArchiveIgnore')
            {
                $archiveIgnoreEntry = $entry
            }
        }

        if ($UseGitIgnore -and $gitEntries.Count -gt 0)
        {
            $sortedGit = @($gitEntries | Sort-Object -Property @{ Expression = { ($_.BaseDir.Split([char[]]@('/'), [System.StringSplitOptions]::RemoveEmptyEntries)).Count } }, @{ Expression = { $_.RelativePath } } -Culture 'en-US')
            foreach ($ge in $sortedGit)
            {
                if (-not [string]::IsNullOrWhiteSpace($ge.ReadError))
                {
                    Write-Warning "Skipping archive .gitignore '$($ge.RelativePath)': $($ge.ReadError)"
                    continue
                }
                $decoded = ConvertFrom-ArchiveLensIgnoreBytes -Bytes $ge.Bytes
                if (-not $decoded.Success)
                {
                    Write-Warning "Skipping archive .gitignore '$($ge.RelativePath)': $($decoded.Error)"
                    continue
                }
                $srcLabel = if ([string]::IsNullOrWhiteSpace($ge.BaseDir) -or (-not [string]::IsNullOrWhiteSpace($singleRootPrefix) -and [string]::Equals($ge.BaseDir, $singleRootPrefix, [System.StringComparison]::OrdinalIgnoreCase))) { '.gitignore' } else { $ge.RelativePath }
                $parsed = ConvertFrom-ArchiveLensIgnoreContent -Content $decoded.Text -BaseDir $ge.BaseDir -SourceType 'GitIgnore' -SourceLabel $srcLabel
                foreach ($r in $parsed) { $allRules.Add($r) }
                $loadedSources.Add("archive:$($ge.RelativePath)")
            }
        }

        if (-not $NoRootIgnore -and $null -ne $archiveIgnoreEntry)
        {
            if (-not [string]::IsNullOrWhiteSpace($archiveIgnoreEntry.ReadError))
            {
                Write-Warning "Skipping archive .archivelensignore '$($archiveIgnoreEntry.RelativePath)': $($archiveIgnoreEntry.ReadError)"
            }
            else
            {
                $decoded = ConvertFrom-ArchiveLensIgnoreBytes -Bytes $archiveIgnoreEntry.Bytes
                if (-not $decoded.Success)
                {
                    Write-Warning "Skipping archive .archivelensignore '$($archiveIgnoreEntry.RelativePath)': $($decoded.Error)"
                }
                else
                {
                    $parsed = ConvertFrom-ArchiveLensIgnoreContent -Content $decoded.Text -BaseDir $archiveIgnoreEntry.BaseDir -SourceType 'ArchiveIgnore' -SourceLabel $archiveIgnoreEntry.RelativePath
                    foreach ($r in $parsed) { $allRules.Add($r) }
                    $loadedSources.Add("archive:$($archiveIgnoreEntry.RelativePath)")
                }
            }
        }
    }
    elseif (-not [string]::IsNullOrWhiteSpace($ExtractRootDirectory) -and $null -ne $DiscoveredEntries)
    {
        # Full extraction or -ListOnly -DeepScan mode (read from isolated temp extract directory)
        if ($UseGitIgnore)
        {
            $gitCandidates = [System.Collections.Generic.List[object]]::new()
            foreach ($de in $DiscoveredEntries)
            {
                if ($de.IsReparse) { continue }
                if ($de.RelativePath -match '(^|/)\.git(/|$)') { continue }
                $fName = [System.IO.Path]::GetFileName($de.RelativePath)
                if ([string]::Equals($fName, '.gitignore', [System.StringComparison]::OrdinalIgnoreCase))
                {
                    $slashIdx = $de.RelativePath.LastIndexOf([char]'/')
                    $baseDir = if ($slashIdx -gt 0) { $de.RelativePath.Substring(0, $slashIdx) } else { '' }
                    $depth = if ([string]::IsNullOrEmpty($baseDir)) { 0 } else { ($baseDir.Split([char]'/')).Length }
                    $gitCandidates.Add([PSCustomObject]@{
                        RelativePath = $de.RelativePath
                        FullName     = $de.FileInfo.FullName
                        BaseDir      = $baseDir
                        Depth        = $depth
                    })
                }
            }

            $sortedGit = @($gitCandidates | Sort-Object -Property @{ Expression = { $_.Depth } }, @{ Expression = { $_.RelativePath } } -Culture 'en-US')
            foreach ($gc in $sortedGit)
            {
                $readRes = Read-ArchiveLensIgnoreFileFromDisk -FilePath $gc.FullName
                if (-not $readRes.Success)
                {
                    Write-Warning "Skipping archive .gitignore '$($gc.RelativePath)': $($readRes.Error)"
                    continue
                }
                $srcLabel = if ([string]::IsNullOrEmpty($gc.BaseDir) -or (-not [string]::IsNullOrWhiteSpace($singleRootPrefix) -and [string]::Equals($gc.BaseDir, $singleRootPrefix, [System.StringComparison]::OrdinalIgnoreCase))) { '.gitignore' } else { $gc.RelativePath }
                $parsed = ConvertFrom-ArchiveLensIgnoreContent -Content $readRes.Text -BaseDir $gc.BaseDir -SourceType 'GitIgnore' -SourceLabel $srcLabel
                foreach ($r in $parsed) { $allRules.Add($r) }
                $loadedSources.Add("archive:$($gc.RelativePath)")
            }
        }

        if (-not $NoRootIgnore)
        {
            $rootIgnoreEntry = $null
            $wrappedIgnoreEntry = $null

            foreach ($de in $DiscoveredEntries)
            {
                if ($de.IsReparse) { continue }
                if ([string]::Equals($de.RelativePath, '.archivelensignore', [System.StringComparison]::OrdinalIgnoreCase))
                {
                    $rootIgnoreEntry = $de
                    break
                }
                if (-not [string]::IsNullOrWhiteSpace($singleRootPrefix) -and
                        [string]::Equals($de.RelativePath, "$singleRootPrefix/.archivelensignore", [System.StringComparison]::OrdinalIgnoreCase))
                {
                    $wrappedIgnoreEntry = $de
                }
            }

            $selectedArchiveIgnore = if ($null -ne $rootIgnoreEntry) { $rootIgnoreEntry } else { $wrappedIgnoreEntry }
            if ($null -ne $selectedArchiveIgnore)
            {
                $ignoreBaseDir = if ($null -ne $rootIgnoreEntry) { '' } else { $singleRootPrefix }
                $readRes = Read-ArchiveLensIgnoreFileFromDisk -FilePath $selectedArchiveIgnore.FileInfo.FullName
                if (-not $readRes.Success)
                {
                    Write-Warning "Skipping archive .archivelensignore '$($selectedArchiveIgnore.RelativePath)': $($readRes.Error)"
                }
                else
                {
                    $parsed = ConvertFrom-ArchiveLensIgnoreContent -Content $readRes.Text -BaseDir $ignoreBaseDir -SourceType 'ArchiveIgnore' -SourceLabel $selectedArchiveIgnore.RelativePath
                    foreach ($r in $parsed) { $allRules.Add($r) }
                    $loadedSources.Add("archive:$($selectedArchiveIgnore.RelativePath)")
                }
            }
        }
    }

    # 2. Layer 3: Explicit -IgnoreFiles entries (always applied last in exact left-to-right order)
    if ($null -ne $ExplicitIgnoreFiles -and $ExplicitIgnoreFiles.Count -gt 0)
    {
        foreach ($explicitItem in $ExplicitIgnoreFiles)
        {
            if ($null -eq $explicitItem)
            {
                continue
            }

            $itemPath = $null
            $itemLabel = $null
            $itemContent = $null

            if ($explicitItem -is [string])
            {
                $itemPath = [string]$explicitItem
                $itemLabel = [System.IO.Path]::GetFileName($itemPath)
            }
            else
            {
                $itemPath = [string]$explicitItem.Path
                $itemLabel = if (-not [string]::IsNullOrWhiteSpace([string]$explicitItem.Label)) { [string]$explicitItem.Label } else { [System.IO.Path]::GetFileName($itemPath) }
                $itemContent = $explicitItem.Content
            }

            if ([string]::IsNullOrWhiteSpace($itemPath))
            {
                continue
            }

            if ($null -eq $itemContent)
            {
                if (Test-Path -LiteralPath $itemPath -PathType Container)
                {
                    throw [System.ArgumentException]::new("Explicit -IgnoreFiles '$itemPath' points to a directory, not a file.")
                }

                $explicitRead = Read-ArchiveLensIgnoreFileFromDisk -FilePath $itemPath
                if (-not $explicitRead.Exists)
                {
                    throw [System.IO.FileNotFoundException]::new("Explicit ignore file not found at '$itemPath'.", $itemPath)
                }
                if (-not $explicitRead.Success)
                {
                    throw [System.IO.InvalidDataException]::new("Explicit -IgnoreFiles '$itemPath' is invalid: $($explicitRead.Error)")
                }
                $itemContent = $explicitRead.Text
            }

            $parsed = ConvertFrom-ArchiveLensIgnoreContent -Content $itemContent -BaseDir '' -SourceType 'ExplicitIgnore' -SourceLabel $itemLabel
            foreach ($r in $parsed) { $allRules.Add($r) }
            $loadedSources.Add("explicit:$itemPath")
        }
    }

    if ($allRules.Count -eq 0)
    {
        return $null
    }

    # Lazily initialize matcher only when active rules exist
    $useNative = Initialize-ArchiveLensIgnoreMatcher
    $dirComparer = if ($CaseSensitiveIgnore) { [System.StringComparer]::Ordinal } else { [System.StringComparer]::OrdinalIgnoreCase }

    Write-Verbose "Loaded $($allRules.Count) ignore rule(s) from: $($loadedSources -join ', ')"

    return @{
        Rules          = $allRules.ToArray()
        CaseSensitive  = $CaseSensitiveIgnore.IsPresent
        UseNative      = $useNative
        DirectoryCache = [System.Collections.Generic.Dictionary[string, object]]::new($dirComparer)
        LoadedSources  = $loadedSources.ToArray()
    }
}

function Invoke-ArchiveLensRulesOnPath
{
    <#
    .SYNOPSIS
    Evaluates all in-scope rules against a single candidate path (either a directory or a file) using last-match-wins semantics.
    Returns the winning excluding rule hashtable, or $null if not excluded (or negated).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$IgnoreRuleSet,

        [Parameter(Mandatory = $true)]
        [string]$CandidatePath,

        [Parameter(Mandatory = $true)]
        [bool]$IsDirectory
    )

    $caseSensitive = [bool]$IgnoreRuleSet.CaseSensitive
    $useNative = [bool]$IgnoreRuleSet.UseNative
    $strComparison = if ($caseSensitive) { [System.StringComparison]::Ordinal } else { [System.StringComparison]::OrdinalIgnoreCase }

    $rootSegments = $CandidatePath.Split([char]'/')
    $lastMatchedRule = $null

    foreach ($rule in $IgnoreRuleSet.Rules)
    {
        if ($rule.DirectoryOnly -and -not $IsDirectory)
        {
            continue
        }

        $targetSegments = $rootSegments
        $baseDir = [string]$rule.BaseDir

        if ($baseDir.Length -gt 0)
        {
            # Rule is scoped strictly to entries inside "$baseDir/"
            $prefixLen = $baseDir.Length
            if ($CandidatePath.Length -le ($prefixLen + 1) -or
                    $CandidatePath[$prefixLen] -ne [char]'/' -or
                    -not $CandidatePath.StartsWith($baseDir, $strComparison))
            {
                continue
            }

            $scopedPath = $CandidatePath.Substring($prefixLen + 1)
            $targetSegments = $scopedPath.Split([char]'/')
        }

        $matched = if ($useNative)
        {
            [ArchiveLens.Internal.IgnoreMatcherEngine]::MatchSegments(
                [string[]]$targetSegments,
                [string[]]$rule.PatternSegments,
                [bool]$rule.IsAnchored,
                $caseSensitive
            )
        }
        else
        {
            Test-ArchiveLensGlobSegmentsFallback `
                -PathSegments ([string[]]$targetSegments) `
                -PatternSegments ([string[]]$rule.PatternSegments) `
                -IsAnchored ([bool]$rule.IsAnchored) `
                -CaseSensitive $caseSensitive
        }

        if ($matched)
        {
            $lastMatchedRule = $rule
        }
    }

    if ($null -ne $lastMatchedRule -and -not $lastMatchedRule.IsNegated)
    {
        return $lastMatchedRule
    }

    return $null
}

function Test-ArchiveLensIgnoreMatch
{
    <#
    .SYNOPSIS
    Tests whether a file's normalized relative path is excluded by an active IgnoreRuleSet,
    honoring .gitignore directory pruning semantics with memoized ancestor directory evaluation.
    Returns @{ Status = 'Excluded'; Reason = '...' } when excluded, or $null when included.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [hashtable]$IgnoreRuleSet,

        [Parameter(Mandatory = $true)]
        [string]$RelativePath
    )

    $normalizedPath = ConvertTo-ArchiveRelativePath -RelativePath $RelativePath
    if ([string]::IsNullOrEmpty($normalizedPath))
    {
        return $null
    }

    $segments = $normalizedPath.Split([char]'/')
    $dirCache = $IgnoreRuleSet.DirectoryCache

    # 1. Check ancestor directories first (.gitignore directory pruning semantics)
    if ($segments.Length -gt 1)
    {
        $currentDir = ''
        for ($i = 0; $i -lt ($segments.Length - 1); $i++)
        {
            $currentDir = if ($i -eq 0) { $segments[0] } else { "$currentDir/$($segments[$i])" }

            [object]$cachedDecision = $null
            if (-not $dirCache.TryGetValue($currentDir, [ref]$cachedDecision))
            {
                $cachedDecision = Invoke-ArchiveLensRulesOnPath `
                    -IgnoreRuleSet $IgnoreRuleSet `
                    -CandidatePath $currentDir `
                    -IsDirectory $true
                $dirCache[$currentDir] = $cachedDecision
            }

            if ($null -ne $cachedDecision)
            {
                return @{
                    Status = 'Excluded'
                    Reason = (Format-ArchiveLensIgnoreReason -Rule $cachedDecision)
                }
            }
        }
    }

    # 2. Evaluate the file path itself
    $fileRule = Invoke-ArchiveLensRulesOnPath `
        -IgnoreRuleSet $IgnoreRuleSet `
        -CandidatePath $normalizedPath `
        -IsDirectory $false

    if ($null -ne $fileRule)
    {
        return @{
            Status = 'Excluded'
            Reason = (Format-ArchiveLensIgnoreReason -Rule $fileRule)
        }
    }

    return $null
}