function Uninstall-ArchiveLens
{
    <#
    .SYNOPSIS
    Uninstalls ArchiveLens (all versions or targeted semantic versions) directly from PowerShell without needing the original release installer.

    .DESCRIPTION
    Removes installed ArchiveLens module version folders from the current user's PowerShell 7 and Windows PowerShell 5.1
    module directories. When all versions are removed (either via default full uninstall or when targeted version pruning
    leaves zero versions remaining on disk), automatically removes the shared CMD CLI launcher (%LOCALAPPDATA%\Programs\ArchiveLens)
    and cleans up the current user's PATH environment variable.

    .PARAMETER TargetVersion
    Deletes only the exact specified version folder (e.g., "0.2.0" or "v0.2.0").

    .PARAMETER RemoveOlderThan
    Evaluates all existing version folders and deletes those strictly older than the specified version.

    .PARAMETER RemoveOlderThanOrEqualTo
    Evaluates all existing version folders and deletes those older than or equal to the specified version.

    .PARAMETER InstallRoot
    Custom installation root for the CMD launcher. Defaults to $env:LOCALAPPDATA\Programs\ArchiveLens.

    .PARAMETER ModuleRoots
    Optional override for the PowerShell module root directories. Defaults to the current user's PowerShell 7 and Windows PowerShell 5.1 module directories.

    .PARAMETER SkipEnvironmentPath
    Skips reading or modifying the persistent HKCU User PATH environment variable (useful for isolated automated testing).

    .PARAMETER KeepLoadedSession
    Prevents automatically unloading ArchiveLens from the current PowerShell session when no installed versions remain.

    .EXAMPLE
    Uninstall-ArchiveLens

    Removes all installed versions of ArchiveLens, deletes the CLI launcher, and removes the User PATH entry.

    .EXAMPLE
    Uninstall-ArchiveLens -TargetVersion v0.1.0

    Removes only version 0.1.0. If no other versions remain, also cleans up the CLI launcher and User PATH.

    .EXAMPLE
    Uninstall-ArchiveLens -RemoveOlderThan 0.3.0

    Removes all installed versions strictly older than 0.3.0.

    .EXAMPLE
    Uninstall-ArchiveLens -RemoveOlderThanOrEqualTo v0.2.0

    Removes all installed versions older than or equal to 0.2.0.
    #>
    [CmdletBinding(SupportsShouldProcess = $true, ConfirmImpact = 'Medium')]
    param(
        [Parameter()]
        [string]$TargetVersion,

        [Parameter()]
        [string]$RemoveOlderThan,

        [Parameter()]
        [string]$RemoveOlderThanOrEqualTo,

        [Parameter()]
        [string]$InstallRoot = (Join-Path -Path $env:LOCALAPPDATA -ChildPath 'Programs\ArchiveLens'),

        [Parameter()]
        [string[]]$ModuleRoots,

        [Parameter()]
        [switch]$SkipEnvironmentPath,

        [Parameter()]
        [switch]$KeepLoadedSession
    )

    $filterCount = 0
    if ( $PSBoundParameters.ContainsKey('TargetVersion'))
    {
        $filterCount++
    }
    if ( $PSBoundParameters.ContainsKey('RemoveOlderThan'))
    {
        $filterCount++
    }
    if ( $PSBoundParameters.ContainsKey('RemoveOlderThanOrEqualTo'))
    {
        $filterCount++
    }

    if ($filterCount -gt 1)
    {
        throw [System.ArgumentException]::new(
                "Specify only one version filter: -TargetVersion, -RemoveOlderThan, or -RemoveOlderThanOrEqualTo."
        )
    }

    $usingDefaultModuleRoots = $false
    if ($null -ne $ModuleRoots -and $ModuleRoots.Count -gt 0)
    {
        $targetRoots = @($ModuleRoots | Where-Object { -not [string]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
    }
    else
    {
        $usingDefaultModuleRoots = $true
        $documentsDir = [Environment]::GetFolderPath('MyDocuments')
        $targetRoots = @(
            (Join-Path -Path $documentsDir -ChildPath 'PowerShell\Modules\ArchiveLens'),
            (Join-Path -Path $documentsDir -ChildPath 'WindowsPowerShell\Modules\ArchiveLens')
        ) | Select-Object -Unique
    }

    $cliBinDir = Join-Path -Path $InstallRoot -ChildPath 'bin'

    # Default global uninstall (all versions)
    if ($filterCount -eq 0)
    {
        Write-Host "Uninstalling all versions of ArchiveLens..." -ForegroundColor Cyan

        foreach ($modRoot in $targetRoots)
        {
            if (Test-Path -LiteralPath $modRoot -PathType Container)
            {
                if ( $PSCmdlet.ShouldProcess($modRoot, 'Remove PowerShell module root directory (all versions)'))
                {
                    Remove-Item -LiteralPath $modRoot -Recurse -Force
                    Write-Host "Removed module directory: $modRoot" -ForegroundColor Green
                }
            }
        }

        Remove-ArchiveLensSharedCliAndPath -CliRootDirectory $InstallRoot -CliBinDirectory $cliBinDir -SkipEnv:$SkipEnvironmentPath
        Write-Host "ArchiveLens uninstallation complete." -ForegroundColor Green

        if ($usingDefaultModuleRoots -and -not $KeepLoadedSession -and -not $WhatIfPreference)
        {
            Remove-Module -Name 'ArchiveLens' -Force -ErrorAction SilentlyContinue
        }
        return
    }

    # Targeted version uninstallation (-TargetVersion, -RemoveOlderThan, -RemoveOlderThanOrEqualTo)
    [scriptblock]$predicate = $null
    $reasonText = ''

    if ( $PSBoundParameters.ContainsKey('TargetVersion'))
    {
        [version]$targetVer = ConvertTo-ArchiveLensCleanVersion -InputVersion $TargetVersion -ParameterName 'TargetVersion'
        $reasonText = "TargetVersion == $targetVer"
        $predicate = { param([version]$installedVer) $installedVer -eq $targetVer }.GetNewClosure()
        Write-Host "Uninstalling ArchiveLens version $targetVer..." -ForegroundColor Cyan
    }
    elseif ($PSBoundParameters.ContainsKey('RemoveOlderThan'))
    {
        [version]$targetVer = ConvertTo-ArchiveLensCleanVersion -InputVersion $RemoveOlderThan -ParameterName 'RemoveOlderThan'
        $reasonText = "Version < $targetVer"
        $predicate = { param([version]$installedVer) $installedVer -lt $targetVer }.GetNewClosure()
        Write-Host "Uninstalling ArchiveLens versions older than $targetVer..." -ForegroundColor Cyan
    }
    elseif ($PSBoundParameters.ContainsKey('RemoveOlderThanOrEqualTo'))
    {
        [version]$targetVer = ConvertTo-ArchiveLensCleanVersion -InputVersion $RemoveOlderThanOrEqualTo -ParameterName 'RemoveOlderThanOrEqualTo'
        $reasonText = "Version <= $targetVer"
        $predicate = { param([version]$installedVer) $installedVer -le $targetVer }.GetNewClosure()
        Write-Host "Uninstalling ArchiveLens versions older than or equal to $targetVer..." -ForegroundColor Cyan
    }

    foreach ($modRoot in $targetRoots)
    {
        Remove-ArchiveLensLegacyRootFiles -ModuleRootPath $modRoot -FileNames $script:ModulePackageFiles
    }

    $removedCount = Invoke-ArchiveLensVersionPruning `
        -TargetModuleRoots $targetRoots `
        -ShouldRemovePredicate $predicate `
        -ReasonDescription $reasonText

    if ($removedCount -eq 0)
    {
        Write-Host "No installed version folders matched filter ($reasonText)." -ForegroundColor Yellow
    }

    $allRemaining = [System.Collections.Generic.List[PSCustomObject]]::new()
    foreach ($modRoot in $targetRoots)
    {
        $verDirs = @(Get-ArchiveLensInstalledVersionDirectories -ModuleRootPath $modRoot)
        foreach ($vd in $verDirs)
        {
            $allRemaining.Add($vd)
        }
    }
    $remainingSorted = @($allRemaining | Sort-Object -Property Version -Descending)

    if ($remainingSorted.Count -eq 0)
    {
        Write-Host "No ArchiveLens versions remain on the system. Cleaning up shared CLI launcher and PATH..." -ForegroundColor Cyan
        Remove-ArchiveLensSharedCliAndPath -CliRootDirectory $InstallRoot -CliBinDirectory $cliBinDir -SkipEnv:$SkipEnvironmentPath

        if ($usingDefaultModuleRoots -and -not $KeepLoadedSession -and -not $WhatIfPreference)
        {
            Remove-Module -Name 'ArchiveLens' -Force -ErrorAction SilentlyContinue
        }
    }
    else
    {
        Sync-ArchiveLensCliWithHighestRemainingVersion `
            -HighestVersionDirectory $remainingSorted[0] `
            -CliBinDirectory $cliBinDir `
            -FileNames $script:ModulePackageFiles `
            -DirectoryNames $script:ModulePackageDirectories
    }

    Write-Host "ArchiveLens targeted uninstallation complete." -ForegroundColor Green
}