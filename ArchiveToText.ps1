<#
.SYNOPSIS
Command-line script wrapper for ArchiveLens (Convert-ArchiveToText).

.DESCRIPTION
Invoked by the Windows CMD launcher (ArchiveToText.cmd) or directly from PowerShell.
Forwards arguments to Convert-ArchiveToText, expands comma-separated -ExcludePattern and -IgnoreFiles values
for CMD usability, isolates warnings to stderr in -Stdout streaming mode, and propagates exit codes
(0 = success, 1 = fatal error, 2 = partial success).

.PARAMETER ArchivePath
Path to a local archive (.zip, .rar, .7z, .tar, .gz, .tgz, .bz2, .xz, or .zst), a local directory/folder (alias: -Path),
or a GitHub, GitLab (gitlab.com), or Hamgit (hamgit.ir) repository URL.

.PARAMETER OutputPath
Destination report path (.txt or .json). Pass '-' to stream directly to stdout.

.PARAMETER AsJson
Emits deterministic UTF-8 (no BOM) JSON instead of the text report.

.PARAMETER Stdout
Streams the generated report directly to stdout without creating a file on disk.

.PARAMETER SevenZipPath
Optional explicit path to 7z.exe for non-ZIP formats and encrypted .zip archives.

.PARAMETER Password
Optional SecureString password for decrypting encrypted .zip, .rar, or .7z archives.

.PARAMETER PasswordPlaintext
Optional plaintext password convenience parameter (alias: -Pass) for headless scripts and CMD usage.
For safer CI/CD usage, prefer -Password or the ARCHIVELENS_PASSWORD environment variable.

.PARAMETER GitToken
Optional SecureString Personal Access Token for private GitHub, GitLab, or Hamgit repositories (aliases: -GitHubToken, -GitLabToken).

.PARAMETER GitTokenPlaintext
Optional plaintext Personal Access Token convenience parameter for GitHub, GitLab, or Hamgit
(aliases: -Token, -GHToken, -GLToken, -GitHubTokenPlaintext, -GitLabTokenPlaintext).
For safer usage, prefer -GitToken, provider environment variables (GITHUB_TOKEN, GH_TOKEN, GITLAB_TOKEN, GL_TOKEN, HAMGIT_TOKEN), or gh/glab CLI.

.PARAMETER KeepRepoRootFolder
Preserves the auto-generated top-level wrapper folder in remote GitHub/GitLab/Hamgit zipballs instead of stripping it by default.

.PARAMETER IncludeGit
Includes files inside .git/ directories (excluded/pruned by default).

.PARAMETER ExcludeSensitive
Authoritatively excludes common credential files (.env*, *.pem, *.key, id_rsa*, *.pfx, *.kdbx, etc.).

.PARAMETER ExcludePattern
One or more wildcard patterns to exclude. Accepts PowerShell string arrays or a quoted comma-separated string from CMD (e.g., "*.min.js,dist/*").

.PARAMETER IgnoreFiles
One or more ordered custom ignore file paths (.gitignore syntax), evaluated left-to-right with last-match-wins precedence.
Pass '.' to load '.archivelensignore' from the current working directory. Accepts PowerShell string arrays or a quoted comma-separated string from CMD (e.g., "base.ignore,.,override.ignore").

.PARAMETER UseGitIgnore
Opt-in switch to also honor .gitignore files inside the archive, folder, or repository (.archivelensignore rules take priority).

.PARAMETER NoRootIgnore
Disables automatic discovery of the source-root .archivelensignore file only (does not disable -UseGitIgnore or explicit -IgnoreFiles).

.PARAMETER CaseSensitiveIgnore
Enables case-sensitive matching for ignore rules (case-insensitive by default on Windows).

.PARAMETER MaxFileSizeMB
Maximum size in megabytes for an individual file to be decoded as text (1-500; default: 10).

.PARAMETER MaxTotalSizeMB
Maximum cumulative download/uncompressed/directory size in megabytes allowed (1-10000; default: 250).

.PARAMETER MaxEntryCount
Maximum number of entries allowed before aborting extraction or directory scan (1-500000; default: 10000).

.PARAMETER FallbackEncodingCodePage
Fallback Windows code page when strict UTF-8 fails (default: 1252; 0 disables fallback).

.PARAMETER NoInteractive
Disables interactive Read-Host prompts (missing paths, encrypted archive passwords, and remote Git PAT fallback).

.PARAMETER ListOnly
Dry-run inventory without embedding file contents.

.PARAMETER DeepScan
Modifies -ListOnly to perform precise byte-level classification and decoded token estimation.

.PARAMETER SaveReport
When used with -ListOnly, writes the inventory report to -OutputPath.

.PARAMETER EstimateTokens
Adds approximate per-file, content, and full-report LLM token estimates.

.PARAMETER TokenizerModel
Calibration profile for -EstimateTokens: heuristic (default), cl100k_base, o200k_base, or claude.

.PARAMETER Force
Overwrites -OutputPath if the destination file already exists.

.PARAMETER Help
Displays command-line usage instructions and exits with code 0. Also triggered by /?, -h, or --help.

