function Get-DirectoryEntriesSafely
{
    <#
    .SYNOPSIS
    Iteratively scans a local directory with strict entry count, cumulative byte size, reparse-point,
    .git pruning, and self-ingestion safeguards.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$RootDirectory,

        [Parameter(Mandatory = $true)]
        [int]$MaxEntryCount,

        [Parameter(Mandatory = $true)]
        [long]$MaxTotalBytes,

        [Parameter()]
        [bool]$IncludeGit = $false,

        [Parameter()]
        [AllowNull()]
        [AllowEmptyCollection()]
        [string[]]$ExcludeFullPaths = @()
    )

    $normalizedRoot = [System.IO.Path]::GetFullPath($RootDirectory).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar
    $rootDirInfo = [System.IO.DirectoryInfo]::new($RootDirectory)
    if (-not $rootDirInfo.Exists)
    {
        throw [System.IO.DirectoryNotFoundException]::new("Input directory not found at '$RootDirectory'.")
    }

    $excludedPathSet = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    if ($null -ne $ExcludeFullPaths)
    {
        foreach ($exPath in $ExcludeFullPaths)
        {
            if (-not [string]::IsNullOrWhiteSpace($exPath))
            {
                try
                {
                    [void]$excludedPathSet.Add([System.IO.Path]::GetFullPath($exPath))
                }
                catch
                {
                    # Ignore non-normalizable exclusion hint
                }
            }
        }
    }

    $discoveredEntries = [System.Collections.Generic.List[PSCustomObject]]::new()
    $dirStack = [System.Collections.Generic.Stack[System.IO.DirectoryInfo]]::new()
    $dirStack.Push($rootDirInfo)

    $entryCount = 0
    [long]$cumulativeBytes = 0L

    while ($dirStack.Count -gt 0)
    {
        $currentDir = $dirStack.Pop()
        $isRoot = [string]::Equals(
            ([System.IO.Path]::GetFullPath($currentDir.FullName).TrimEnd('\', '/') + [System.IO.Path]::DirectorySeparatorChar),
            $normalizedRoot,
            [System.StringComparison]::OrdinalIgnoreCase
        )

        # 1. Enumerate files in current directory
        $files = $null
        try
        {
            $files = @($currentDir.GetFiles())
        }
        catch [System.UnauthorizedAccessException]
        {
            if ($isRoot)
            {
                throw
            }
            Write-Warning "Skipping unreadable directory '$($currentDir.FullName)': $($_.Exception.Message)"
            continue
        }

        foreach ($file in $files)
        {
            $fullFile = [System.IO.Path]::GetFullPath($file.FullName)
            if ($excludedPathSet.Contains($fullFile))
            {
                continue
            }

            if (-not $fullFile.StartsWith($normalizedRoot, [System.StringComparison]::OrdinalIgnoreCase))
            {
                throw [System.Security.SecurityException]::new("Security violation: Directory file '$fullFile' resides outside scan root.")
            }

            $entryCount++
            if ($entryCount -gt $MaxEntryCount)
            {
                throw [System.InvalidOperationException]::new(
                    "Directory entry count exceeds the configured safety limit of $MaxEntryCount entries (-MaxEntryCount)."
                )
            }

            $relPath = $fullFile.Substring($normalizedRoot.Length).Replace('\', '/')

            if (($file.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
            {
                $discoveredEntries.Add([PSCustomObject]@{
                    RelativePath = $relPath
                    SizeBytes    = 0L
                    FileInfo     = $file
                    IsReparse    = $true
                })
                continue
            }

            $cumulativeBytes += $file.Length
            if ($cumulativeBytes -gt $MaxTotalBytes)
            {
                $limitMB = [Math]::Round($MaxTotalBytes / 1MB, 2)
                throw [System.InvalidOperationException]::new(
                    "Directory cumulative file size exceeds the configured safety limit of $limitMB MB (-MaxTotalSizeMB)."
                )
            }

            $discoveredEntries.Add([PSCustomObject]@{
                RelativePath = $relPath
                SizeBytes    = $file.Length
                FileInfo     = $file
                IsReparse    = $false
            })
        }

        # 2. Queue safe subdirectories (prune .git unless -IncludeGit; never traverse directory reparse points)
        $subDirs = $null
        try
        {
            $subDirs = @($currentDir.GetDirectories())
        }
        catch [System.UnauthorizedAccessException], [System.IO.PathTooLongException], [System.IO.DirectoryNotFoundException]
        {
            if ($isRoot)
            {
                throw
            }
            Write-Warning "Skipping unreadable subdirectory list under '$($currentDir.FullName)': $($_.Exception.Message)"
            continue
        }

        foreach ($subDir in $subDirs)
        {
            if (-not $IncludeGit -and [string]::Equals($subDir.Name, '.git', [System.StringComparison]::OrdinalIgnoreCase))
            {
                Write-Verbose "Pruned .git directory '$($subDir.FullName)' during local folder scan (pass -IncludeGit to include)."
                continue
            }

            if (($subDir.Attributes -band [System.IO.FileAttributes]::ReparsePoint) -ne 0)
            {
                $fullSubDir = [System.IO.Path]::GetFullPath($subDir.FullName)
                if ($fullSubDir.StartsWith($normalizedRoot, [System.StringComparison]::OrdinalIgnoreCase))
                {
                    $entryCount++
                    if ($entryCount -gt $MaxEntryCount)
                    {
                        throw [System.InvalidOperationException]::new(
                            "Directory entry count exceeds the configured safety limit of $MaxEntryCount entries (-MaxEntryCount)."
                        )
                    }

                    $relDir = $fullSubDir.Substring($normalizedRoot.Length).Replace('\', '/')
                    $discoveredEntries.Add([PSCustomObject]@{
                        RelativePath = $relDir
                        SizeBytes    = 0L
                        FileInfo     = $subDir
                        IsReparse    = $true
                    })
                }
                Write-Verbose "Skipped directory symbolic link / reparse point '$($subDir.FullName)' for safety."
                continue
            }

            $dirStack.Push($subDir)
        }
    }

    return $discoveredEntries
}