function Get-ArchiveFormatInfo
{
    <#
    .SYNOPSIS
    Determines the archive format, whether 7-Zip is required, and whether the archive is a compressed stream.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$ArchivePath
    )

    $fileName = [System.IO.Path]::GetFileName($ArchivePath)
    $lowerName = $fileName.ToLowerInvariant()
    $ext = [System.IO.Path]::GetExtension($ArchivePath).ToLowerInvariant()

    $isCompoundTar = (
    $lowerName.EndsWith('.tar.gz') -or
            $lowerName.EndsWith('.tar.bz2') -or
            $lowerName.EndsWith('.tar.xz') -or
            $lowerName.EndsWith('.tar.zst') -or
            $ext -eq '.tgz'
    )

    switch ($ext)
    {
        '.zip' {
            return @{
                Format = 'ZIP'
                Extension = '.zip'
                RequiresSevenZip = $false
                IsStreamFormat = $false
                IsCompoundTar = $false
            }
        }
        '.rar' {
            return @{
                Format = 'RAR'
                Extension = '.rar'
                RequiresSevenZip = $true
                IsStreamFormat = $false
                IsCompoundTar = $false
            }
        }
        '.7z' {
            return @{
                Format = '7Z'
                Extension = '.7z'
                RequiresSevenZip = $true
                IsStreamFormat = $false
                IsCompoundTar = $false
            }
        }
        '.tar' {
            return @{
                Format = 'TAR'
                Extension = '.tar'
                RequiresSevenZip = $true
                IsStreamFormat = $false
                IsCompoundTar = $false
            }
        }
        '.gz' {
            return @{
                Format = if ($isCompoundTar)
                {
                    'TAR.GZ'
                }
                else
                {
                    'GZ'
                }
                Extension = '.gz'
                RequiresSevenZip = $true
                IsStreamFormat = $true
                IsCompoundTar = $isCompoundTar
            }
        }
        '.tgz' {
            return @{
                Format = 'TGZ'
                Extension = '.tgz'
                RequiresSevenZip = $true
                IsStreamFormat = $true
                IsCompoundTar = $true
            }
        }
        '.bz2' {
            return @{
                Format = if ($isCompoundTar)
                {
                    'TAR.BZ2'
                }
                else
                {
                    'BZ2'
                }
                Extension = '.bz2'
                RequiresSevenZip = $true
                IsStreamFormat = $true
                IsCompoundTar = $isCompoundTar
            }
        }
        '.xz' {
            return @{
                Format = if ($isCompoundTar)
                {
                    'TAR.XZ'
                }
                else
                {
                    'XZ'
                }
                Extension = '.xz'
                RequiresSevenZip = $true
                IsStreamFormat = $true
                IsCompoundTar = $isCompoundTar
            }
        }
        '.zst' {
            return @{
                Format = if ($isCompoundTar)
                {
                    'TAR.ZST'
                }
                else
                {
                    'ZST'
                }
                Extension = '.zst'
                RequiresSevenZip = $true
                IsStreamFormat = $true
                IsCompoundTar = $isCompoundTar
            }
        }
        default {
            return $null
        }
    }
}

function Test-TarHeaderSignature
{
    <#
    .SYNOPSIS
    Checks whether a file on disk is a POSIX/GNU TAR archive by inspecting the 'ustar' magic signature at offset 257.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [string]$FilePath
    )

    if (-not (Test-Path -LiteralPath $FilePath -PathType Leaf))
    {
        return $false
    }

    try
    {
        $fInfo = [System.IO.FileInfo]::new($FilePath)
        if ($fInfo.Length -lt 512)
        {
            return $false
        }

        $fs = [System.IO.File]::Open($FilePath, [System.IO.FileMode]::Open, [System.IO.FileAccess]::Read, [System.IO.FileShare]::Read)
        try
        {
            $buf = New-Object byte[] 263
            $read = $fs.Read($buf, 0, 263)
            if ($read -lt 262)
            {
                return $false
            }
            # 'ustar' at byte offset 257..261 (75 73 74 61 72)
            return (
            $buf[257] -eq 0x75 -and
                    $buf[258] -eq 0x73 -and
                    $buf[259] -eq 0x74 -and
                    $buf[260] -eq 0x61 -and
                    $buf[261] -eq 0x72
            )
        }
        finally
        {
            $fs.Dispose()
        }
    }
    catch
    {
        return $false
    }
}