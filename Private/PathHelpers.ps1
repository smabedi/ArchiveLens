function Resolve-NormalizedFullPath
{
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Path,

        [Parameter()]
        [string]$BasePath = (Get-Location).ProviderPath
    )

    $trimmed = $Path.Trim().Trim('"')
    if ([string]::IsNullOrWhiteSpace($trimmed))
    {
        throw [System.ArgumentException]::new("Path cannot be empty or whitespace.")
    }

    if ([System.IO.Path]::IsPathRooted($trimmed))
    {
        return [System.IO.Path]::GetFullPath($trimmed)
    }
    else
    {
        $combined = [System.IO.Path]::Combine($BasePath, $trimmed)
        return [System.IO.Path]::GetFullPath($combined)
    }
}

function Get-ArchiveDefaultOutputPath
{
    <#
    .SYNOPSIS
    Computes the default report path for an archive, cleanly stripping compound .tar.* extensions.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath,

        [Parameter()]
        [string]$Extension = '.txt'
    )

    $normalizedExt = if ($Extension.StartsWith('.')) { $Extension } else { ".$Extension" }
    $dir = [System.IO.Path]::GetDirectoryName($ArchivePath)
    $fileName = [System.IO.Path]::GetFileName($ArchivePath)

    if ($fileName -match '(?i)^(.+)\.tar\.(gz|bz2|xz|zst)$')
    {
        $baseName = $Matches[1]
        if (-not [string]::IsNullOrWhiteSpace($baseName))
        {
            return [System.IO.Path]::Combine($dir, "$baseName$normalizedExt")
        }
    }

    return [System.IO.Path]::ChangeExtension($ArchivePath, $normalizedExt)
}

function Test-ChildPathSafe
{
    <#
    .SYNOPSIS
    Verifies that $CandidateRelativePath resolves strictly inside $RootDirectory (Zip-Slip prevention).
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDirectory,

        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$CandidateRelativePath
    )

    if ([string]::IsNullOrWhiteSpace($CandidateRelativePath))
    {
        return $false
    }

    # Strip harmless leading './' or '.\' segments sometimes present in TAR archives
    $cleanedRelative = $CandidateRelativePath
    while ($cleanedRelative.StartsWith('./') -or $cleanedRelative.StartsWith('.\'))
    {
        $cleanedRelative = $cleanedRelative.Substring(2)
    }

    if ([string]::IsNullOrWhiteSpace($cleanedRelative) -or $cleanedRelative -eq '.')
    {
        return $true
    }

    # Reject explicit drive letters or rooted paths inside archive entry names
    if ($cleanedRelative -match '^[a-zA-Z]:' -or $cleanedRelative.StartsWith('\') -or $cleanedRelative.StartsWith('/'))
    {
        return $false
    }

    # Reject explicit '..' path traversal segments before and after normalization
    $segments = $cleanedRelative -split '[\\/]'
    if ($segments -contains '..')
    {
        return $false
    }

    $normalizedRoot = [System.IO.Path]::GetFullPath($RootDirectory).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    $safeRelative = $cleanedRelative.Replace('/', [System.IO.Path]::DirectorySeparatorChar)

    try
    {
        $combinedFull = [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($normalizedRoot, $safeRelative))
    }
    catch
    {
        return $false
    }

    return $combinedFull.StartsWith($normalizedRoot, [System.StringComparison]::OrdinalIgnoreCase)
}

function ConvertTo-ArchiveRelativePath
{
    <#
    .SYNOPSIS
    Normalizes an archive entry path to forward slashes and strips harmless leading './' segments
    so fast -ListOnly and disk-extracted relative paths match identically.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyString()]
        [string]$RelativePath
    )

    if ([string]::IsNullOrEmpty($RelativePath))
    {
        return ''
    }

    $norm = $RelativePath.Replace('\', '/')
    while ($norm.StartsWith('./'))
    {
        $norm = $norm.Substring(2)
    }

    return $norm.TrimStart('/')
}

function Get-GitHubDefaultOutputPath
{
    <#
    .SYNOPSIS
    Computes the default report path for a GitHub repository URL inside the current working directory
    as <owner>-<repo>.<ext>.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$Owner,

        [Parameter(Mandatory = $true)]
        [string]$Repo,

        [Parameter()]
        [string]$Extension = '.txt',

        [Parameter()]
        [string]$BaseDirectory = (Get-Location).ProviderPath
    )

    $normalizedExt = if ($Extension.StartsWith('.')) { $Extension } else { ".$Extension" }
    $fileName = "$Owner-$Repo$normalizedExt"
    return [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($BaseDirectory, $fileName))
}

function Get-RemoteRepoDefaultOutputPath
{
    <#
    .SYNOPSIS
    Computes the default report path for a GitHub, GitLab, or Hamgit repository URL inside the current working directory
    as <DefaultFileStem>.<ext>.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$DefaultFileStem,

        [Parameter()]
        [string]$Extension = '.txt',

        [Parameter()]
        [string]$BaseDirectory = (Get-Location).ProviderPath
    )

    $normalizedExt = if ($Extension.StartsWith('.')) { $Extension } else { ".$Extension" }
    $fileName = "$DefaultFileStem$normalizedExt"
    return [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($BaseDirectory, $fileName))
}

