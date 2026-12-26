function ConvertTo-ArchiveLensCleanVersion
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$InputVersion,

        [Parameter()]
        [string]$ParameterName = 'Version'
    )

    if ([string]::IsNullOrWhiteSpace($InputVersion))
    {
        throw [System.ArgumentException]::new("The version value supplied to -$ParameterName cannot be empty or whitespace.")
    }

    $sanitized = $InputVersion.Trim().Trim('"').Trim("'")
    $sanitized = $sanitized -replace '^[vV]+', ''

    [version]$parsedVersion = $null
    if (-not [version]::TryParse($sanitized, [ref]$parsedVersion))
    {
        throw [System.ArgumentException]::new(
                "Invalid semantic version '$InputVersion' supplied to -$ParameterName. Expected format like '0.3.0' or 'v0.3.0'."
        )
    }

    return $parsedVersion
}

function Get-ArchiveLensNormalizedPathEntry
{
    param([string]$Entry)
    if ([string]::IsNullOrWhiteSpace($Entry))
    {
        return ''
    }
    return $Entry.Trim().Trim('"').TrimEnd('\', '/')
}

function Get-ArchiveLensInstalledVersionDirectories
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ModuleRootPath
    )

    if (-not (Test-Path -LiteralPath $ModuleRootPath -PathType Container))
    {
        return @()
    }

    $results = [System.Collections.Generic.List[PSCustomObject]]::new()
    $subDirs = @(Get-ChildItem -LiteralPath $ModuleRootPath -Directory -Force -ErrorAction SilentlyContinue)

    foreach ($dir in $subDirs)
    {
        $cleanName = $dir.Name -replace '^[vV]+', ''
        [version]$ver = $null
        if ([version]::TryParse($cleanName, [ref]$ver))
        {
            $results.Add([PSCustomObject]@{
                FolderName = $dir.Name
                FullPath   = $dir.FullName
                Version    = $ver
            })
        }
    }

    return @($results | Sort-Object -Property Version)
}

function Remove-ArchiveLensLegacyRootFiles
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ModuleRootPath,

        [Parameter(Mandatory = $true)]
        [string[]]$FileNames
    )

    if (-not (Test-Path -LiteralPath $ModuleRootPath -PathType Container))
    {
        return
    }

    foreach ($fName in $FileNames)
    {
        $legacyFile = Join-Path -Path $ModuleRootPath -ChildPath $fName
        if (Test-Path -LiteralPath $legacyFile -PathType Leaf)
        {
            if ($PSCmdlet.ShouldProcess($legacyFile, 'Remove legacy flat module file'))
            {
                Remove-Item -LiteralPath $legacyFile -Force
            }
        }
    }
}

function Invoke-ArchiveLensVersionPruning
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string[]]$TargetModuleRoots,

        [Parameter(Mandatory = $true)]
        [scriptblock]$ShouldRemovePredicate,

        [Parameter(Mandatory = $true)]
        [string]$ReasonDescription
    )

    $removedCount = 0

    foreach ($modRoot in $TargetModuleRoots)
    {
        if (-not (Test-Path -LiteralPath $modRoot -PathType Container))
        {
            continue
        }

        $installedVerDirs = @(Get-ArchiveLensInstalledVersionDirectories -ModuleRootPath $modRoot)
        foreach ($item in $installedVerDirs)
        {
            [version]$installedVer = $item.Version
            $shouldDelete = & $ShouldRemovePredicate $installedVer

            if ($shouldDelete)
            {
                if ($PSCmdlet.ShouldProcess($item.FullPath, "Remove version $($item.FolderName) ($ReasonDescription)"))
                {
                    Remove-Item -LiteralPath $item.FullPath -Recurse -Force
                    Write-Host "Removed version $($item.FolderName): $($item.FullPath)" -ForegroundColor Green
                    $removedCount++
                }
            }
        }

        if (Test-Path -LiteralPath $modRoot -PathType Container)
        {
            $remainingItems = @(Get-ChildItem -LiteralPath $modRoot -Force -ErrorAction SilentlyContinue)
            if ($remainingItems.Count -eq 0)
            {
                if ($PSCmdlet.ShouldProcess($modRoot, 'Remove empty module root directory'))
                {
                    Remove-Item -LiteralPath $modRoot -Force -ErrorAction SilentlyContinue
                }
            }
        }
    }

    return $removedCount
}

function Remove-ArchiveLensSharedCliAndPath
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$CliRootDirectory,

        [Parameter(Mandatory = $true)]
        [string]$CliBinDirectory,

        [Parameter()]
        [switch]$SkipEnv
    )

    if (Test-Path -LiteralPath $CliRootDirectory -PathType Container)
    {
        if ($PSCmdlet.ShouldProcess($CliRootDirectory, 'Remove CLI launcher directory'))
        {
            Remove-Item -LiteralPath $CliRootDirectory -Recurse -Force
            Write-Host "Removed CLI directory: $CliRootDirectory" -ForegroundColor Green
        }
    }

    if (-not $SkipEnv)
    {
        $currentUserPath = [Environment]::GetEnvironmentVariable('Path', 'User')
        if (-not [string]::IsNullOrWhiteSpace($currentUserPath))
        {
            $normTarget = Get-ArchiveLensNormalizedPathEntry -Entry $CliBinDirectory
            $entries = @(
            $currentUserPath -split ';' | Where-Object {
                -not [string]::IsNullOrWhiteSpace($_) -and
                        -not [string]::Equals((Get-ArchiveLensNormalizedPathEntry -Entry $_), $normTarget, [System.StringComparison]::OrdinalIgnoreCase)
            }
            )
            $newPath = $entries -join ';'
            if ($newPath -ne $currentUserPath)
            {
                if ($PSCmdlet.ShouldProcess('HKCU\Environment\Path', "Remove '$CliBinDirectory' from User PATH"))
                {
                    [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
                    Write-Host "Removed '$CliBinDirectory' from User PATH." -ForegroundColor Green
                }
            }

            if (-not [string]::IsNullOrWhiteSpace($env:PATH))
            {
                $sessionEntries = @(
                    $env:PATH -split ';' | Where-Object {
                        -not [string]::IsNullOrWhiteSpace($_) -and
                        -not [string]::Equals((Get-ArchiveLensNormalizedPathEntry -Entry $_), $normTarget, [System.StringComparison]::OrdinalIgnoreCase)
                    }
                )
                $env:PATH = $sessionEntries -join ';'
            }
        }
    }
}

