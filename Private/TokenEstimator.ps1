$script:TokenEstimatorInitialized = $false
$script:TokenEstimatorUseNativeEngine = $false

function Initialize-ArchiveLensTokenEstimator
{
    <#
    .SYNOPSIS
    Lazily compiles the C# 5.0-compatible token estimation helper once per session when -EstimateTokens is invoked.
    Falls back cleanly to a pure .NET UTF-8 byte/length heuristic if Add-Type compilation is restricted.
    #>
    [CmdletBinding()]
    param()

    if ($script:TokenEstimatorInitialized)
    {
        return $script:TokenEstimatorUseNativeEngine
    }

    $script:TokenEstimatorInitialized = $true

    if ($null -ne ([System.Management.Automation.PSTypeName]'ArchiveLens.Internal.TokenEstimatorEngine').Type)
    {
        $script:TokenEstimatorUseNativeEngine = $true
        return $true
    }

    $csharpSource = @'
using System;

namespace ArchiveLens.Internal
{
    public static class TokenEstimatorEngine
    {
        // Profile IDs: 0 = heuristic, 1 = cl100k_base, 2 = o200k_base, 3 = claude
        public static long EstimateTokens(string text, int profileId)
        {
            if (string.IsNullOrEmpty(text))
            {
                return 0L;
            }

            double wAsciiLetter;
            double wIdentBoundary;
            double wDigit;
            double wPunct;
            double wPunctRepeat;
            double wSpaceSingle;
            double wSpaceRun;
            double wTab;
            double wNewline;
            double wLatinExt;
            double wCyrillic;
            double wArabicPersian;
            double wCjk;
            double wEmoji;
            double wOtherUnicode;

            switch (profileId)
            {
                case 1: // cl100k_base
                    wAsciiLetter   = 0.242;
                    wIdentBoundary = 0.19;
                    wDigit         = 0.37;
                    wPunct         = 0.54;
                    wPunctRepeat   = 0.16;
                    wSpaceSingle   = 0.12;
                    wSpaceRun      = 0.23;
                    wTab           = 0.52;
                    wNewline       = 0.68;
                    wLatinExt      = 0.44;
                    wCyrillic      = 0.58;
                    wArabicPersian = 0.82;
                    wCjk           = 1.05;
                    wEmoji         = 2.30;
                    wOtherUnicode  = 0.86;
                    break;

                case 2: // o200k_base
                    wAsciiLetter   = 0.228;
                    wIdentBoundary = 0.17;
                    wDigit         = 0.34;
                    wPunct         = 0.49;
                    wPunctRepeat   = 0.14;
                    wSpaceSingle   = 0.11;
                    wSpaceRun      = 0.20;
                    wTab           = 0.46;
                    wNewline       = 0.60;
                    wLatinExt      = 0.34;
                    wCyrillic      = 0.40;
                    wArabicPersian = 0.52;
                    wCjk           = 0.78;
                    wEmoji         = 1.85;
                    wOtherUnicode  = 0.62;
                    break;

                case 3: // claude
                    wAsciiLetter   = 0.248;
                    wIdentBoundary = 0.20;
                    wDigit         = 0.38;
                    wPunct         = 0.56;
                    wPunctRepeat   = 0.17;
                    wSpaceSingle   = 0.12;
                    wSpaceRun      = 0.24;
                    wTab           = 0.54;
                    wNewline       = 0.70;
                    wLatinExt      = 0.41;
                    wCyrillic      = 0.51;
                    wArabicPersian = 0.70;
                    wCjk           = 0.94;
                    wEmoji         = 2.20;
                    wOtherUnicode  = 0.76;
                    break;

                default: // 0 = heuristic
                    wAsciiLetter   = 0.236;
                    wIdentBoundary = 0.18;
                    wDigit         = 0.36;
                    wPunct         = 0.52;
                    wPunctRepeat   = 0.15;
                    wSpaceSingle   = 0.12;
                    wSpaceRun      = 0.22;
                    wTab           = 0.50;
                    wNewline       = 0.65;
                    wLatinExt      = 0.38;
                    wCyrillic      = 0.48;
                    wArabicPersian = 0.66;
                    wCjk           = 0.90;
                    wEmoji         = 2.05;
                    wOtherUnicode  = 0.75;
                    break;
            }

            double total = 0.0;
            int len = text.Length;
            char prev = '\0';
            bool prevLower = false;
            bool prevUnderscore = false;

            for (int i = 0; i < len; i++)
            {
                char c = text[i];

                if (c < 0x80)
                {
                    if ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z'))
                    {
                        bool isUpper = (c >= 'A' && c <= 'Z');
                        total += wAsciiLetter;
                        if ((isUpper && prevLower) || prevUnderscore)
                        {
                            total += wIdentBoundary;
                        }
                        prevLower = !isUpper;
                        prevUnderscore = false;
                    }
                    else if (c >= '0' && c <= '9')
                    {
                        total += wDigit;
                        prevLower = false;
                        prevUnderscore = false;
                    }
                    else if (c == ' ')
                    {
                        total += (prev == ' ') ? wSpaceRun : wSpaceSingle;
                        prevLower = false;
                        prevUnderscore = false;
                    }
                    else if (c == '\n')
                    {
                        total += wNewline;
                        prevLower = false;
                        prevUnderscore = false;
                    }
                    else if (c == '\r')
                    {
                        // Ignore CR when paired with LF so CRLF and LF estimate consistently
                        if (i + 1 >= len || text[i + 1] != '\n')
                        {
                            total += wNewline;
                        }
                        prevLower = false;
                        prevUnderscore = false;
                    }
                    else if (c == '\t')
                    {
                        total += wTab;
                        prevLower = false;
                        prevUnderscore = false;
                    }
                    else if (c < 0x20 || c == 0x7F)
                    {
                        total += wPunct;
                        prevLower = false;
                        prevUnderscore = false;
                    }
                    else
                    {
                        total += (c == prev) ? wPunctRepeat : wPunct;
                        prevLower = false;
                        prevUnderscore = (c == '_');
                    }

                    prev = c;
                    continue;
                }

                prevLower = false;
                prevUnderscore = false;
                prev = c;

                if (char.IsHighSurrogate(c))
                {
                    if (i + 1 < len && char.IsLowSurrogate(text[i + 1]))
                    {
                        i++;
                    }
                    total += wEmoji;
                    continue;
                }

                int code = (int)c;
                if (code <= 0x024F)
                {
                    total += wLatinExt;
                }
                else if (code >= 0x0400 && code <= 0x052F)
                {
                    total += wCyrillic;
                }
                else if ((code >= 0x0600 && code <= 0x06FF) ||
                         (code >= 0x0750 && code <= 0x077F) ||
                         (code >= 0x08A0 && code <= 0x08FF) ||
                         (code >= 0xFB50 && code <= 0xFDFF) ||
                         (code >= 0xFE70 && code <= 0xFEFF))
                {
                    total += wArabicPersian;
                }
                else if ((code >= 0x3000 && code <= 0x9FFF) ||
                         (code >= 0xAC00 && code <= 0xD7AF) ||
                         (code >= 0xF900 && code <= 0xFAFF) ||
                         (code >= 0xFF00 && code <= 0xFFEF))
                {
                    total += wCjk;
                }
                else if ((code >= 0x2600 && code <= 0x27BF))
                {
                    total += wEmoji * 0.75;
                }
                else
                {
                    total += wOtherUnicode;
                }
            }

            long rounded = (long)Math.Round(total, MidpointRounding.AwayFromZero);
            return (rounded < 1L) ? 1L : rounded;
        }
    }
}
'@

    try
    {
        Add-Type -TypeDefinition $csharpSource -Language CSharp -ErrorAction Stop
        $script:TokenEstimatorUseNativeEngine = $true
    }
    catch
    {
        $script:TokenEstimatorUseNativeEngine = $false
        Write-Verbose "ArchiveLens token estimator could not compile inline C# helper ($( $_.Exception.Message )); using pure .NET UTF-8 fallback estimator."
    }

    return $script:TokenEstimatorUseNativeEngine
}

