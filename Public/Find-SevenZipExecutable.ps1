function Find-SevenZipExecutable
{
    <#
    .SYNOPSIS
    Locates a usable 7-Zip executable (7z.exe) on the system.
    #>
    [CmdletBinding()]
    param(
        [Parameter()]
        [string]$ExplicitPath
    )

    if (-not [string]::IsNullOrWhiteSpace($ExplicitPath))
    {
        $resolved = Resolve-NormalizedFullPath -Path $ExplicitPath
        if (Test-Path -LiteralPath $resolved -PathType Leaf)
        {
            return $resolved
        }
        throw [System.IO.FileNotFoundException]::new(
                "The specified 7-Zip executable was not found at '$resolved'. Verify the -SevenZipPath parameter.",
                $resolved
        )
    }

    # 1. Check PATH
    foreach ($cmdName in @('7z.exe', '7z', '7za.exe', '7za'))
    {
        $cmd = Get-Command -Name $cmdName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($null -ne $cmd -and -not [string]::IsNullOrWhiteSpace($cmd.Source))
        {
            if (Test-Path -LiteralPath $cmd.Source -PathType Leaf)
            {
                return $cmd.Source
            }
        }
    }

    # 2. Check standard Windows installation directories
    $candidatePaths = [System.Collections.Generic.List[string]]::new()
    if ($env:ProgramFiles)
    {
        $candidatePaths.Add([System.IO.Path]::Combine($env:ProgramFiles, '7-Zip', '7z.exe'))
    }
    if (${env:ProgramFiles(x86)})
    {
        $candidatePaths.Add([System.IO.Path]::Combine(${env:ProgramFiles(x86)}, '7-Zip', '7z.exe'))
    }
    if ($env:LOCALAPPDATA)
    {
        $candidatePaths.Add([System.IO.Path]::Combine($env:LOCALAPPDATA, 'Programs', '7-Zip', '7z.exe'))
    }

    # 3. Check Windows Registry if running on Windows
    foreach ($regPath in @('HKLM:\SOFTWARE\7-Zip', 'HKCU:\SOFTWARE\7-Zip', 'HKLM:\SOFTWARE\WOW6432Node\7-Zip'))
    {
        if (Test-Path -LiteralPath $regPath)
        {
            try
            {
                $props = Get-ItemProperty -LiteralPath $regPath -ErrorAction Stop
                foreach ($propName in @('Path64', 'Path'))
                {
                    if ($props.PSObject.Properties[$propName] -and -not [string]::IsNullOrWhiteSpace($props.$propName))
                    {
                        $candidatePaths.Add([System.IO.Path]::Combine($props.$propName, '7z.exe'))
                    }
                }
            }
            catch
            {
                # Ignore registry read errors
            }
        }
    }

    foreach ($candidate in $candidatePaths)
    {
        if (Test-Path -LiteralPath $candidate -PathType Leaf)
        {
            return $candidate
        }
    }

    return $null
}