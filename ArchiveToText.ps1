<#
.SYNOPSIS
Command-line script wrapper for ArchiveLens (Convert-ArchiveToText).

.DESCRIPTION
Invoked by the Windows CMD launcher (ArchiveToText.cmd) or directly from PowerShell.
Forwards arguments to Convert-ArchiveToText, expands comma-separated -ExcludePattern values for CMD usability,
isolates warnings to stderr in -Stdout streaming mode, and propagates exit codes (0 = success, 1 = fatal error,
2 = partial success).

.PARAMETER ArchivePath
Path to the input archive (.zip, .rar, .7z, .tar, .gz, .tgz, .bz2, .xz, or .zst).

.PARAMETER OutputPath
Destination report path (.txt or .json). Pass '-' to stream directly to stdout.

.PARAMETER AsJson
Emits deterministic UTF-8 (no BOM) JSON instead of the text report.

.PARAMETER Stdout
Streams the generated report directly to stdout without creating a file on disk.

.PARAMETER Password
Optional SecureString password for decrypting encrypted .zip, .rar, or .7z archives.

.PARAMETER PasswordPlaintext
Optional plaintext password convenience parameter (alias: -Pass) for headless scripts and CMD usage.
For safer CI/CD usage, prefer -Password or the ARCHIVELENS_PASSWORD environment variable.

.PARAMETER ExcludePattern
One or more wildcard patterns to exclude. Accepts PowerShell string arrays or a quoted comma-separated string from CMD (e.g., "*.min.js,dist/*").

.PARAMETER IgnoreFile
Explicit custom ignore file path (.gitignore syntax), evaluated last with highest ignore-rule precedence.

.PARAMETER UseGitIgnore
Opt-in switch to also honor .gitignore files inside the archive (.archivelensignore rules take priority).

.PARAMETER NoIgnoreFile
Disables automatic discovery of archive-embedded and host-directory .archivelensignore files.

.PARAMETER CaseSensitiveIgnore
Enables case-sensitive matching for ignore rules (case-insensitive by default on Windows).

.PARAMETER Help
Displays command-line usage instructions and exits with code 0. Also triggered by /?, -?, -h, or --help.

.PARAMETER Version
Displays the ArchiveLens version and exits with code 0. Also triggered by --version.

.EXAMPLE
ArchiveToText "C:\Projects\MyRepo.zip" -UseGitIgnore -EstimateTokens

.EXAMPLE
ArchiveToText "C:\Projects\Secret.7z" -Pass "MyPassword" -Force

.EXAMPLE
ArchiveToText "C:\Projects\MyRepo.zip" -ExcludePattern "*.min.js,dist/*" -AsJson -Stdout
#>
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute(
    'PSAvoidUsingPlainTextForPassword',
    '',
    Justification = 'Intentional opt-in headless CLI/CMD convenience parameter forwarded to Convert-ArchiveToText; immediately converted to SecureString internally while -Password [SecureString] and ARCHIVELENS_PASSWORD remain preferred.'
)]
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Position = 0)]
    [AllowEmptyString()]
    [string]$ArchivePath,

    [Parameter(Position = 1)]
    [AllowNull()]
    [AllowEmptyString()]
    [string]$OutputPath,

    [Parameter()]
    [switch]$AsJson,

    [Parameter()]
    [switch]$Stdout,

    [Parameter()]
    [string]$SevenZipPath,

    [Parameter()]
    [System.Security.SecureString]$Password,

    [Parameter()]
    [Alias('Pass')]
    [string]$PasswordPlaintext,

    [Parameter()]
    [switch]$IncludeGit,

    [Parameter()]
    [switch]$ExcludeSensitive,

    [Parameter()]
    [string[]]$ExcludePattern = @(),

    [Parameter()]
    [string]$IgnoreFile,

    [Parameter()]
    [switch]$UseGitIgnore,

    [Parameter()]
    [switch]$NoIgnoreFile,

    [Parameter()]
    [switch]$CaseSensitiveIgnore,

    [Parameter()]
    [int]$MaxFileSizeMB,

    [Parameter()]
    [int]$MaxTotalSizeMB,

    [Parameter()]
    [int]$MaxEntryCount,

    [Parameter()]
    [int]$FallbackEncodingCodePage,

    [Parameter()]
    [switch]$NoInteractive,

    [Parameter()]
    [switch]$ListOnly,

    [Parameter()]
    [switch]$DeepScan,

    [Parameter()]
    [switch]$SaveReport,

    [Parameter()]
    [switch]$EstimateTokens,

    [Parameter()]
    [ValidateSet('heuristic', 'cl100k_base', 'o200k_base', 'claude')]
    [string]$TokenizerModel,

    [Parameter()]
    [switch]$Force,

    [Parameter()]
    [Alias('h')]
    [switch]$Help,

    [Parameter()]
    [switch]$Version
)