function Get-ArchiveLensTokenizerProfileId
{
    <#
    .SYNOPSIS
    Maps a validated tokenizer profile name to its integer profile ID.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [ValidateSet('heuristic', 'cl100k_base', 'o200k_base', 'claude')]
        [string]$TokenizerModel
    )

    switch ($TokenizerModel)
    {
        'cl100k_base' {
            return 1
        }
        'o200k_base'  {
            return 2
        }
        'claude'      {
            return 3
        }
        default       {
            return 0
        }
    }
}

function Measure-ArchiveLensTokenCount
{
    <#
    .SYNOPSIS
    Estimates the approximate LLM token count for an in-memory string using a calibrated heuristic profile.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$Text,

        [Parameter()]
        [ValidateSet('heuristic', 'cl100k_base', 'o200k_base', 'claude')]
        [string]$TokenizerModel = 'heuristic'
    )

    if ( [string]::IsNullOrEmpty($Text))
    {
        return 0L
    }

    $useNative = Initialize-ArchiveLensTokenEstimator
    if ($useNative)
    {
        $profileId = Get-ArchiveLensTokenizerProfileId -TokenizerModel $TokenizerModel
        return [ArchiveLens.Internal.TokenEstimatorEngine]::EstimateTokens($Text, $profileId)
    }

    # Pure .NET UTF-8 fallback estimator (used only if Add-Type is blocked by host policy)
    $utf8Bytes = [System.Text.Encoding]::UTF8.GetByteCount($Text)
    $charCount = $Text.Length
    $extraBytes = [Math]::Max(0, $utf8Bytes - $charCount)

    switch ($TokenizerModel)
    {
        'cl100k_base' {
            $asciiFactor = 0.275; $extraFactor = 0.50
        }
        'o200k_base'  {
            $asciiFactor = 0.250; $extraFactor = 0.34
        }
        'claude'      {
            $asciiFactor = 0.285; $extraFactor = 0.44
        }
        default       {
            $asciiFactor = 0.268; $extraFactor = 0.42
        }
    }

    $estimate = ($charCount * $asciiFactor) + ($extraBytes * $extraFactor)
    $rounded = [long][Math]::Round($estimate, [System.MidpointRounding]::AwayFromZero)
    return [long][Math]::Max(1L, $rounded)
}

function Measure-ArchiveLensSizeBasedTokenCount
{
    <#
    .SYNOPSIS
    Approximates token count purely from file byte size for fast -ListOnly runs (without -DeepScan).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [long]$SizeBytes,

        [Parameter()]
        [ValidateSet('heuristic', 'cl100k_base', 'o200k_base', 'claude')]
        [string]$TokenizerModel = 'heuristic'
    )

    if ($SizeBytes -le 0L)
    {
        return 0L
    }

    switch ($TokenizerModel)
    {
        'cl100k_base' {
            $bytesPerToken = 3.85
        }
        'o200k_base'  {
            $bytesPerToken = 4.15
        }
        'claude'      {
            $bytesPerToken = 3.75
        }
        default       {
            $bytesPerToken = 4.00
        }
    }

    $rounded = [long][Math]::Round($SizeBytes / $bytesPerToken, [System.MidpointRounding]::AwayFromZero)
    return [long][Math]::Max(1L, $rounded)
}