function Copy-ArchiveLensPackageToDirectory
{
    <#
    .SYNOPSIS
    Copies ArchiveLens root files and optional modular subdirectories (Public, Private) from SourceDirectory to DestinationDirectory,
    clearing any prior destination contents first to avoid stale files across flat/modular transitions.
    #>
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [string]$SourceDirectory,

        [Parameter(Mandatory = $true)]
        [string]$DestinationDirectory,

        [Parameter(Mandatory = $true)]
        [string[]]$FileNames,

        [Parameter()]
        [string[]]$DirectoryNames = @(),

        [Parameter(Mandatory = $true)]
        [string]$ActionLabel
    )

    if ($PSCmdlet.ShouldProcess($DestinationDirectory, $ActionLabel))
    {
        if (Test-Path -LiteralPath $DestinationDirectory -PathType Container)
        {
            $existingItems = @(Get-ChildItem -LiteralPath $DestinationDirectory -Force -ErrorAction SilentlyContinue)
            foreach ($item in $existingItems)
            {
                Remove-Item -LiteralPath $item.FullName -Recurse -Force -ErrorAction Stop
            }
        }
        else
        {
            [void][System.IO.Directory]::CreateDirectory($DestinationDirectory)
        }

        foreach ($file in $FileNames)
        {
            $src = Join-Path -Path $SourceDirectory -ChildPath $file
            $dst = Join-Path -Path $DestinationDirectory -ChildPath $file
            if (Test-Path -LiteralPath $src -PathType Leaf)
            {
                Copy-Item -LiteralPath $src -Destination $dst -Force
            }
        }

        foreach ($dirName in $DirectoryNames)
        {
            $srcDir = Join-Path -Path $SourceDirectory -ChildPath $dirName
            if (Test-Path -LiteralPath $srcDir -PathType Container)
            {
                $dstDir = Join-Path -Path $DestinationDirectory -ChildPath $dirName
                Copy-Item -LiteralPath $srcDir -Destination $dstDir -Recurse -Force
            }
        }
    }
}

function Sync-ArchiveLensCliWithHighestRemainingVersion
{
    [CmdletBinding(SupportsShouldProcess = $true)]
    param(
        [Parameter(Mandatory = $true)]
        [PSCustomObject]$HighestVersionDirectory,

        [Parameter(Mandatory = $true)]
        [string]$CliBinDirectory,

        [Parameter(Mandatory = $true)]
        [string[]]$FileNames,

        [Parameter()]
        [string[]]$DirectoryNames = @()
    )

    if (-not (Test-Path -LiteralPath $CliBinDirectory -PathType Container))
    {
        return
    }

    $cliManifest = Join-Path -Path $CliBinDirectory -ChildPath 'ArchiveLens.psd1'
    $needsSync = $true

    if (Test-Path -LiteralPath $cliManifest -PathType Leaf)
    {
        try
        {
            $cliData = Import-PowerShellDataFile -Path $cliManifest -ErrorAction Stop
            [version]$cliVer = ConvertTo-ArchiveLensCleanVersion -InputVersion ([string]$cliData['ModuleVersion'])
            if ($cliVer -eq $HighestVersionDirectory.Version)
            {
                $layoutMatches = $true
                foreach ($dirName in $DirectoryNames)
                {
                    $srcHasDir = Test-Path -LiteralPath (Join-Path -Path $HighestVersionDirectory.FullPath -ChildPath $dirName) -PathType Container
                    $cliHasDir = Test-Path -LiteralPath (Join-Path -Path $CliBinDirectory -ChildPath $dirName) -PathType Container
                    if ($srcHasDir -ne $cliHasDir)
                    {
                        $layoutMatches = $false
                        break
                    }
                }
                if ($layoutMatches)
                {
                    $needsSync = $false
                }
            }
        }
        catch
        {
            $needsSync = $true
        }
    }

    if ($needsSync)
    {
        $actionLabel = "Synchronize CLI launcher to highest remaining version ($($HighestVersionDirectory.FolderName))"
        if ($PSCmdlet.ShouldProcess($CliBinDirectory, $actionLabel))
        {
            Copy-ArchiveLensPackageToDirectory `
                -SourceDirectory $HighestVersionDirectory.FullPath `
                -DestinationDirectory $CliBinDirectory `
                -FileNames $FileNames `
                -DirectoryNames $DirectoryNames `
                -ActionLabel $actionLabel `
                -Confirm:$false `
                -WhatIf:$false
            Write-Host "Synchronized CLI launcher to highest remaining version ($($HighestVersionDirectory.FolderName))." -ForegroundColor Cyan
        }
    }
}