function Get-DirectoryDefaultOutputPath
{
    <#
    .SYNOPSIS
    Computes the default report path for a local directory as a sibling <FolderName>.<ext> file,
    falling back to <BaseDirectory>\Drive_<Letter>.<ext> when scanning a drive root.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$DirectoryPath,

        [Parameter()]
        [string]$Extension = '.txt',

        [Parameter()]
        [string]$BaseDirectory = (Get-Location).ProviderPath
    )

    $normalizedExt = if ($Extension.StartsWith('.')) { $Extension } else { ".$Extension" }
    $fullDir = [System.IO.Path]::GetFullPath($DirectoryPath).TrimEnd('\', '/')
    $parentDir = [System.IO.Path]::GetDirectoryName($fullDir)
    $folderName = [System.IO.Path]::GetFileName($fullDir)

    if ([string]::IsNullOrWhiteSpace($parentDir) -or [string]::IsNullOrWhiteSpace($folderName))
    {
        $drivePart = ($fullDir -replace '[^A-Za-z0-9_-]', '')
        $fallbackStem = if (-not [string]::IsNullOrWhiteSpace($drivePart)) { "Drive_$drivePart" } else { 'DirectoryReport' }
        return [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($BaseDirectory, "$fallbackStem$normalizedExt"))
    }

    return [System.IO.Path]::GetFullPath([System.IO.Path]::Combine($parentDir, "$folderName$normalizedExt"))
}

function Remove-ArchiveSingleRootPrefix
{
    <#
    .SYNOPSIS
    Strips a single common top-level wrapper folder (such as GitHub's owner-repo-<commit>/) from discovered
    entry RelativePaths and any preloaded fast -ListOnly ignore entries so paths and root ignore rules
    evaluate cleanly from repository root.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [object[]]$DiscoveredEntries,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [object[]]$PreloadedArchiveIgnoreEntries = $null
    )

    if ($null -eq $DiscoveredEntries -or $DiscoveredEntries.Count -eq 0)
    {
        return $null
    }

    $relPaths = [System.Collections.Generic.List[string]]::new($DiscoveredEntries.Count)
    foreach ($entry in $DiscoveredEntries)
    {
        if ($null -ne $entry -and -not [string]::IsNullOrWhiteSpace($entry.RelativePath))
        {
            $relPaths.Add([string]$entry.RelativePath)
        }
    }

    $singleRoot = Get-ArchiveSingleRootPrefix -RelativePaths $relPaths.ToArray()
    if ([string]::IsNullOrWhiteSpace($singleRoot))
    {
        return $null
    }

    $prefixWithSlash = "$singleRoot/"
    $prefixLen = $prefixWithSlash.Length

    foreach ($entry in $DiscoveredEntries)
    {
        if ($null -ne $entry -and -not [string]::IsNullOrEmpty($entry.RelativePath) -and
                $entry.RelativePath.StartsWith($prefixWithSlash, [System.StringComparison]::OrdinalIgnoreCase))
        {
            $entry.RelativePath = $entry.RelativePath.Substring($prefixLen)
        }
    }

    if ($null -ne $PreloadedArchiveIgnoreEntries)
    {
        foreach ($ignoreEntry in $PreloadedArchiveIgnoreEntries)
        {
            if ($null -eq $ignoreEntry)
            {
                continue
            }

            if (-not [string]::IsNullOrEmpty($ignoreEntry.RelativePath) -and
                    $ignoreEntry.RelativePath.StartsWith($prefixWithSlash, [System.StringComparison]::OrdinalIgnoreCase))
            {
                $ignoreEntry.RelativePath = $ignoreEntry.RelativePath.Substring($prefixLen)
            }

            if (-not [string]::IsNullOrEmpty($ignoreEntry.BaseDir))
            {
                if ([string]::Equals($ignoreEntry.BaseDir, $singleRoot, [System.StringComparison]::OrdinalIgnoreCase))
                {
                    $ignoreEntry.BaseDir = ''
                }
                elseif ($ignoreEntry.BaseDir.StartsWith($prefixWithSlash, [System.StringComparison]::OrdinalIgnoreCase))
                {
                    $ignoreEntry.BaseDir = $ignoreEntry.BaseDir.Substring($prefixLen)
                }
            }
        }
    }

    return $singleRoot
}