$ErrorActionPreference = 'Stop'

$moduleManifest = Join-Path -Path $PSScriptRoot -ChildPath 'ArchiveLens.psd1'
if (-not (Test-Path -LiteralPath $moduleManifest -PathType Leaf))
{
    [Console]::Error.WriteLine("ERROR: ArchiveLens.psd1 not found next to ArchiveToText.ps1 at '$PSScriptRoot'.")
    exit 1
}

try
{
    # 1. Fast-path CLI help (/?, -?, -h, --help, -Help) and version (--version, -Version)
    $trimmedFirstArg = if ($PSBoundParameters.ContainsKey('ArchivePath') -and $null -ne $ArchivePath) { $ArchivePath.Trim() } else { '' }
    $isVersionRequest = $Version.IsPresent -or (
        $trimmedFirstArg -ceq '--version' -and -not (Test-Path -LiteralPath $trimmedFirstArg -PathType Leaf)
    )
    $isHelpRequest = $Help.IsPresent -or (
        $trimmedFirstArg -in @('/?', '-?')
    ) -or (
        $trimmedFirstArg -in @('--help', '-h') -and -not (Test-Path -LiteralPath $trimmedFirstArg -PathType Leaf)
    )

    if ($isVersionRequest -or $isHelpRequest)
    {
        $manifestMeta = Import-PowerShellDataFile -Path $moduleManifest -ErrorAction Stop
        $cliVersion = [string]$manifestMeta['ModuleVersion']

        if ($isVersionRequest)
        {
            Write-Output "ArchiveLens v$cliVersion"
            exit 0
        }

        $helpText = @"
ArchiveLens v$cliVersion — Safe Archive-to-Text / JSON Inspector for LLMs & CI/CD

USAGE:
  ArchiveToText <ArchivePath> [OutputPath] [Options]
  ArchiveToText /? | -h | --help | -Help
  ArchiveToText --version | -Version

OUTPUT & FORMAT OPTIONS:
  -AsJson                     Emit RFC 8259 UTF-8 JSON (defaults output to .json)
  -Stdout                     Stream report directly to stdout (no file written)
  -ListOnly                   Dry-run inventory without embedding file contents
  -DeepScan                   Extract temporarily with -ListOnly for byte-level checks
  -SaveReport                 Save -ListOnly inventory report to -OutputPath
  -Force                      Overwrite existing output file

ENCRYPTION & PASSWORD OPTIONS:
  -Password <SecureString>    SecureString password (PowerShell; highest precedence)
  -PasswordPlaintext <String> Plaintext password for headless scripts/CMD (alias: -Pass)
  ARCHIVELENS_PASSWORD        Environment variable fallback (safer for CI/CMD)
                              Precedence: -Password -> -PasswordPlaintext -> ARCHIVELENS_PASSWORD
                              -> interactive prompt (up to 3 attempts unless -NoInteractive)

FILTERING & IGNORE OPTIONS:
  -IncludeGit                 Include files inside .git/ directories (excluded by default)
  -ExcludeSensitive           Authoritatively exclude secrets (.env*, *.pem, *.key, id_rsa*, etc.)
  -ExcludePattern <Patterns>  Wildcard exclusions; in CMD pass a quoted comma-separated list
                              (e.g., -ExcludePattern "*.min.js,dist/*")
  -IgnoreFile <Path>          Explicit .gitignore-syntax ignore file (highest ignore precedence)
  -UseGitIgnore               Also honor .gitignore files inside the archive (.archivelensignore wins)
  -NoIgnoreFile               Disable auto-discovery of archive and host .archivelensignore files
  -CaseSensitiveIgnore        Enable case-sensitive ignore matching (case-insensitive by default)

TOKEN ESTIMATION & LIMITS:
  -EstimateTokens             Add approximate per-file, content, and report LLM token counts
  -TokenizerModel <Profile>   heuristic (default) | cl100k_base | o200k_base | claude
  -SevenZipPath <Path>        Explicit path to 7z.exe for non-ZIP and encrypted ZIP formats
  -MaxFileSizeMB <1-500>      Max per-file text size in MB (default: 10)
  -MaxTotalSizeMB <1-10000>   Max cumulative uncompressed size in MB (default: 250)
  -MaxEntryCount <1-500000>   Max archive entries allowed (default: 10000)
  -FallbackEncodingCodePage   Fallback Windows code page (default: 1252; 0 disables)
  -NoInteractive              Disable interactive Read-Host prompts (paths and passwords)

EXIT CODES:
  0  Success
  1  Fatal error (missing file, wrong password, invalid arguments, safety limit, or I/O error)
  2  Partial success (report generated, but one or more files failed decoding)

EXAMPLES:
  ArchiveToText "C:\Projects\MyRepo.zip"
  ArchiveToText "C:\Projects\Encrypted.7z"
  ArchiveToText "C:\Projects\MyRepo.zip" -UseGitIgnore -EstimateTokens -TokenizerModel o200k_base
  ArchiveToText "C:\Projects\MyRepo.zip" -ExcludePattern "*.min.js,dist/*" -Force
  ArchiveToText "C:\Projects\MyRepo.zip" -AsJson -Stdout | jq ".summary"
"@
        Write-Output $helpText
        exit 0
    }

    # 2. Import ArchiveLens module and compute execution mode
    Import-Module -Name $moduleManifest -Force -ErrorAction Stop

    $outputPathBound = $PSBoundParameters.ContainsKey('OutputPath')
    $isDashStdoutToken = $outputPathBound -and (-not [string]::IsNullOrWhiteSpace($OutputPath)) -and ($OutputPath.Trim() -eq '-')
    $isNullOrEmptyOutputPath = $outputPathBound -and [string]::IsNullOrEmpty($OutputPath)
    $hasFileOutputPath = $outputPathBound -and (-not [string]::IsNullOrWhiteSpace($OutputPath)) -and (-not $isDashStdoutToken)
    $isExplicitStdoutToken = $isDashStdoutToken -or ($AsJson.IsPresent -and $isNullOrEmptyOutputPath)
    $isJsonExtension = $hasFileOutputPath -and
            $OutputPath.Trim().Trim('"').EndsWith('.json', [System.StringComparison]::OrdinalIgnoreCase)

    $isJsonMode = $AsJson.IsPresent -or $isJsonExtension
    $isStdoutMode = $Stdout.IsPresent -or $isExplicitStdoutToken -or ($isJsonMode -and $ListOnly.IsPresent -and -not $SaveReport.IsPresent)

    $invokeParams = @{}
    if (-not $isStdoutMode)
    {
        $invokeParams['PassThru'] = $true
    }

    if ($PSBoundParameters.ContainsKey('MaxFileSizeMB')) { $invokeParams['MaxFileSizeMB'] = $MaxFileSizeMB }
    if ($PSBoundParameters.ContainsKey('MaxTotalSizeMB')) { $invokeParams['MaxTotalSizeMB'] = $MaxTotalSizeMB }
    if ($PSBoundParameters.ContainsKey('MaxEntryCount')) { $invokeParams['MaxEntryCount'] = $MaxEntryCount }
    if ($PSBoundParameters.ContainsKey('FallbackEncodingCodePage')) { $invokeParams['FallbackEncodingCodePage'] = $FallbackEncodingCodePage }

    if ($PSBoundParameters.ContainsKey('ArchivePath'))
    {
        $invokeParams['ArchivePath'] = $ArchivePath
    }
    if ($outputPathBound)
    {
        $invokeParams['OutputPath'] = $OutputPath
    }
    if ($AsJson.IsPresent)
    {
        $invokeParams['AsJson'] = $true
    }
    if ($Stdout.IsPresent)
    {
        $invokeParams['Stdout'] = $true
    }
    if ($PSBoundParameters.ContainsKey('SevenZipPath'))
    {
        $invokeParams['SevenZipPath'] = $SevenZipPath
    }
    if ($PSBoundParameters.ContainsKey('Password'))
    {
        $invokeParams['Password'] = $Password
    }
    if ($PSBoundParameters.ContainsKey('PasswordPlaintext'))
    {
        $invokeParams['PasswordPlaintext'] = $PasswordPlaintext
    }
    if ($PSBoundParameters.ContainsKey('ExcludePattern'))
    {
        # Expand comma-separated values so Windows CMD users can pass -ExcludePattern "*.min.js,dist/*"
        $expandedExcludePatterns = [System.Collections.Generic.List[string]]::new()
        foreach ($rawPattern in $ExcludePattern)
        {
            if ([string]::IsNullOrWhiteSpace($rawPattern))
            {
                continue
            }
            foreach ($part in ($rawPattern -split ','))
            {
                $trimmedPart = $part.Trim()
                if (-not [string]::IsNullOrWhiteSpace($trimmedPart))
                {
                    $expandedExcludePatterns.Add($trimmedPart)
                }
            }
        }
        if ($expandedExcludePatterns.Count -gt 0)
        {
            $invokeParams['ExcludePattern'] = $expandedExcludePatterns.ToArray()
        }
    }
    if ($PSBoundParameters.ContainsKey('IgnoreFile'))
    {
        $invokeParams['IgnoreFile'] = $IgnoreFile
    }
    if ($UseGitIgnore.IsPresent)
    {
        $invokeParams['UseGitIgnore'] = $true
    }
    if ($NoIgnoreFile.IsPresent)
    {
        $invokeParams['NoIgnoreFile'] = $true
    }
    if ($CaseSensitiveIgnore.IsPresent)
    {
        $invokeParams['CaseSensitiveIgnore'] = $true
    }
    if ($IncludeGit.IsPresent)
    {
        $invokeParams['IncludeGit'] = $true
    }
    if ($ExcludeSensitive.IsPresent)
    {
        $invokeParams['ExcludeSensitive'] = $true
    }
    if ($NoInteractive.IsPresent)
    {
        $invokeParams['NoInteractive'] = $true
    }
    if ($Force.IsPresent)
    {
        $invokeParams['Force'] = $true
    }
    if ($ListOnly.IsPresent)
    {
        $invokeParams['ListOnly'] = $true
    }
    if ($DeepScan.IsPresent)
    {
        $invokeParams['DeepScan'] = $true
    }
    if ($SaveReport.IsPresent)
    {
        $invokeParams['SaveReport'] = $true
    }
    if ($EstimateTokens.IsPresent)
    {
        $invokeParams['EstimateTokens'] = $true
    }
    if ($PSBoundParameters.ContainsKey('TokenizerModel'))
    {
        $invokeParams['TokenizerModel'] = $TokenizerModel
    }
    if ($PSBoundParameters.ContainsKey('Verbose'))
    {
        $invokeParams['Verbose'] = $PSBoundParameters['Verbose']
    }
    if ($PSBoundParameters.ContainsKey('WhatIf'))
    {
        $invokeParams['WhatIf'] = $PSBoundParameters['WhatIf']
    }
    if ($PSBoundParameters.ContainsKey('Confirm'))
    {
        $invokeParams['Confirm'] = $PSBoundParameters['Confirm']
    }

    # 3. Execute in stdout streaming mode (warnings routed to stderr, pure payload to stdout)
    if ($isStdoutMode)
    {
        try
        {
            [Console]::OutputEncoding = [System.Text.UTF8Encoding]::new($false)
        }
        catch
        {
            # Ignore when running in a host without an attached console handle
        }

        $cmdWarnings = $null
        $invokeParams['WarningAction'] = 'SilentlyContinue'
        $invokeParams['WarningVariable'] = 'cmdWarnings'

        $stdoutPayload = Convert-ArchiveToText @invokeParams
        $exitCode = if ($null -ne $global:LASTEXITCODE) { [int]$global:LASTEXITCODE } else { 0 }

        if ($null -ne $cmdWarnings)
        {
            foreach ($warn in $cmdWarnings)
            {
                [Console]::Error.WriteLine("WARNING: $warn")
            }
        }

        if ($null -ne $stdoutPayload)
        {
            Write-Output $stdoutPayload
        }
        exit $exitCode
    }

    # 4. Execute in standard report/console mode and print CLI summary banner
    $summary = Convert-ArchiveToText @invokeParams

    if ($null -ne $summary)
    {
        $outputDisplay = if ([string]::IsNullOrWhiteSpace($summary.OutputPath)) { '(Console Only - Not Saved)' } else { $summary.OutputPath }
        Write-Host ("ArchiveLens v{0}: {1}" -f $summary.Version, $summary.Status)
        if ($summary.IsEncrypted)
        {
            $encBanner = if ($summary.WasDecrypted) { 'Encrypted (Decrypted successfully)' } else { 'Encrypted (Metadata only; not decrypted)' }
            Write-Host ("Encryption    : {0}" -f $encBanner)
        }
        Write-Host ("Output Report : {0}" -f $outputDisplay)
        Write-Host ("Summary Counts: Discovered={0} | Included={1} | Skipped={2} | Excluded={3} | Failed={4}" -f `
            $summary.DiscoveredCount, $summary.IncludedCount, $summary.SkippedCount, $summary.ExcludedCount, $summary.FailedCount)
        if ($null -ne $summary.TokenizerModel)
        {
            Write-Host ("Token Estimate: Content=~{0} | Report=~{1} (Profile: {2})" -f `
                $summary.EstimatedContentTokens, $summary.EstimatedTotalTokens, $summary.TokenizerModel)
        }
        exit $summary.ExitCode
    }

    # If -WhatIf was used, $summary is null and operation succeeded
    exit 0
}
catch
{
    [Console]::Error.WriteLine("ArchiveLens Fatal Error: $($_.Exception.Message)")
    exit 1
}