<#
.SYNOPSIS
Command-line script wrapper for ArchiveLens (Convert-ArchiveToText).
Used by the CMD launcher (ArchiveToText.cmd) and direct script execution.
#>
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
    [switch]$IncludeGit,

    [Parameter()]
    [switch]$ExcludeSensitive,

    [Parameter()]
    [string[]]$ExcludePattern = @(),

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
    [switch]$Force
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

    $invokeParams = @{ }
    if (-not $isStdoutMode)
    {
        $invokeParams['PassThru'] = $true
    }

    if ( $PSBoundParameters.ContainsKey('MaxFileSizeMB'))
    {
        $invokeParams['MaxFileSizeMB'] = $MaxFileSizeMB
    }
    if ( $PSBoundParameters.ContainsKey('MaxTotalSizeMB'))
    {
        $invokeParams['MaxTotalSizeMB'] = $MaxTotalSizeMB
    }
    if ( $PSBoundParameters.ContainsKey('MaxEntryCount'))
    {
        $invokeParams['MaxEntryCount'] = $MaxEntryCount
    }
    if ( $PSBoundParameters.ContainsKey('FallbackEncodingCodePage'))
    {
        $invokeParams['FallbackEncodingCodePage'] = $FallbackEncodingCodePage
    }

    if ( $PSBoundParameters.ContainsKey('ArchivePath'))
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
    if ( $PSBoundParameters.ContainsKey('SevenZipPath'))
    {
        $invokeParams['SevenZipPath'] = $SevenZipPath
    }
    if ( $PSBoundParameters.ContainsKey('ExcludePattern'))
    {
        $invokeParams['ExcludePattern'] = $ExcludePattern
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
    if ( $PSBoundParameters.ContainsKey('TokenizerModel'))
    {
        $invokeParams['TokenizerModel'] = $TokenizerModel
    }
    if ( $PSBoundParameters.ContainsKey('Verbose'))
    {
        $invokeParams['Verbose'] = $PSBoundParameters['Verbose']
    }
    if ( $PSBoundParameters.ContainsKey('WhatIf'))
    {
        $invokeParams['WhatIf'] = $PSBoundParameters['WhatIf']
    }
    if ( $PSBoundParameters.ContainsKey('Confirm'))
    {
        $invokeParams['Confirm'] = $PSBoundParameters['Confirm']
    }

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
        $exitCode = if ($null -ne $global:LASTEXITCODE)
        {
            [int]$global:LASTEXITCODE
        }
        else
        {
            0
        }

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

    $summary = Convert-ArchiveToText @invokeParams

    if ($null -ne $summary)
    {
        $outputDisplay = if ( [string]::IsNullOrWhiteSpace($summary.OutputPath))
        {
            '(Console Only - Not Saved)'
        }
        else
        {
            $summary.OutputPath
        }
        Write-Host ("ArchiveLens v{0}: {1}" -f $summary.Version, $summary.Status)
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
    [Console]::Error.WriteLine("ArchiveLens Fatal Error: $( $_.Exception.Message )")
    exit 1
}