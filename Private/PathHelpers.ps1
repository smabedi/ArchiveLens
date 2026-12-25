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