.PARAMETER Version
Displays the ArchiveLens version and exits with code 0. Also triggered by --version.

.EXAMPLE
ArchiveToText "C:\Projects\MyRepo" -UseGitIgnore -EstimateTokens

.EXAMPLE
ArchiveToText "https://github.com/owner/repo/tree/main" -IgnoreFiles "base.ignore,." -EstimateTokens

.EXAMPLE
ArchiveToText "https://hamgit.ir/group/project/-/tree/main" -Token "glpat-..." -AsJson -Stdout

.EXAMPLE
ArchiveToText "C:\Projects\Secret.7z" -Pass "MyPassword" -Force
#>
[System.Diagnostics.CodeAnalysis.SuppressMessageAttribute(
    'PSAvoidUsingPlainTextForPassword',
    '',
    Justification = 'Intentional opt-in headless CLI/CMD convenience parameters (-PasswordPlaintext, -GitTokenPlaintext) forwarded to Convert-ArchiveToText; immediately converted to SecureString internally while SecureString parameters, environment variables, and gh/glab CLI remain preferred.'
)]
[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [Parameter(Position = 0)]
    [Alias('Path')]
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
    [Alias('GitHubToken', 'GitLabToken')]
    [System.Security.SecureString]$GitToken,

    [Parameter()]
    [Alias('Token', 'GHToken', 'GLToken', 'GitHubTokenPlaintext', 'GitLabTokenPlaintext')]
    [string]$GitTokenPlaintext,

    [Parameter()]
    [switch]$KeepRepoRootFolder,

    [Parameter()]
    [switch]$IncludeGit,

    [Parameter()]
    [switch]$ExcludeSensitive,

    [Parameter()]
    [string[]]$ExcludePattern = @(),

    [Parameter()]
    [string[]]$IgnoreFiles = @(),

    [Parameter()]
    [switch]$UseGitIgnore,

    [Parameter()]
    [switch]$NoRootIgnore,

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
    # 1. Fast-path CLI help (/?, -h, --help, -Help) and version (--version, -Version)
    $trimmedFirstArg = if ($PSBoundParameters.ContainsKey('ArchivePath') -and $null -ne $ArchivePath) { $ArchivePath.Trim() } else { '' }
    $isVersionRequest = $Version.IsPresent -or (
        $trimmedFirstArg -ceq '--version' -and -not (Test-Path -LiteralPath $trimmedFirstArg)
    )
    $isHelpRequest = $Help.IsPresent -or (
        $trimmedFirstArg -eq '/?'
    ) -or (
        $trimmedFirstArg -in @('--help', '-h') -and -not (Test-Path -LiteralPath $trimmedFirstArg)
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
ArchiveLens v$cliVersion — Safe Archive, Folder & Git Repo Inspector for LLMs & CI/CD

USAGE:
  ArchiveToText <ArchivePath | FolderPath | GitUrl> [OutputPath] [Options]
  ArchiveToText /? | -h | --help | -Help
  ArchiveToText --version | -Version

REMOTE GIT REPOSITORY OPTIONS (GitHub, GitLab, Hamgit):
  <GitHubUrl>                 https://github.com/owner/repo[.git] | .../tree/<ref> | github.com/owner/repo
  <GitLabUrl>                 https://gitlab.com/group/[sub/]project | .../-/tree/<ref> | gitlab.com/group/project
  <HamgitUrl>                 https://hamgit.ir/group/[sub/]project | .../-/tree/<ref> | hamgit.ir/group/project
  -GitToken <SecureString>    SecureString PAT for GitHub/GitLab/Hamgit (aliases: -GitHubToken, -GitLabToken)
  -GitTokenPlaintext <String> Plaintext PAT for headless scripts/CMD (aliases: -Token, -GHToken, -GLToken)
  Environment Variables       GITHUB_TOKEN / GH_TOKEN (GitHub); GITLAB_TOKEN / GL_TOKEN (GitLab);
                              HAMGIT_TOKEN / GITLAB_TOKEN / GL_TOKEN (Hamgit)
  CLI Auto-Discovery          gh auth token (GitHub) | glab config get token --host <host> (GitLab/Hamgit)
  -KeepRepoRootFolder         Preserve remote zipball top-level wrapper folder

OUTPUT & FORMAT OPTIONS:
  -AsJson                     Emit RFC 8259 UTF-8 JSON (defaults output to .json)
  -Stdout                     Stream report directly to stdout (no file written)
  -ListOnly                   Dry-run inventory without embedding file contents
  -DeepScan                   Perform byte-level checks and content token estimates with -ListOnly
  -SaveReport                 Save -ListOnly inventory report to -OutputPath
  -Force                      Overwrite existing output file

ENCRYPTION & PASSWORD OPTIONS:
  -Password <SecureString>    SecureString password (PowerShell; highest precedence)
  -PasswordPlaintext <String> Plaintext password for headless scripts/CMD (alias: -Pass)
  ARCHIVELENS_PASSWORD        Environment variable fallback (safer for CI/CMD)
                              Precedence: -Password -> -PasswordPlaintext -> ARCHIVELENS_PASSWORD
                              -> interactive prompt (up to 3 attempts unless -NoInteractive)

FILTERING & IGNORE OPTIONS:
  -IncludeGit                 Include files inside .git/ directories (excluded/pruned by default)
  -ExcludeSensitive           Authoritatively exclude secrets (.env*, *.pem, *.key, id_rsa*, etc.)
  -ExcludePattern <Patterns>  Wildcard exclusions; in CMD pass a quoted comma-separated list
                              (e.g., -ExcludePattern "*.min.js,dist/*")
  -IgnoreFiles <Paths>        One or more ordered .gitignore-syntax ignore files (last-match-wins);
                              pass '.' for current directory '.archivelensignore'; in CMD pass a
                              quoted comma-separated list (e.g., -IgnoreFiles "base.ignore,.,extra.ignore")
  -UseGitIgnore               Also honor .gitignore files inside the source (.archivelensignore wins)
  -NoRootIgnore               Disable auto-discovery of source-root .archivelensignore only
  -CaseSensitiveIgnore        Enable case-sensitive ignore matching (case-insensitive by default)

TOKEN ESTIMATION & LIMITS:
  -EstimateTokens             Add approximate per-file, content, and report LLM token counts
  -TokenizerModel <Profile>   heuristic (default) | cl100k_base | o200k_base | claude
  -SevenZipPath <Path>        Explicit path to 7z.exe for non-ZIP and encrypted ZIP formats
  -MaxFileSizeMB <1-500>      Max per-file text size in MB (default: 10)
  -MaxTotalSizeMB <1-10000>   Max cumulative download/uncompressed/folder size in MB (default: 250)
  -MaxEntryCount <1-500000>   Max entries allowed (default: 10000)
  -FallbackEncodingCodePage   Fallback Windows code page (default: 1252; 0 disables)
  -NoInteractive              Disable interactive Read-Host prompts (paths, passwords, tokens)

EXIT CODES:
  0  Success
  1  Fatal error (missing path, auth/HTTP error, wrong password, invalid args, safety limit, or I/O error)
  2  Partial success (report generated, but one or more files failed decoding)

EXAMPLES:
  ArchiveToText "C:\Projects\MyRepo" -UseGitIgnore -EstimateTokens
  ArchiveToText "C:\Projects\MyRepo.zip"
  ArchiveToText "https://github.com/owner/repo" -UseGitIgnore -EstimateTokens
  ArchiveToText "https://gitlab.com/group/sub/project/-/tree/main" -AsJson -Stdout
  ArchiveToText "hamgit.ir/team/service" -Token "glpat-..." -EstimateTokens
  ArchiveToText "C:\Projects\MyRepo.zip" -ExcludePattern "*.min.js,dist/*" -Force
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
    if ($PSBoundParameters.ContainsKey('GitToken'))
    {
        $invokeParams['GitToken'] = $GitToken
    }
    if ($PSBoundParameters.ContainsKey('GitTokenPlaintext'))
    {
        $invokeParams['GitTokenPlaintext'] = $GitTokenPlaintext
    }
    if ($KeepRepoRootFolder.IsPresent)
    {
        $invokeParams['KeepRepoRootFolder'] = $true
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
    if ($PSBoundParameters.ContainsKey('IgnoreFiles'))
    {
        # Expand comma-separated paths matching -ExcludePattern CMD convention while preserving literal existing files containing commas
        $expandedIgnoreFiles = [System.Collections.Generic.List[string]]::new()
        foreach ($rawIgnore in $IgnoreFiles)
        {
            if ([string]::IsNullOrWhiteSpace($rawIgnore))
            {
                $expandedIgnoreFiles.Add('')
                continue
            }

            $trimmedRaw = $rawIgnore.Trim().Trim('"').Trim("'")
            if ($trimmedRaw.Contains(',') -and (Test-Path -LiteralPath $trimmedRaw -PathType Leaf))
            {
                $expandedIgnoreFiles.Add($trimmedRaw)
                continue
            }

            foreach ($part in ($rawIgnore -split ','))
            {
                $trimmedPart = $part.Trim()
                $expandedIgnoreFiles.Add($trimmedPart)
            }
        }
        $invokeParams['IgnoreFiles'] = $expandedIgnoreFiles.ToArray()
    }
    if ($UseGitIgnore.IsPresent)
    {
        $invokeParams['UseGitIgnore'] = $true
    }
    if ($NoRootIgnore.IsPresent)
    {
        $invokeParams['NoRootIgnore'] = $true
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
        if (-not [string]::IsNullOrWhiteSpace($summary.SourceRepository))
        {
            $providerTag = if (-not [string]::IsNullOrWhiteSpace($summary.SourceProvider)) { " [$($summary.SourceProvider)]" } else { '' }
            $repoDisplay = if (-not [string]::IsNullOrWhiteSpace($summary.SourceRef))
            {
                "{0}{1} (ref: {2})" -f $summary.SourceRepository, $providerTag, $summary.SourceRef
            }
            else
            {
                "{0}{1}" -f $summary.SourceRepository, $providerTag
            }
            Write-Host ("Source Repo   : {0}" -f $repoDisplay)
        }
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