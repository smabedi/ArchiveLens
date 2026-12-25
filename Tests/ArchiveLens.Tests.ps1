#Requires -Version 5.1
<#
.SYNOPSIS
Automated Pester test suite for ArchiveLens.
#>

# --- 1. DISCOVERY PHASE (Only used for -Skip conditions) ---
$discoveryRoot = Split-Path -Path $PSScriptRoot -Parent
Import-Module -Name (Join-Path -Path $discoveryRoot -ChildPath 'ArchiveLens.psd1') -Force
$discovery7z = Find-SevenZipExecutable
$Skip7z = [string]::IsNullOrWhiteSpace($discovery7z)
$SkipZst = $true

if (-not $Skip7z) {
    if ((& $discovery7z i 2>&1 | Out-String) -match '(?i)\bzst\b') {
        $SkipZst = $false
    }
}

# --- 2. RUN PHASE (Full initialization for test execution) ---
BeforeAll {
    $script:RepoRoot = Split-Path -Path $PSScriptRoot -Parent
    $script:ManifestPath = Join-Path -Path $script:RepoRoot -ChildPath 'ArchiveLens.psd1'
    $script:CliScriptPath = Join-Path -Path $script:RepoRoot -ChildPath 'ArchiveToText.ps1'
    $manifestData = Import-PowerShellDataFile -Path $script:ManifestPath
    $script:CurrentVer = [string]$manifestData['ModuleVersion']
    $script:CmdLauncherPath = Join-Path -Path $script:RepoRoot -ChildPath 'ArchiveToText.cmd'
    $script:InstallScriptPath = Join-Path -Path $script:RepoRoot -ChildPath 'Install.ps1'

    Import-Module -Name $script:ManifestPath -Force -ErrorAction Stop
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    $script:SevenZipExe = Find-SevenZipExecutable

    function New-TestZipFromHashtables
    {
        param(
            [Parameter(Mandatory = $true)]
            [string]$ZipPath,

            [Parameter(Mandatory = $true)]
            [AllowEmptyCollection()]
            [array]$Entries
        )
        $fs = [System.IO.File]::Open($ZipPath, [System.IO.FileMode]::Create, [System.IO.FileAccess]::ReadWrite)
        $archive = [System.IO.Compression.ZipArchive]::new($fs, [System.IO.Compression.ZipArchiveMode]::Create, $false)
        try
        {
            foreach ($item in $Entries)
            {
                $entry = $archive.CreateEntry($item.Path)
                if ($null -ne $item.Bytes -and $item.Bytes.Length -gt 0)
                {
                    $stream = $entry.Open()
                    try
                    {
                        $stream.Write($item.Bytes, 0, $item.Bytes.Length)
                    }
                    finally
                    {
                        $stream.Dispose()
                    }
                }
            }
        }
        finally
        {
            $archive.Dispose()
            $fs.Dispose()
        }
    }

    function New-TestSourceTree
    {
        param(
            [Parameter(Mandatory = $true)]
            [string]$RootDir,

            [Parameter(Mandatory = $true)]
            [array]$Entries
        )
        [void][System.IO.Directory]::CreateDirectory($RootDir)
        foreach ($item in $Entries)
        {
            $fullPath = Join-Path -Path $RootDir -ChildPath ($item.Path.Replace('/', [System.IO.Path]::DirectorySeparatorChar))
            $parentDir = [System.IO.Path]::GetDirectoryName($fullPath)
            if (-not (Test-Path -LiteralPath $parentDir -PathType Container))
            {
                [void][System.IO.Directory]::CreateDirectory($parentDir)
            }
            [System.IO.File]::WriteAllBytes($fullPath, $item.Bytes)
        }
    }

    function New-TestTarWithSymlink
    {
        param(
            [Parameter(Mandatory = $true)]
            [string]$TarPath,

            [Parameter()]
            [string]$EntryName = 'evil_link',

            [Parameter()]
            [string]$LinkTarget = '../secret.txt'
        )

        $header = New-Object byte[] 512
        $ascii = [System.Text.Encoding]::ASCII

        $nameBytes = $ascii.GetBytes($EntryName)
        [Array]::Copy($nameBytes, 0, $header, 0, $nameBytes.Length)

        $modeBytes = $ascii.GetBytes('0000777')
        [Array]::Copy($modeBytes, 0, $header, 100, $modeBytes.Length)

        $zeroOctal7 = $ascii.GetBytes('0000000')
        [Array]::Copy($zeroOctal7, 0, $header, 108, $zeroOctal7.Length)
        [Array]::Copy($zeroOctal7, 0, $header, 116, $zeroOctal7.Length)

        $zeroOctal11 = $ascii.GetBytes('00000000000')
        [Array]::Copy($zeroOctal11, 0, $header, 124, $zeroOctal11.Length)
        [Array]::Copy($zeroOctal11, 0, $header, 136, $zeroOctal11.Length)

        # Checksum placeholder (8 ASCII spaces at offset 148..155)
        for ($i = 148; $i -lt 156; $i++) { $header[$i] = 0x20 }

        # Typeflag '2' (POSIX symbolic link)
        $header[156] = [byte][char]'2'

        $targetBytes = $ascii.GetBytes($LinkTarget)
        [Array]::Copy($targetBytes, 0, $header, 157, $targetBytes.Length)

        # POSIX ustar magic ('ustar\0') and version ('00')
        $ustarBytes = [byte[]]@(0x75, 0x73, 0x74, 0x61, 0x72, 0x00, 0x30, 0x30)
        [Array]::Copy($ustarBytes, 0, $header, 257, $ustarBytes.Length)

        $sum = 0
        for ($i = 0; $i -lt 512; $i++) { $sum += [int]$header[$i] }
        $chkBytes = $ascii.GetBytes(([Convert]::ToString($sum, 8)).PadLeft(6, '0'))
        [Array]::Copy($chkBytes, 0, $header, 148, 6)
        $header[154] = 0x00
        $header[155] = 0x20

        # 512-byte header followed by two 512-byte zero EOF blocks
        $tarBytes = New-Object byte[] 1536
        [Array]::Copy($header, 0, $tarBytes, 0, 512)
        [System.IO.File]::WriteAllBytes($TarPath, $tarBytes)
    }
}

Describe 'ArchiveLens Core Functionality' {
    BeforeEach {
        $script:WorkDir = Join-Path -Path ([System.IO.Path]::GetTempPath()) -ChildPath ("ArchiveLensTests_" + [guid]::NewGuid().ToString('N'))
        [void][System.IO.Directory]::CreateDirectory($script:WorkDir)
    }

    AfterEach {
        if (Test-Path -LiteralPath $script:WorkDir)
        {
            Remove-Item -LiteralPath $script:WorkDir -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    Context 'Module Structure and Export Isolation' {
        It 'Exports only the three public commands and ArchiveToText alias without leaking Private helpers' {
            $mod = Get-Module -Name 'ArchiveLens'
            $mod | Should -Not -BeNullOrEmpty
            $mod.Version.ToString() | Should -Be $script:CurrentVer

            $exportedFunctions = @($mod.ExportedFunctions.Keys | Sort-Object)
            $exportedFunctions | Should -Be @('Convert-ArchiveToText', 'Find-SevenZipExecutable', 'Uninstall-ArchiveLens')

            $exportedAliases = @($mod.ExportedAliases.Keys | Sort-Object)
            $exportedAliases | Should -Be @('ArchiveToText')

            $privateHelpers = @(
                'Resolve-NormalizedFullPath',
                'Get-ArchiveFormatInfo',
                'Expand-ZipArchiveSafely',
                'Invoke-SevenZipSinglePass',
                'Read-AndClassifyFile',
                'ConvertTo-ArchiveLensJsonReport',
                'Copy-ArchiveLensPackageToDirectory'
            )
            foreach ($helperName in $privateHelpers)
            {
                (Get-Command -Name $helperName -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Basic ZIP Behavior and Output Path Resolution' {
        It 'Extracts a ZIP with nested directories, preserves deterministic order, and defaults output to <BaseName>.txt' {
            $zipPath = Join-Path $script:WorkDir 'SampleProject.zip'
            $expectedOut = Join-Path $script:WorkDir 'SampleProject.txt'

            $utf8 = [System.Text.UTF8Encoding]::new($false)
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'z_folder/last.txt'; Bytes = $utf8.GetBytes("Last file content`n") },
                @{ Path = 'a_folder/first.py'; Bytes = $utf8.GetBytes("print('hello')`n") },
                @{ Path = 'README.md'; Bytes = $utf8.GetBytes("# Sample Project`n") },
                @{ Path = 'assets/icon.svg'; Bytes = $utf8.GetBytes("<svg xmlns='http://www.w3.org/2000/svg'></svg>`n") }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -PassThru
            $res | Should -Not -BeNullOrEmpty
            $res.ExitCode | Should -Be 0
            $res.OutputPath | Should -Be $expectedOut
            $res.DiscoveredCount | Should -Be 4
            $res.IncludedCount | Should -Be 4
            $res.SkippedCount | Should -Be 0
            $res.FailedCount | Should -Be 0
            (Test-Path -LiteralPath $expectedOut) | Should -BeTrue

            $reportText = [System.IO.File]::ReadAllText($expectedOut, $utf8)

            $reportText | Should -Match 'SECTION A: REPORT HEADER AND SUMMARY'
            $reportText | Should -Match 'SECTION B: COMPLETE FILE INVENTORY'
            $reportText | Should -Match 'SECTION C: SKIPPED, EXCLUDED, AND FAILED FILES'
            $reportText | Should -Match 'SECTION D: READABLE FILE CONTENTS'
            $reportText | Should -Match 'SECTION E: FINAL STATUS'

            # Verify deterministic ordering (a_folder/first.py < assets/icon.svg < README.md < z_folder/last.txt)
            $idxReadme = $reportText.IndexOf('BEGIN FILE: README.md')
            $idxFirst = $reportText.IndexOf('BEGIN FILE: a_folder/first.py')
            $idxSvg = $reportText.IndexOf('BEGIN FILE: assets/icon.svg')
            $idxLast = $reportText.IndexOf('BEGIN FILE: z_folder/last.txt')

            $idxFirst  | Should -BeGreaterOrEqual 0
            $idxSvg    | Should -BeGreaterThan $idxFirst
            $idxReadme | Should -BeGreaterThan $idxSvg
            $idxLast   | Should -BeGreaterThan $idxReadme
        }

        It 'Handles paths containing spaces and special characters' {
            $subDir = Join-Path $script:WorkDir 'Folder With Spaces & (Symbols)'
            [void][System.IO.Directory]::CreateDirectory($subDir)
            $zipPath = Join-Path $subDir 'My Archive (v1).zip'
            $outPath = Join-Path $subDir 'Custom Report (v1).txt'

            $utf8 = [System.Text.UTF8Encoding]::new($false)
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'sub dir/hello world.txt'; Bytes = $utf8.GetBytes("Space path test`n") }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -PassThru
            $res.ExitCode | Should -Be 0
            (Test-Path -LiteralPath $outPath) | Should -BeTrue
            $content = [System.IO.File]::ReadAllText($outPath)
            $content | Should -Match 'BEGIN FILE: sub dir/hello world.txt'
        }

        It 'Handles an empty ZIP archive cleanly' {
            $zipPath = Join-Path $script:WorkDir 'Empty.zip'
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @()

            $res = Convert-ArchiveToText -ArchivePath $zipPath -PassThru
            $res.ExitCode | Should -Be 0
            $res.DiscoveredCount | Should -Be 0
            $res.IncludedCount | Should -Be 0
            $content = [System.IO.File]::ReadAllText($res.OutputPath)
            $content | Should -Match '\(Archive contains no files\.\)'
        }

        It 'Handles an archive containing only binary files' {
            $zipPath = Join-Path $script:WorkDir 'OnlyBinaries.zip'
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'logo.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00) },
                @{ Path = 'app.exe'; Bytes = [byte[]]@(0x4D, 0x5A, 0x90, 0x00, 0x03, 0x00, 0x00, 0x00) }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -PassThru
            $res.ExitCode | Should -Be 0
            $res.DiscoveredCount | Should -Be 2
            $res.IncludedCount | Should -Be 0
            $res.SkippedCount | Should -Be 2

            $content = [System.IO.File]::ReadAllText($res.OutputPath)
            $content | Should -Match 'logo\.png \[Skipped\]'
            $content | Should -Match 'app\.exe \[Skipped\]'
            $content | Should -Match '\(No readable text files were included in this report\.\)'
        }

        It 'Runs -ListOnly without creating any report file on disk and maintains exit codes' {
            $zipPath = Join-Path $script:WorkDir 'ListOnlyTest.zip'
            $outPath = Join-Path $script:WorkDir 'ListOnlyTest.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'file1.txt'; Bytes = $utf8.GetBytes("content1") },
                @{ Path = 'image.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47) }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -ListOnly -PassThru
            $res.ExitCode | Should -Be 0
            $res.DiscoveredCount | Should -Be 2
            $res.IncludedCount | Should -Be 1
            $res.SkippedCount | Should -Be 1

            (Test-Path -LiteralPath $outPath) | Should -BeFalse
        }

        It 'Runs -ListOnly -SaveReport and generates the expected report file' {
            $zipPath = Join-Path $script:WorkDir 'ListOnlySaveTest.zip'
            $outPath = Join-Path $script:WorkDir 'ListOnlySaveTest.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'notes.md'; Bytes = $utf8.GetBytes("notes here") },
                @{ Path = 'bin.exe'; Bytes = [byte[]]@(0x4D, 0x5A, 0x00) }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -ListOnly -SaveReport -PassThru
            $res.ExitCode | Should -Be 0
            $res.DiscoveredCount | Should -Be 2

            (Test-Path -LiteralPath $outPath) | Should -BeTrue
            $content = [System.IO.File]::ReadAllText($outPath)

            $content | Should -Match 'SECTION A: REPORT HEADER'
            $content | Should -Match 'SECTION B: COMPLETE FILE INVENTORY'
            $content | Should -Not -Match 'SECTION D: READABLE FILE CONTENTS'
            $content | Should -Match 'notes\.md'
            $content | Should -Match 'bin\.exe'
        }

        It 'Runs -ListOnly -DeepScan and successfully classifies disguised binaries without extracting text to report' {
            $zipPath = Join-Path $script:WorkDir 'DeepScanTest.zip'
            $outPath = Join-Path $script:WorkDir 'DeepScanTest.txt'
            $fakeTxtBytes = [byte[]]@(0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x00, 0x01, 0x02, 0x03, 0x04)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'disguised.txt'; Bytes = $fakeTxtBytes }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -ListOnly -DeepScan -SaveReport -PassThru
            $res.IncludedCount | Should -Be 0
            $res.SkippedCount | Should -Be 1

            $content = [System.IO.File]::ReadAllText($outPath)
            $content | Should -Match 'disguised\.txt \[Skipped\s*\] -- Unrecognized binary data'
            $content | Should -Not -Match 'SECTION D: READABLE FILE CONTENTS'
        }

        It 'Permits -ListOnly to run cleanly without -Force even if the default report path already exists' {
            $zipPath = Join-Path $script:WorkDir 'ListOnlyOverwrite.zip'
            $outPath = Join-Path $script:WorkDir 'ListOnlyOverwrite.txt'
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'dummy.txt'; Bytes = [byte[]]@(1, 2, 3) }
            )

            # Create a file at the target output path
            [System.IO.File]::WriteAllText($outPath, "EXISTING PROTECTED CONTENT")

            # This should NOT throw an error because -SaveReport is not active
            $res = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -ListOnly -PassThru

            $res.ExitCode | Should -Be 0
            $res.OutputPath | Should -BeNullOrEmpty

            # Verify the original file was completely untouched
            [System.IO.File]::ReadAllText($outPath) | Should -Be 'EXISTING PROTECTED CONTENT'
        }
    }

    Context '7-Zip Multi-Format Support (.7z, .tar, .gz, .tgz, .bz2, .xz, .zst)' {
        It 'Extracts a .7z archive and reports ArchiveFormat as 7Z' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_7z'
            $archivePath = Join-Path $script:WorkDir 'Bundle.7z'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'src/App.java'; Bytes = $utf8.GetBytes("public class App {}`n") },
                @{ Path = 'README.md'; Bytes = $utf8.GetBytes("# 7Z Test`n") }
            )

            & $script:SevenZipExe a -t7z -bd -y -- $archivePath "$srcDir\*" | Out-Null
            $LASTEXITCODE | Should -Be 0

            $res = Convert-ArchiveToText -ArchivePath $archivePath -PassThru
            $res.ExitCode | Should -Be 0
            $res.ArchiveFormat | Should -Be '7Z'
            $res.DiscoveredCount | Should -Be 2
            $res.IncludedCount | Should -Be 2

            $report = [System.IO.File]::ReadAllText($res.OutputPath, $utf8)
            $report | Should -Match 'Archive Format\s*:\s*7Z'
            $report | Should -Match 'public class App \{\}'
        }

        It 'Extracts a standalone .tar archive and reports ArchiveFormat as TAR' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_tar'
            $archivePath = Join-Path $script:WorkDir 'Bundle.tar'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'config/settings.json'; Bytes = $utf8.GetBytes("{`"ok`": true}`n") },
                @{ Path = 'notes.txt'; Bytes = $utf8.GetBytes("TAR test file`n") }
            )

            & $script:SevenZipExe a -ttar -bd -y -- $archivePath "$srcDir\*" | Out-Null
            $LASTEXITCODE | Should -Be 0

            $res = Convert-ArchiveToText -ArchivePath $archivePath -PassThru
            $res.ExitCode | Should -Be 0
            $res.ArchiveFormat | Should -Be 'TAR'
            $res.IncludedCount | Should -Be 2
            [System.IO.File]::ReadAllText($res.OutputPath, $utf8) | Should -Match 'TAR test file'
        }

        It 'Extracts compound .tar.gz and .tgz archives via two-stage extraction and strips .tar.gz for default OutputPath' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_targz'
            $tarPath = Join-Path $script:WorkDir 'ReleasePkg.tar'
            $tarGzPath = Join-Path $script:WorkDir 'ReleasePkg.tar.gz'
            $tgzPath = Join-Path $script:WorkDir 'ReleaseShort.tgz'
            $expectedTarGzOut = Join-Path $script:WorkDir 'ReleasePkg.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'module/core.ps1'; Bytes = $utf8.GetBytes("Write-Host 'from tar.gz'`n") },
                @{ Path = 'MANIFEST.txt'; Bytes = $utf8.GetBytes("v1.0`n") }
            )

            & $script:SevenZipExe a -ttar -bd -y -- $tarPath "$srcDir\*" | Out-Null
            & $script:SevenZipExe a -tgzip -bd -y -- $tarGzPath $tarPath | Out-Null
            Copy-Item -LiteralPath $tarGzPath -Destination $tgzPath -Force

            # Test .tar.gz
            $resTarGz = Convert-ArchiveToText -ArchivePath $tarGzPath -PassThru
            $resTarGz.ExitCode | Should -Be 0
            $resTarGz.ArchiveFormat | Should -Be 'TAR.GZ'
            $resTarGz.OutputPath | Should -Be $expectedTarGzOut
            $resTarGz.IncludedCount | Should -Be 2
            [System.IO.File]::ReadAllText($expectedTarGzOut, $utf8) | Should -Match "Write-Host 'from tar\.gz'"

            # Test .tgz
            $resTgz = Convert-ArchiveToText -ArchivePath $tgzPath -PassThru
            $resTgz.ExitCode | Should -Be 0
            $resTgz.ArchiveFormat | Should -Be 'TGZ'
            $resTgz.IncludedCount | Should -Be 2
        }

        It 'Extracts a standalone single-file .gz stream (non-TAR)' -Skip:$Skip7z {
            $rawFile = Join-Path $script:WorkDir 'server.log'
            $gzPath = Join-Path $script:WorkDir 'server.log.gz'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            [System.IO.File]::WriteAllBytes($rawFile,$utf8.GetBytes("2026-10-22 INFO Server started`n"))

            & $script:SevenZipExe a -tgzip -bd -y -- $gzPath $rawFile | Out-Null
            Remove-Item -LiteralPath $rawFile -Force

            $res = Convert-ArchiveToText -ArchivePath $gzPath -PassThru
            $res.ExitCode | Should -Be 0
            $res.ArchiveFormat | Should -Be 'GZ'
            $res.IncludedCount | Should -Be 1
            [System.IO.File]::ReadAllText($res.OutputPath, $utf8) | Should -Match '2026-10-22 INFO Server started'
        }

        It 'Extracts compound .tar.bz2 and standalone .bz2 archives' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_bz2'
            $tarPath = Join-Path $script:WorkDir 'Pkg.tar'
            $tarBz2Path = Join-Path $script:WorkDir 'Pkg.tar.bz2'
            $expectedOut = Join-Path $script:WorkDir 'Pkg.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'bzip_test.txt'; Bytes = $utf8.GetBytes("Hello from BZip2 TAR`n") }
            )

            & $script:SevenZipExe a -ttar -bd -y -- $tarPath "$srcDir\*" | Out-Null
            & $script:SevenZipExe a -tbzip2 -bd -y -- $tarBz2Path $tarPath | Out-Null

            $res = Convert-ArchiveToText -ArchivePath $tarBz2Path -PassThru
            $res.ExitCode | Should -Be 0
            $res.ArchiveFormat | Should -Be 'TAR.BZ2'
            $res.OutputPath | Should -Be $expectedOut
            $res.IncludedCount | Should -Be 1
            [System.IO.File]::ReadAllText($expectedOut, $utf8) | Should -Match 'Hello from BZip2 TAR'
        }

        It 'Extracts compound .tar.xz and standalone .xz archives' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_xz'
            $tarPath = Join-Path $script:WorkDir 'XzBundle.tar'
            $tarXzPath = Join-Path $script:WorkDir 'XzBundle.tar.xz'
            $expectedOut = Join-Path $script:WorkDir 'XzBundle.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'xz_note.md'; Bytes = $utf8.GetBytes("# XZ Compression Works`n") }
            )

            & $script:SevenZipExe a -ttar -bd -y -- $tarPath "$srcDir\*" | Out-Null
            & $script:SevenZipExe a -txz -bd -y -- $tarXzPath $tarPath | Out-Null

            $res = Convert-ArchiveToText -ArchivePath $tarXzPath -PassThru
            $res.ExitCode | Should -Be 0
            $res.ArchiveFormat | Should -Be 'TAR.XZ'
            $res.OutputPath | Should -Be $expectedOut
            $res.IncludedCount | Should -Be 1
            [System.IO.File]::ReadAllText($expectedOut, $utf8) | Should -Match '# XZ Compression Works'
        }

        It 'Resolves base filename as RelativePath for headerless single-stream archives during -ListOnly' -Skip:$Skip7z {
            $rawFile = Join-Path $script:WorkDir 'StreamData.log'
            $xzPath = Join-Path $script:WorkDir 'StreamData.log.xz'
            $outPath = Join-Path $script:WorkDir 'StreamData.log.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            [System.IO.File]::WriteAllBytes($rawFile, $utf8.GetBytes("headerless stream data"))
            & $script:SevenZipExe a -txz -bd -y -- $xzPath $rawFile | Out-Null
            Remove-Item -LiteralPath $rawFile -Force

            # Run ListOnly and verify the empty path was safely fallback-named
            $res = Convert-ArchiveToText -ArchivePath $xzPath -OutputPath $outPath -ListOnly -SaveReport -PassThru
            $res.ExitCode | Should -Be 0
            $res.IncludedCount | Should -Be 1

            $report = [System.IO.File]::ReadAllText($outPath)
            $report | Should -Match 'StreamData\.log'
        }

        It 'Extracts compound .tar.zst and standalone .zst archives when supported by installed 7-Zip' -Skip:$SkipZst {
            $srcDir = Join-Path $script:WorkDir 'src_zst'
            $tarPath = Join-Path $script:WorkDir 'ZstBundle.tar'
            $tarZstPath = Join-Path $script:WorkDir 'ZstBundle.tar.zst'
            $expectedOut = Join-Path $script:WorkDir 'ZstBundle.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'zst_file.txt'; Bytes = $utf8.GetBytes("Zstandard archive content`n") }
            )

            # 1. Create a standard TAR file using vanilla 7-Zip
            & $script:SevenZipExe a -ttar -bd -y -- $tarPath "$srcDir\*" | Out-Null

            # 2. Package the TAR into a valid, uncompressed Zstandard (ZST) Raw Block frame
            $tarBytes = [System.IO.File]::ReadAllBytes($tarPath)
            $L = $tarBytes.Length

            $zstStream = [System.IO.MemoryStream]::new()
            # Magic: 28 B5 2F FD | FHD: E0 (Single Segment, 8-byte FCS, No Checksum, No Dict)
            $zstStream.Write([byte[]]@(0x28, 0xB5, 0x2F, 0xFD, 0xE0), 0, 5)
            # FCS (8 bytes, Little Endian)
            $zstStream.Write([BitConverter]::GetBytes([long]$L), 0, 8)

            # Block Header: 3 bytes (Last_Block=1, Type=Raw_Block=0, Size=L)
            $blockVal = ($L -shl 3) -bor 1
            $zstStream.Write([byte[]]@(
                [byte]($blockVal -band 0xFF),
                [byte](($blockVal -shr 8) -band 0xFF),
                [byte](($blockVal -shr 16) -band 0xFF)
            ), 0, 3)

            # Block Content
            $zstStream.Write($tarBytes, 0, $L)

            [System.IO.File]::WriteAllBytes($tarZstPath, $zstStream.ToArray())
            $zstStream.Dispose()

            # 3. Test extraction
            $res = Convert-ArchiveToText -ArchivePath $tarZstPath -PassThru
            $res.ExitCode | Should -Be 0
            $res.ArchiveFormat | Should -Be 'TAR.ZST'
            $res.OutputPath | Should -Be $expectedOut
            $res.IncludedCount | Should -Be 1
            [System.IO.File]::ReadAllText($expectedOut, $utf8) | Should -Match 'Zstandard archive content'
        }

        It 'Does not miscount subdirectories as empty text files during fast -ListOnly on .7z archives' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_7z_dirs'
            $archivePath = Join-Path $script:WorkDir 'NestedDirs.7z'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'src/sub/App.java'; Bytes = $utf8.GetBytes("public class App {}`n") },
                @{ Path = 'README.md'; Bytes = $utf8.GetBytes("# Nested 7z`n") }
            )

            & $script:SevenZipExe a -t7z -bd -y -- $archivePath "$srcDir\*" | Out-Null
            $LASTEXITCODE | Should -Be 0

            $res = Convert-ArchiveToText -ArchivePath $archivePath -ListOnly -PassThru
            $res.ExitCode | Should -Be 0
            $res.DiscoveredCount | Should -Be 2
            $res.IncludedCount | Should -Be 2
            $res.SkippedCount | Should -Be 0
        }

        It 'Rejects POSIX TAR archives containing symbolic links during pre-inspection' -Skip:$Skip7z {
            $tarPath = Join-Path $script:WorkDir 'SymlinkAttack.tar'
            $outPath = Join-Path $script:WorkDir 'SymlinkAttack.txt'
            New-TestTarWithSymlink -TarPath $tarPath -EntryName 'evil_link' -LinkTarget '../secret.txt'

            { Convert-ArchiveToText -ArchivePath $tarPath -OutputPath $outPath -ErrorAction Stop } | Should -Throw '*Security violation*symbolic link*'
            (Test-Path -LiteralPath $outPath) | Should -BeFalse

            { Convert-ArchiveToText -ArchivePath $tarPath -ListOnly -ErrorAction Stop } | Should -Throw '*Security violation*symbolic link*'
        }
    }

    Context 'Unicode, Persian, Arabic, and Encoding Detection' {
        It 'Correctly decodes UTF-8 (no BOM), UTF-8 (BOM), UTF-16 LE, and UTF-16 BE with Persian and Arabic text' {
            $zipPath = Join-Path $script:WorkDir 'UnicodeSuite.zip'

            $persianText = "سلام دنیا! این یک متن آزمایشی به زبان فارسی است.`n"
            $arabicText = "مرحبا بالعالم! هذا نص تجريبي باللغة العربية.`n"
            $utf16LeText = "UTF-16 Little Endian — فارسی — Русский — 中文`n"
            $utf16BeText = "UTF-16 Big Endian — العربية — Español`n"

            $utf8NoBomBytes = ([System.Text.UTF8Encoding]::new($false)).GetBytes($persianText)
            $utf8BomBytes = [byte[]]@(0xEF, 0xBB, 0xBF) + ([System.Text.UTF8Encoding]::new($false)).GetBytes($arabicText)
            $utf16LeBytes = [byte[]]@(0xFF, 0xFE) + [System.Text.Encoding]::Unicode.GetBytes($utf16LeText)
            $utf16BeBytes = [byte[]]@(0xFE, 0xFF) + [System.Text.Encoding]::BigEndianUnicode.GetBytes($utf16BeText)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'persian_utf8.txt'; Bytes = $utf8NoBomBytes },
                @{ Path = 'arabic_utf8bom.txt'; Bytes = $utf8BomBytes },
                @{ Path = 'multi_utf16le.txt'; Bytes = $utf16LeBytes },
                @{ Path = 'multi_utf16be.txt'; Bytes = $utf16BeBytes }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -PassThru
            $res.ExitCode | Should -Be 0
            $res.IncludedCount | Should -Be 4

            $report = [System.IO.File]::ReadAllText($res.OutputPath,[System.Text.UTF8Encoding]::new($false))
            $report | Should -Match 'سلام دنیا! این یک متن آزمایشی به زبان فارسی است\.'
            $report | Should -Match 'مرحبا بالعالم! هذا نص تجريبي باللغة العربية\.'
            $report | Should -Match 'UTF-16 Little Endian — فارسی — Русский — 中文'
            $report | Should -Match 'UTF-16 Big Endian — العربية — Español'
            $report | Should -Match 'UTF-8 \(BOM\)'
            $report | Should -Match 'UTF-16 LE \(BOM\)'
            $report | Should -Match 'UTF-16 BE \(BOM\)'
        }

        It 'Includes a file with an unfamiliar extension (.customdsl) when it contains valid text' {
            $zipPath = Join-Path $script:WorkDir 'CustomExt.zip'
            $bytes = ([System.Text.UTF8Encoding]::new($false)).GetBytes("rule allow_all { action = permit }`n")

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'policies/firewall.customdsl'; Bytes = $bytes }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -PassThru
            $res.IncludedCount | Should -Be 1
            $report = [System.IO.File]::ReadAllText($res.OutputPath)
            $report | Should -Match 'BEGIN FILE: policies/firewall\.customdsl'
            $report | Should -Match 'rule allow_all'
        }

        It 'Rejects a binary file disguised with a .txt extension (contains NUL or binary control bytes)' {
            $zipPath = Join-Path $script:WorkDir 'DisguisedBinary.zip'
            $fakeTxtBytes = [byte[]]@(0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x00, 0x01, 0x02, 0x03, 0x04, 0xFF, 0xFE)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'notes.txt'; Bytes = $fakeTxtBytes }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -PassThru
            $res.IncludedCount | Should -Be 0
            $res.SkippedCount | Should -Be 1
            $report = [System.IO.File]::ReadAllText($res.OutputPath)
            $report | Should -Match 'notes\.txt \[Skipped\s*\] -- Unrecognized binary data'
        }

        It 'Detects disguised 7z, XZ, ZST, and BZip2 magic headers even when given a .txt extension' {
            $zipPath = Join-Path $script:WorkDir 'MagicDisguised.zip'
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'fake_7z.txt'; Bytes = [byte[]]@(0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0x00, 0x04) },
                @{ Path = 'fake_xz.txt'; Bytes = [byte[]]@(0xFD, 0x37, 0x7A, 0x58, 0x5A, 0x00, 0x00, 0x01) },
                @{ Path = 'fake_zst.txt'; Bytes = [byte[]]@(0x28, 0xB5, 0x2F, 0xFD, 0x20, 0x00, 0x00, 0x00) },
                @{ Path = 'fake_bz2.txt'; Bytes = [byte[]]@(0x42, 0x5A, 0x68, 0x39, 0x31, 0x41, 0x59, 0x26) }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -PassThru
            $res.IncludedCount | Should -Be 0
            $res.SkippedCount | Should -Be 4
            $report = [System.IO.File]::ReadAllText($res.OutputPath)
            $report | Should -Match '7-Zip archive signature'
            $report | Should -Match 'XZ compressed signature'
            $report | Should -Match 'Zstandard \(ZST\) compressed signature'
            $report | Should -Match 'BZip2 compressed signature'
        }

        It 'Flags invalid UTF-8 as Failed (Partial Success exit code 2) when fallback encoding is disabled' {
            $zipPath = Join-Path $script:WorkDir 'InvalidUtf8.zip'
            $badUtf8 = [byte[]]@(0x41, 0x42, 0xC0, 0xAF, 0xFE, 0xFF, 0x43)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'broken.txt'; Bytes = $badUtf8 }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -FallbackEncodingCodePage 0 -PassThru
            $res.FailedCount | Should -Be 1
            $res.ExitCode | Should -Be 2
            $report = [System.IO.File]::ReadAllText($res.OutputPath)
            $report | Should -Match 'broken\.txt \[Failed\s*\] -- Text decoding failed'
        }

        It 'Preserves text files without a trailing newline without corrupting the END FILE boundary' {
            $zipPath = Join-Path $script:WorkDir 'NoNewline.zip'
            $bytes = ([System.Text.UTF8Encoding]::new($false)).GetBytes("line without newline at end")

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'no_nl.txt'; Bytes = $bytes }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -PassThru
            $res.ExitCode | Should -Be 0
            $report = [System.IO.File]::ReadAllText($res.OutputPath)
            $report | Should -Match "line without newline at end`n\[ArchiveLens Note: Original file had no trailing newline\]`n--------------------------------------------------------------------------------`nEND FILE: no_nl\.txt"
        }
    }

    Context 'Git Exclusion and Sensitive File Filtering' {
        It 'Excludes .git files by default and includes them when -IncludeGit is specified' {
            $zipPath = Join-Path $script:WorkDir 'RepoWithGit.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '.git/config'; Bytes = $utf8.GetBytes("[core]`nrepositoryformatversion = 0`n") },
                @{ Path = 'src/main.ps1'; Bytes = $utf8.GetBytes("Write-Output 'ok'`n") }
            )

            $resDefault = Convert-ArchiveToText -ArchivePath $zipPath -PassThru
            $resDefault.IncludedCount | Should -Be 1
            $resDefault.ExcludedCount | Should -Be 1
            $reportDefault = [System.IO.File]::ReadAllText($resDefault.OutputPath)
            $reportDefault | Should -Match '\.git/config \[Excluded\] -- Excluded by default \(\.git directory\)'

            $resWithGit = Convert-ArchiveToText -ArchivePath $zipPath -IncludeGit -Force -PassThru
            $resWithGit.IncludedCount | Should -Be 2
            $resWithGit.ExcludedCount | Should -Be 0
            $reportWithGit = [System.IO.File]::ReadAllText($resWithGit.OutputPath)
            $reportWithGit | Should -Match 'BEGIN FILE: \.git/config'
        }

        It 'Excludes .env and private key files when -ExcludeSensitive is used' {
            $zipPath = Join-Path $script:WorkDir 'Secrets.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '.env'; Bytes = $utf8.GetBytes("API_KEY=secret123`n") },
                @{ Path = 'id_rsa'; Bytes = $utf8.GetBytes("-----BEGIN RSA PRIVATE KEY-----`n") },
                @{ Path = 'app.py'; Bytes = $utf8.GetBytes("import os`n") }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -ExcludeSensitive -PassThru
            $res.IncludedCount | Should -Be 1
            $res.ExcludedCount | Should -Be 2
            $report = [System.IO.File]::ReadAllText($res.OutputPath)
            $report | Should -Not -Match 'API_KEY=secret123'
            $report | Should -Match '\.env \[Excluded\]'
        }
    }

    Context 'Output Protection, Validation, and Security Safeguards' {
        It 'Refuses to overwrite an existing output file unless -Force is passed' {
            $zipPath = Join-Path $script:WorkDir 'OverwriteTest.zip'
            $outPath = Join-Path $script:WorkDir 'OverwriteTest.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'a.txt'; Bytes = $utf8.GetBytes("hello`n") }
            )
            [System.IO.File]::WriteAllText($outPath, 'EXISTING_PROTECTED_CONTENT')

            { Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -ErrorAction Stop } | Should -Throw '*already exists*'
            [System.IO.File]::ReadAllText($outPath) | Should -Be 'EXISTING_PROTECTED_CONTENT'

            $res = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -Force -PassThru
            $res.ExitCode | Should -Be 0
            [System.IO.File]::ReadAllText($outPath) | Should -Match 'ARCHIVELENS INSPECTION REPORT'
        }

        It 'Rejects OutputPath equal to ArchivePath' {
            $zipPath = Join-Path $script:WorkDir 'SamePath.zip'
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @()

            { Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $zipPath -Force -ErrorAction Stop } | Should -Throw '*cannot be the same*'
        }

        It 'Rejects missing output directory without silently creating arbitrary folder trees' {
            $zipPath = Join-Path $script:WorkDir 'MissingDir.zip'
            $badOut = Join-Path $script:WorkDir 'NonExistentSubfolder\Report.txt'
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @()

            { Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $badOut -ErrorAction Stop } | Should -Throw '*does not exist*'
        }

        It 'Blocks Zip-Slip path traversal entries and leaves no misleading report behind' {
            $zipPath = Join-Path $script:WorkDir 'MaliciousTraversal.zip'
            $outPath = Join-Path $script:WorkDir 'MaliciousTraversal.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '../../evil_escape.txt'; Bytes = $utf8.GetBytes("pwned`n") }
            )

            { Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -ErrorAction Stop } | Should -Throw '*Security violation*'
            (Test-Path -LiteralPath $outPath) | Should -BeFalse
        }

        It 'Fails cleanly on a corrupt ZIP archive and cleans up temporary files' {
            $corruptZip = Join-Path $script:WorkDir 'Corrupt.zip'
            $outPath = Join-Path $script:WorkDir 'Corrupt.txt'
            [System.IO.File]::WriteAllBytes($corruptZip, [byte[]]@(0x50, 0x4B, 0x03, 0x04, 0xFF, 0x00, 0x12))

            { Convert-ArchiveToText -ArchivePath $corruptZip -OutputPath $outPath -ErrorAction Stop } | Should -Throw '*Failed to open ZIP archive*'
            (Test-Path -LiteralPath $outPath) | Should -BeFalse
        }

        It 'Enforces -MaxEntryCount safety limit' {
            $zipPath = Join-Path $script:WorkDir 'TooManyEntries.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '1.txt'; Bytes = $utf8.GetBytes("1") },
                @{ Path = '2.txt'; Bytes = $utf8.GetBytes("2") },
                @{ Path = '3.txt'; Bytes = $utf8.GetBytes("3") }
            )

            { Convert-ArchiveToText -ArchivePath $zipPath -MaxEntryCount 2 -ErrorAction Stop } | Should -Throw '*exceeds the configured safety limit*'
        }

        It 'Enforces -MaxTotalSizeMB safety limit even during -ListOnly dry-runs' {
            $zipPath = Join-Path $script:WorkDir 'LargeDryRun.zip'

            # Create a ZIP containing a 2 MB file
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'big_file.bin'; Bytes = New-Object byte[] 2MB }
            )

            # Cap the extraction at 1 MB. This should throw even in -ListOnly mode.
            {
                Convert-ArchiveToText -ArchivePath $zipPath -MaxTotalSizeMB 1 -ListOnly -ErrorAction Stop
            } | Should -Throw '*exceeds the configured safety limit*'
        }

        It 'Produces a clear actionable error for 7-Zip formats (.rar, .7z, .tar, .gz, .tgz, .bz2, .xz, .zst) when 7-Zip is unavailable' {
            $nonExistent7z = Join-Path $script:WorkDir 'missing_7z.exe'
            foreach ($ext in @('.rar', '.7z', '.tar', '.gz', '.tgz', '.bz2', '.xz', '.zst'))
            {
                $fakeArchive = Join-Path $script:WorkDir ("Sample" + $ext)
                [System.IO.File]::WriteAllBytes($fakeArchive, [byte[]]@(0x00, 0x01, 0x02, 0x03))
                { Convert-ArchiveToText -ArchivePath $fakeArchive -SevenZipPath $nonExistent7z -ErrorAction Stop } | Should -Throw '*7-Zip*'
            }
        }
    }

    Context 'Structured JSON Output (-AsJson) and Universal Stdout (-Stdout)' {
        It 'Generates a valid, deterministic, UTF-8 (no BOM) JSON report defaulting to the archive base name with a .json extension when -AsJson is specified' {
            $zipPath = Join-Path $script:WorkDir 'JsonProject.zip'
            $expectedOut = Join-Path $script:WorkDir 'JsonProject.json'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'z_folder/last.txt'; Bytes = $utf8.GetBytes("Last file`n") },
                @{ Path = 'a_folder/first.js'; Bytes = $utf8.GetBytes("console.log('hello');`n") },
                @{ Path = 'logo.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00) },
                @{ Path = '.git/config'; Bytes = $utf8.GetBytes("[core]`n") }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -PassThru
            $res.ExitCode | Should -Be 0
            $res.OutputFormat | Should -Be 'JSON'
            $res.OutputPath | Should -Be $expectedOut
            (Test-Path -LiteralPath $expectedOut) | Should -BeTrue

            # Verify UTF-8 without BOM and LF-only line endings
            $rawBytes = [System.IO.File]::ReadAllBytes($expectedOut)
            ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF) | Should -BeFalse

            $rawJson = [System.IO.File]::ReadAllText($expectedOut, $utf8)
            $rawJson | Should -Not -Match "`r`n"

            $parsed = $rawJson | ConvertFrom-Json
            $parsed.schemaVersion | Should -Be '1.0.0'
            $parsed.product | Should -Be 'ArchiveLens'
            $parsed.version | Should -Be $script:CurrentVer
            $parsed.archivePath | Should -Be $zipPath
            $parsed.archiveFormat | Should -Be 'ZIP'
            $rawJson | Should -Match '"startTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
            $rawJson | Should -Match '"endTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'

            $parsed.summary.totalDiscovered | Should -Be 4
            $parsed.summary.included | Should -Be 2
            $parsed.summary.skipped | Should -Be 1
            $parsed.summary.excluded | Should -Be 1
            $parsed.summary.failed | Should -Be 0
            $parsed.summary.totalBytesScanned | Should -BeGreaterThan 0
            $parsed.summary.overallStatus | Should -Be 'COMPLETED SUCCESSFULLY'
            $parsed.summary.exitCode | Should -Be 0

            # Verify deterministic ordering and schema fields in inventory and files
            @($parsed.inventory).Count | Should -Be 4
            $parsed.inventory[0].relativePath | Should -Be '.git/config'
            $parsed.inventory[0].status | Should -Be 'Excluded'
            $parsed.inventory[1].relativePath | Should -Be 'a_folder/first.js'
            $parsed.inventory[1].status | Should -Be 'Text'
            $parsed.inventory[1].encoding | Should -Be 'UTF-8'
            $parsed.inventory[1].reason | Should -Be 'Included'
            $parsed.inventory[2].relativePath | Should -Be 'logo.png'
            $parsed.inventory[2].status | Should -Be 'Skipped'
            $parsed.inventory[3].relativePath | Should -Be 'z_folder/last.txt'

            @($parsed.files).Count | Should -Be 2
            $parsed.files[0].relativePath | Should -Be 'a_folder/first.js'
            $parsed.files[0].encoding | Should -Be 'UTF-8'
            $parsed.files[0].sizeBytes | Should -Be 22
            $parsed.files[0].content | Should -BeExactly "console.log('hello');`n"
            $parsed.files[1].relativePath | Should -Be 'z_folder/last.txt'
            $parsed.files[1].content | Should -BeExactly "Last file`n"
        }

        It 'Auto-detects JSON mode when -OutputPath ends with .json even if -AsJson is omitted' {
            $zipPath = Join-Path $script:WorkDir 'AutoJson.zip'
            $outPath = Join-Path $script:WorkDir 'CustomReport.JSON'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'readme.md'; Bytes = $utf8.GetBytes("# Auto JSON`n") }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -PassThru
            $res.ExitCode | Should -Be 0
            $res.OutputFormat | Should -Be 'JSON'
            $res.OutputPath | Should -Be $outPath

            $parsed = [System.IO.File]::ReadAllText($outPath, $utf8) | ConvertFrom-Json
            $parsed.schemaVersion | Should -Be '1.0.0'
            @($parsed.files).Count | Should -Be 1
            $parsed.files[0].content | Should -BeExactly "# Auto JSON`n"
        }

        It 'Strips compound .tar.gz extension to default to a .json file when -AsJson is specified' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_targz_json'
            $tarPath = Join-Path $script:WorkDir 'JsonBundle.tar'
            $tarGzPath = Join-Path $script:WorkDir 'JsonBundle.tar.gz'
            $expectedOut = Join-Path $script:WorkDir 'JsonBundle.json'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'app.txt'; Bytes = $utf8.GetBytes("From compound tar.gz`n") }
            )

            & $script:SevenZipExe a -ttar -bd -y -- $tarPath "$srcDir\*" | Out-Null
            & $script:SevenZipExe a -tgzip -bd -y -- $tarGzPath $tarPath | Out-Null

            $res = Convert-ArchiveToText -ArchivePath $tarGzPath -AsJson -PassThru
            $res.ExitCode | Should -Be 0
            $res.OutputFormat | Should -Be 'JSON'
            $res.OutputPath | Should -Be $expectedOut

            $parsed = [System.IO.File]::ReadAllText($expectedOut, $utf8) | ConvertFrom-Json
            $parsed.archiveFormat | Should -Be 'TAR.GZ'
            $parsed.files[0].content | Should -BeExactly "From compound tar.gz`n"
        }

        It 'Streams pure JSON to stdout without writing to disk via -Stdout and compatibility aliases (-OutputPath "-" and $null)' {
            $zipPath = Join-Path $script:WorkDir 'StdoutPipe.zip'
            $defaultJsonPath = Join-Path $script:WorkDir 'StdoutPipe.json'
            $defaultTxtPath = Join-Path $script:WorkDir 'StdoutPipe.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'src/app.py'; Bytes = $utf8.GetBytes("print(42)`n") }
            )

            # Primary UX: -AsJson -Stdout
            $switchOut = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -Stdout
            $LASTEXITCODE | Should -Be 0
            (Test-Path -LiteralPath $defaultJsonPath) | Should -BeFalse
            (Test-Path -LiteralPath $defaultTxtPath) | Should -BeFalse

            $parsedSwitch = $switchOut | ConvertFrom-Json
            $parsedSwitch.summary.included | Should -Be 1
            $parsedSwitch.files[0].relativePath | Should -Be 'src/app.py'
            $parsedSwitch.files[0].content | Should -BeExactly "print(42)`n"

            # Compatibility alias: -OutputPath '-'
            $dashOut = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -OutputPath '-'
            $LASTEXITCODE | Should -Be 0
            (Test-Path -LiteralPath $defaultJsonPath) | Should -BeFalse
            ($dashOut | ConvertFrom-Json).files[0].content | Should -BeExactly "print(42)`n"

            # Compatibility alias: -OutputPath $null
            $nullOut = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -OutputPath $null
            $LASTEXITCODE | Should -Be 0
            (Test-Path -LiteralPath $defaultJsonPath) | Should -BeFalse
            ($nullOut | ConvertFrom-Json).files[0].content | Should -BeExactly "print(42)`n"
        }

        It 'Streams full text reports to stdout without writing to disk via -Stdout and compatibility alias -OutputPath "-"' {
            $zipPath = Join-Path $script:WorkDir 'TextStdout.zip'
            $defaultTxtPath = Join-Path $script:WorkDir 'TextStdout.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'hello.txt'; Bytes = $utf8.GetBytes("Hello from text stdout`n") }
            )

            $textOut = Convert-ArchiveToText -ArchivePath $zipPath -Stdout
            $LASTEXITCODE | Should -Be 0
            (Test-Path -LiteralPath $defaultTxtPath) | Should -BeFalse
            $textOut | Should -Match 'Output Report Path : \(stdout\)'
            $textOut | Should -Match 'SECTION D: READABLE FILE CONTENTS'
            $textOut | Should -Match 'Hello from text stdout'

            $dashTextOut = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath '-'
            $LASTEXITCODE | Should -Be 0
            (Test-Path -LiteralPath $defaultTxtPath) | Should -BeFalse
            $dashTextOut | Should -Match 'Hello from text stdout'
        }

        It 'Streams pipeable text inventory to stdout when -ListOnly -Stdout is used without writing to disk' {
            $zipPath = Join-Path $script:WorkDir 'ListOnlyTextStdout.zip'
            $defaultTxtPath = Join-Path $script:WorkDir 'ListOnlyTextStdout.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'readme.md'; Bytes = $utf8.GetBytes("# Hello`n") },
                @{ Path = 'photo.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47) }
            )

            $listTextOut = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -Stdout
            $LASTEXITCODE | Should -Be 0
            (Test-Path -LiteralPath $defaultTxtPath) | Should -BeFalse
            $listTextOut | Should -Match 'Output Report Path : \(stdout\)'
            $listTextOut | Should -Match 'SECTION B: COMPLETE FILE INVENTORY'
            $listTextOut | Should -Match 'photo\.png'
            $listTextOut | Should -Not -Match 'SECTION D: READABLE FILE CONTENTS'
        }

        It 'Composes -ListOnly -AsJson cleanly: omits "files", streams to stdout by default, supports -DeepScan, and saves with -SaveReport' {
            $zipPath = Join-Path $script:WorkDir 'ListOnlyJson.zip'
            $defaultJsonPath = Join-Path $script:WorkDir 'ListOnlyJson.json'
            $customJsonPath = Join-Path $script:WorkDir 'AutoListOnly.json'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'notes.txt'; Bytes = $utf8.GetBytes("hello`n") },
                @{ Path = 'disguised.txt'; Bytes = [byte[]]@(0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x00, 0x01, 0x02) },
                @{ Path = 'image.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47) }
            )

            # 1. Default -ListOnly -AsJson emits JSON without "files" to stdout and writes nothing to disk
            $fastJson = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -AsJson
            $LASTEXITCODE | Should -Be 0
            (Test-Path -LiteralPath $defaultJsonPath) | Should -BeFalse

            $parsedFast = $fastJson | ConvertFrom-Json
            ($null -eq $parsedFast.PSObject.Properties['files']) | Should -BeTrue
            @($parsedFast.inventory).Count | Should -Be 3
            $parsedFast.summary.totalDiscovered | Should -Be 3
            $parsedFast.summary.included | Should -Be 2
            $parsedFast.summary.skipped | Should -Be 1

            # 2. -ListOnly -DeepScan -AsJson detects disguised binary and still omits "files"
            $deepJson = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -DeepScan -AsJson
            $parsedDeep = $deepJson | ConvertFrom-Json
            ($null -eq $parsedDeep.PSObject.Properties['files']) | Should -BeTrue
            $parsedDeep.summary.included | Should -Be 1
            $parsedDeep.summary.skipped | Should -Be 2
            ($parsedDeep.inventory | Where-Object { $_.relativePath -eq 'disguised.txt' }).status | Should -Be 'Skipped'

            # 3. -ListOnly -AsJson -SaveReport writes <BaseName>.json omitting "files"
            $savedRes = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -AsJson -SaveReport -PassThru
            $savedRes.ExitCode | Should -Be 0
            $savedRes.OutputFormat | Should -Be 'JSON'
            $savedRes.OutputPath | Should -Be $defaultJsonPath
            (Test-Path -LiteralPath $defaultJsonPath) | Should -BeTrue

            $parsedSaved = [System.IO.File]::ReadAllText($defaultJsonPath, $utf8) | ConvertFrom-Json
            ($null -eq $parsedSaved.PSObject.Properties['files']) | Should -BeTrue
            @($parsedSaved.inventory).Count | Should -Be 3

            # 4. -ListOnly -SaveReport with .json OutputPath auto-detects JSON mode and omits "files"
            $autoSavedRes = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $customJsonPath -ListOnly -SaveReport -PassThru
            $autoSavedRes.OutputFormat | Should -Be 'JSON'
            $parsedAuto = [System.IO.File]::ReadAllText($customJsonPath, $utf8) | ConvertFrom-Json
            ($null -eq $parsedAuto.PSObject.Properties['files']) | Should -BeTrue
        }

        It 'Preserves Persian, Arabic, CJK, backslashes, quotes, and control characters accurately across JSON round-trip' {
            $zipPath = Join-Path $script:WorkDir 'JsonUnicode.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            $persianContent = "سلام دنیا! مسیر ویندوز: C:\Users\Test\file.txt`n"
            $arabicContent = "مرحبا بالعالم! `"اقتباس`" و \مسار\`n"
            $cjkAndEscapes = "中文 / 日本語テスト`t`"quoted`"\path\" + [char]27 + "[32mOK" + [char]27 + "[0m`n"

            $persianBytes = $utf8.GetBytes($persianContent)
            $arabicBomBytes = [byte[]]@(0xEF, 0xBB, 0xBF) + $utf8.GetBytes($arabicContent)
            $cjkBytes = $utf8.GetBytes($cjkAndEscapes)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '01_persian.txt'; Bytes = $persianBytes },
                @{ Path = '02_arabic.txt'; Bytes = $arabicBomBytes },
                @{ Path = '03_cjk_special.txt'; Bytes = $cjkBytes }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -PassThru
            $res.ExitCode | Should -Be 0

            $parsed = [System.IO.File]::ReadAllText($res.OutputPath, $utf8) | ConvertFrom-Json
            @($parsed.files).Count | Should -Be 3
            $parsed.files[0].content | Should -BeExactly $persianContent
            $parsed.files[1].content | Should -BeExactly $arabicContent
            $parsed.files[1].encoding | Should -Be 'UTF-8 (BOM)'
            $parsed.files[2].content | Should -BeExactly $cjkAndEscapes
        }

        It 'Serializes empty (0-file) and single-file archives with genuine JSON arrays for inventory and files' {
            $emptyZip = Join-Path $script:WorkDir 'EmptyJson.zip'
            $singleZip = Join-Path $script:WorkDir 'SingleJson.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $emptyZip -Entries @()
            New-TestZipFromHashtables -ZipPath $singleZip -Entries @(
                @{ Path = 'only.txt'; Bytes = $utf8.GetBytes("single item`n") }
            )

            $emptyJson = Convert-ArchiveToText -ArchivePath $emptyZip -AsJson -Stdout
            $emptyJson | Should -Match '"inventory"\s*:\s*\[\s*\]'
            $emptyJson | Should -Match '"files"\s*:\s*\[\s*\]'
            $parsedEmpty = $emptyJson | ConvertFrom-Json
            $parsedEmpty.summary.totalDiscovered | Should -Be 0
            @($parsedEmpty.inventory).Count | Should -Be 0
            @($parsedEmpty.files).Count | Should -Be 0

            $singleJson = Convert-ArchiveToText -ArchivePath $singleZip -AsJson -Stdout
            $singleJson | Should -Match '"inventory"\s*:\s*\['
            $singleJson | Should -Match '"files"\s*:\s*\['
            $parsedSingle = $singleJson | ConvertFrom-Json
            @($parsedSingle.inventory).Count | Should -Be 1
            @($parsedSingle.files).Count | Should -Be 1
            $parsedSingle.files[0].relativePath | Should -Be 'only.txt'
        }

        It 'Reports partial success (exitCode 2) in JSON summary and $LASTEXITCODE when file decoding fails' {
            $zipPath = Join-Path $script:WorkDir 'JsonPartial.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $badUtf8 = [byte[]]@(0x41, 0x42, 0xC0, 0xAF, 0xFE, 0xFF, 0x43)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'good.txt'; Bytes = $utf8.GetBytes("valid text`n") },
                @{ Path = 'broken.txt'; Bytes = $badUtf8 }
            )

            # File mode
            $res = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -FallbackEncodingCodePage 0 -PassThru
            $res.ExitCode | Should -Be 2
            $LASTEXITCODE | Should -Be 2
            $parsedFile = [System.IO.File]::ReadAllText($res.OutputPath, $utf8) | ConvertFrom-Json
            $parsedFile.summary.included | Should -Be 1
            $parsedFile.summary.failed | Should -Be 1
            $parsedFile.summary.exitCode | Should -Be 2
            $parsedFile.summary.overallStatus | Should -Be 'COMPLETED WITH FILE ERRORS (PARTIAL SUCCESS)'
            ($parsedFile.inventory | Where-Object { $_.relativePath -eq 'broken.txt' }).status | Should -Be 'Failed'
            @($parsedFile.files).Count | Should -Be 1
            $parsedFile.files[0].relativePath | Should -Be 'good.txt'

            # Stdout piping mode
            $stdoutJson = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -Stdout -FallbackEncodingCodePage 0
            $LASTEXITCODE | Should -Be 2
            $parsedStdout = $stdoutJson | ConvertFrom-Json
            $parsedStdout.summary.exitCode | Should -Be 2
            $parsedStdout.summary.failed | Should -Be 1
        }

        It 'Enforces overwrite protection (-Force) for .json files and rejects conflicting stdout parameter combinations' {
            $zipPath = Join-Path $script:WorkDir 'JsonGuards.zip'
            $jsonPath = Join-Path $script:WorkDir 'JsonGuards.json'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'a.txt'; Bytes = $utf8.GetBytes("data`n") }
            )
            [System.IO.File]::WriteAllText($jsonPath, '{"protected":true}', $utf8)

            { Convert-ArchiveToText -ArchivePath $zipPath -AsJson -ErrorAction Stop } | Should -Throw '*already exists*'
            [System.IO.File]::ReadAllText($jsonPath, $utf8) | Should -Be '{"protected":true}'

            $forced = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -Force -PassThru
            $forced.ExitCode | Should -Be 0
            ([System.IO.File]::ReadAllText($jsonPath, $utf8) | ConvertFrom-Json).product | Should -Be 'ArchiveLens'

            { Convert-ArchiveToText -ArchivePath $zipPath -Stdout -OutputPath $jsonPath -ErrorAction Stop } | Should -Throw '*Cannot combine -Stdout*'
            { Convert-ArchiveToText -ArchivePath $zipPath -Stdout -PassThru -ErrorAction Stop } | Should -Throw '*Cannot combine -PassThru*'
            { Convert-ArchiveToText -ArchivePath $zipPath -AsJson -Stdout -PassThru -ErrorAction Stop } | Should -Throw '*Cannot combine -PassThru*'
            { Convert-ArchiveToText -ArchivePath $zipPath -Stdout -SaveReport -ErrorAction Stop } | Should -Throw '*Cannot combine -SaveReport*'
            { Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -AsJson -PassThru -ErrorAction Stop } | Should -Throw '*Cannot combine -PassThru*'
        }

        It 'Streams pure UTF-8 JSON and text to stdout with accurate exit codes (0 and 2) and zero banner pollution via ArchiveToText.ps1' {
            $okZip = Join-Path $script:WorkDir 'CliJsonOk.zip'
            $partialZip = Join-Path $script:WorkDir 'CliJsonPartial.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $persianText = "سلام از خروجی استاندارد!`n"

            New-TestZipFromHashtables -ZipPath $okZip -Entries @(
                @{ Path = 'persian.txt'; Bytes = $utf8.GetBytes($persianText) }
            )
            New-TestZipFromHashtables -ZipPath $partialZip -Entries @(
                @{ Path = 'broken.txt'; Bytes = [byte[]]@(0x41, 0xC0, 0xAF, 0xFE, 0xFF) }
            )

            $pwshExe = (Get-Process -Id $PID).Path

            function Invoke-CliCaptured
            {
                param([string]$ArgumentLine)
                $psi = [System.Diagnostics.ProcessStartInfo]::new()
                $psi.FileName = $pwshExe
                $psi.Arguments = $ArgumentLine
                $psi.RedirectStandardOutput = $true
                $psi.RedirectStandardError = $true
                $psi.StandardOutputEncoding = $utf8
                $psi.StandardErrorEncoding = $utf8
                $psi.UseShellExecute = $false
                $psi.CreateNoWindow = $true

                $proc = [System.Diagnostics.Process]::Start($psi)
                try
                {
                    $outTask = $proc.StandardOutput.ReadToEndAsync()
                    $errTask = $proc.StandardError.ReadToEndAsync()
                    $proc.WaitForExit()
                    return [PSCustomObject]@{
                        ExitCode = $proc.ExitCode
                        StdOut   = $outTask.GetAwaiter().GetResult()
                        StdErr   = $errTask.GetAwaiter().GetResult()
                    }
                }
                finally
                {
                    $proc.Dispose()
                }
            }

            # Run 1: Full JSON to stdout via -Stdout with Persian UTF-8 round-trip (ExitCode 0)
            $runOk = Invoke-CliCaptured "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$script:CliScriptPath`" `"$okZip`" -AsJson -Stdout"
            $runOk.ExitCode | Should -Be 0
            $runOk.StdErr | Should -BeNullOrEmpty
            $parsedOk = $runOk.StdOut | ConvertFrom-Json
            $parsedOk.product | Should -Be 'ArchiveLens'
            $parsedOk.files[0].content | Should -BeExactly $persianText

            # Run 2: Full Text to stdout via -Stdout with zero banner pollution (ExitCode 0)
            $runText = Invoke-CliCaptured "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$script:CliScriptPath`" `"$okZip`" -Stdout"
            $runText.ExitCode | Should -Be 0
            $runText.StdErr | Should -BeNullOrEmpty
            $runText.StdOut | Should -Match 'Output Report Path : \(stdout\)'
            $runText.StdOut | Should -Match 'سلام از خروجی استاندارد!'
            $runText.StdOut | Should -Not -Match 'Summary Counts: Discovered='

            # Run 3: -ListOnly -AsJson to stdout omits "files" (ExitCode 0)
            $runList = Invoke-CliCaptured "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$script:CliScriptPath`" `"$okZip`" -ListOnly -AsJson"
            $runList.ExitCode | Should -Be 0
            $runList.StdErr | Should -BeNullOrEmpty
            $parsedList = $runList.StdOut | ConvertFrom-Json
            ($null -eq $parsedList.PSObject.Properties['files']) | Should -BeTrue
            @($parsedList.inventory).Count | Should -Be 1

            # Run 4: Partial success to stdout via -Stdout propagates ExitCode 2 cleanly
            $runPartial = Invoke-CliCaptured "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$script:CliScriptPath`" `"$partialZip`" -AsJson -Stdout -FallbackEncodingCodePage 0"
            $runPartial.ExitCode | Should -Be 2
            $parsedPartial = $runPartial.StdOut | ConvertFrom-Json
            $parsedPartial.summary.exitCode | Should -Be 2
            $parsedPartial.summary.failed | Should -Be 1
        }

        It 'Preserves default .txt fallback for -OutputPath $null/"" in text mode and warns cleanly on -ListOnly -OutputPath without -SaveReport' {
            $zipPath = Join-Path $script:WorkDir 'EdgeCompat.zip'
            $expectedTxt = Join-Path $script:WorkDir 'EdgeCompat.txt'
            $ignoredJson = Join-Path $script:WorkDir 'IgnoredListOnly.json'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'sample.txt'; Bytes = $utf8.GetBytes("compat check`n") }
            )

            # 1. Text mode with explicit $null or empty OutputPath must fall back to <BaseName>.txt (not stdout)
            $resNull = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $null -PassThru
            $resNull.ExitCode | Should -Be 0
            $resNull.OutputFormat | Should -Be 'Text'
            $resNull.OutputPath | Should -Be $expectedTxt
            (Test-Path -LiteralPath $expectedTxt) | Should -BeTrue

            $resEmpty = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath '' -Force -PassThru
            $resEmpty.ExitCode | Should -Be 0
            $resEmpty.OutputPath | Should -Be $expectedTxt

            # 2. -ListOnly with a file OutputPath and no -SaveReport emits a warning and writes no file
            $warnOut = $null
            $jsonOut = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -OutputPath $ignoredJson -WarningVariable warnOut -WarningAction SilentlyContinue
            (Test-Path -LiteralPath $ignoredJson) | Should -BeFalse
            ($warnOut -join ' ') | Should -Match '-SaveReport'
            ($jsonOut | ConvertFrom-Json).summary.totalDiscovered | Should -Be 1

            # 3. ArchiveToText.ps1 routes that warning to stderr so piped stdout JSON stays uncorrupted
            $pwshExe = (Get-Process -Id $PID).Path
            $psi = [System.Diagnostics.ProcessStartInfo]::new()
            $psi.FileName = $pwshExe
            $psi.Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$script:CliScriptPath`" `"$zipPath`" -ListOnly -OutputPath `"$ignoredJson`""
            $psi.RedirectStandardOutput = $true
            $psi.RedirectStandardError = $true
            $psi.StandardOutputEncoding = $utf8
            $psi.StandardErrorEncoding = $utf8
            $psi.UseShellExecute = $false
            $psi.CreateNoWindow = $true

            $proc = [System.Diagnostics.Process]::Start($psi)
            try
            {
                $stdOut = $proc.StandardOutput.ReadToEndAsync().GetAwaiter().GetResult()
                $stdErr = $proc.StandardError.ReadToEndAsync().GetAwaiter().GetResult()
                $proc.WaitForExit()
                $proc.ExitCode | Should -Be 0
                $stdErr | Should -Match 'WARNING:.*-SaveReport'
                ($stdOut | ConvertFrom-Json).summary.totalDiscovered | Should -Be 1
            }
            finally
            {
                $proc.Dispose()
            }
        }
    }

    Context 'CLI Script and CMD Wrapper Exit Code Verification' {
        It 'Returns ExitCode 0 on success and ExitCode 1 on fatal error via ArchiveToText.ps1' {
            $zipPath = Join-Path $script:WorkDir 'CliSuccess.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'hello.txt'; Bytes = $utf8.GetBytes("CLI test`n") }
            )

            $pwshExe = (Get-Process -Id $PID).Path

            # Run 1: Should Succeed
            $args1 = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script:CliScriptPath`"", "`"$zipPath`"")
            $p1 = Start-Process -FilePath $pwshExe -ArgumentList $args1 -Wait -NoNewWindow -PassThru
            $p1.ExitCode | Should -Be 0

            # Run 2: Should Fail (file already exists, no -Force)
            $args2 = @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$script:CliScriptPath`"", "`"$zipPath`"")
            $p2 = Start-Process -FilePath $pwshExe -ArgumentList $args2 -Wait -NoNewWindow -PassThru
            $p2.ExitCode | Should -Be 1
        }
    }

    Context 'Installer Side-by-Side Versioning and Uninstallation (Install.ps1)' {
        BeforeEach {
            $script:MockModRootPS7 = Join-Path $script:WorkDir 'MockModules\PowerShell\Modules\ArchiveLens'
            $script:MockModRootPS5 = Join-Path $script:WorkDir 'MockModules\WindowsPowerShell\Modules\ArchiveLens'
            $script:MockModuleRoots = @($script:MockModRootPS7, $script:MockModRootPS5)
            $script:MockCliRoot = Join-Path $script:WorkDir 'MockPrograms\ArchiveLens'
            $script:MockCliBin = Join-Path $script:MockCliRoot 'bin'

            function New-MockInstalledVersion
            {
                param(
                    [Parameter(Mandatory = $true)]
                    [string]$VersionString,

                    [Parameter()]
                    [ValidateSet('Flat', 'Modular')]
                    [string]$Layout = 'Flat'
                )
                foreach ($root in $script:MockModuleRoots)
                {
                    $verDir = Join-Path -Path $root -ChildPath $VersionString
                    [void][System.IO.Directory]::CreateDirectory($verDir)
                    $psd1Content = "@{`n    RootModule = 'ArchiveLens.psm1'`n    ModuleVersion = '$VersionString'`n}`n"
                    [System.IO.File]::WriteAllText((Join-Path $verDir 'ArchiveLens.psd1'), $psd1Content)
                    foreach ($f in @('ArchiveLens.psm1', 'ArchiveToText.ps1', 'ArchiveToText.cmd', 'README.md', 'LICENSE.txt'))
                    {
                        Copy-Item -LiteralPath (Join-Path $script:RepoRoot $f) -Destination (Join-Path $verDir $f) -Force
                    }
                    if ($Layout -eq 'Modular')
                    {
                        foreach ($dirName in @('Public', 'Private'))
                        {
                            Copy-Item -LiteralPath (Join-Path $script:RepoRoot $dirName) -Destination (Join-Path $verDir $dirName) -Recurse -Force
                        }
                    }
                }
            }
        }

        It 'Default Install: installs the current version into its directory without touching existing version folders' {
            New-MockInstalledVersion -VersionString '0.1.0'
            New-MockInstalledVersion -VersionString '0.2.0'
            New-MockInstalledVersion -VersionString '1.0.0'

            & $script:InstallScriptPath -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            foreach ($root in $script:MockModuleRoots)
            {
                (Test-Path -LiteralPath (Join-Path $root '0.1.0\ArchiveLens.psd1')) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $root '0.2.0\ArchiveLens.psd1')) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $root "$script:CurrentVer\ArchiveLens.psd1")) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $root '1.0.0\ArchiveLens.psd1')) | Should -BeTrue
            }
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'ArchiveToText.cmd')) | Should -BeTrue
        }

        It '-CleanInstall: installs the current version and deletes all other older and newer version folders' {
            New-MockInstalledVersion -VersionString '0.1.0'
            New-MockInstalledVersion -VersionString '0.2.0'
            New-MockInstalledVersion -VersionString '1.0.0'

            & $script:InstallScriptPath -CleanInstall -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            foreach ($root in $script:MockModuleRoots)
            {
                (Test-Path -LiteralPath (Join-Path $root '0.1.0')) | Should -BeFalse
                (Test-Path -LiteralPath (Join-Path $root '0.2.0')) | Should -BeFalse
                (Test-Path -LiteralPath (Join-Path $root '1.0.0')) | Should -BeFalse
                (Test-Path -LiteralPath (Join-Path $root "$script:CurrentVer\ArchiveLens.psd1")) | Should -BeTrue
            }
        }

        It '-RemoveOlderVersions: installs the current version, deletes older versions (0.1.0, 0.2.0), and preserves newer versions (1.0.0)' {
            New-MockInstalledVersion -VersionString '0.1.0'
            New-MockInstalledVersion -VersionString '0.2.0'
            New-MockInstalledVersion -VersionString '1.0.0'

            & $script:InstallScriptPath -RemoveOlderVersions -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            foreach ($root in $script:MockModuleRoots)
            {
                (Test-Path -LiteralPath (Join-Path $root '0.1.0')) | Should -BeFalse
                (Test-Path -LiteralPath (Join-Path $root '0.2.0')) | Should -BeFalse
                (Test-Path -LiteralPath (Join-Path $root "$script:CurrentVer\ArchiveLens.psd1")) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $root '1.0.0\ArchiveLens.psd1')) | Should -BeTrue
            }
        }

        It '-Uninstall -TargetVersion: accepts v/V prefix and deletes only the exact version while keeping CLI when versions remain' {
            & $script:InstallScriptPath -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath
            New-MockInstalledVersion -VersionString '0.1.0'
            New-MockInstalledVersion -VersionString '0.2.0'

            & $script:InstallScriptPath -Uninstall -TargetVersion 'v0.2.0' -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            foreach ($root in $script:MockModuleRoots)
            {
                (Test-Path -LiteralPath (Join-Path $root '0.1.0')) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $root '0.2.0')) | Should -BeFalse
                (Test-Path -LiteralPath (Join-Path $root $script:CurrentVer)) | Should -BeTrue
            }
            (Test-Path -LiteralPath $script:MockCliRoot) | Should -BeTrue
        }

        It '-Uninstall -RemoveOlderThan: compares via [System.Version] (e.g. 0.2.0 < 0.10.0) and strips leading V' {
            & $script:InstallScriptPath -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath
            New-MockInstalledVersion -VersionString '0.1.0'
            New-MockInstalledVersion -VersionString '0.2.0'
            New-MockInstalledVersion -VersionString '0.10.0'

            & $script:InstallScriptPath -Uninstall -RemoveOlderThan "V$script:CurrentVer" -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            foreach ($root in $script:MockModuleRoots)
            {
                (Test-Path -LiteralPath (Join-Path $root '0.1.0')) | Should -BeFalse
                (Test-Path -LiteralPath (Join-Path $root '0.2.0')) | Should -BeFalse
                (Test-Path -LiteralPath (Join-Path $root $script:CurrentVer)) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $root '0.10.0')) | Should -BeTrue
            }
            (Test-Path -LiteralPath $script:MockCliRoot) | Should -BeTrue
        }

        It '-Uninstall -RemoveOlderThanOrEqualTo: deletes versions <= target and automatically removes CLI root when zero versions remain' {
            & $script:InstallScriptPath -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath
            New-MockInstalledVersion -VersionString '0.1.0'
            New-MockInstalledVersion -VersionString '0.2.0'

            # First remove <= 0.2.0 (current version still remains)
            & $script:InstallScriptPath -Uninstall -RemoveOlderThanOrEqualTo 'v0.2.0' -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            foreach ($root in $script:MockModuleRoots)
            {
                (Test-Path -LiteralPath (Join-Path $root '0.1.0')) | Should -BeFalse
                (Test-Path -LiteralPath (Join-Path $root '0.2.0')) | Should -BeFalse
                (Test-Path -LiteralPath (Join-Path $root $script:CurrentVer)) | Should -BeTrue
            }
            (Test-Path -LiteralPath $script:MockCliRoot) | Should -BeTrue

            # Now remove target current version -> zero versions remain -> CLI root must be automatically removed
            & $script:InstallScriptPath -Uninstall -TargetVersion $script:CurrentVer -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            foreach ($root in $script:MockModuleRoots)
            {
                (Test-Path -LiteralPath $root) | Should -BeFalse
            }
            (Test-Path -LiteralPath $script:MockCliRoot) | Should -BeFalse
        }

        It 'Default -Uninstall: removes all module roots and shared CLI directory immediately' {
            & $script:InstallScriptPath -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath
            New-MockInstalledVersion -VersionString '0.1.0'

            & $script:InstallScriptPath -Uninstall -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            foreach ($root in $script:MockModuleRoots)
            {
                (Test-Path -LiteralPath $root) | Should -BeFalse
            }
            (Test-Path -LiteralPath $script:MockCliRoot) | Should -BeFalse
        }

        It 'Throws an ArgumentException when an invalid version string is passed' {
            {
                & $script:InstallScriptPath -Uninstall -TargetVersion 'vNotAVersion' -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath
            } | Should -Throw '*Invalid semantic version*'
        }

        It 'Built-in Uninstall-ArchiveLens cmdlet supports targeted pruning and full teardown without external scripts' {
            & $script:InstallScriptPath -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath
            New-MockInstalledVersion -VersionString '0.1.0'
            New-MockInstalledVersion -VersionString '0.2.0'

            # 1. Remove older than 0.2.0 (deletes 0.1.0, keeps 0.2.0 and current)
            Uninstall-ArchiveLens -RemoveOlderThan 'v0.2.0' -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath -KeepLoadedSession -Confirm:$false

            foreach ($root in $script:MockModuleRoots)
            {
                (Test-Path -LiteralPath (Join-Path $root '0.1.0')) | Should -BeFalse
                (Test-Path -LiteralPath (Join-Path $root '0.2.0')) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $root $script:CurrentVer)) | Should -BeTrue
            }
            (Test-Path -LiteralPath $script:MockCliRoot) | Should -BeTrue

            # 2. Remove <= current version (deletes remaining 0.2.0 and current -> zero versions remain -> auto-cleans CLI root)
            Uninstall-ArchiveLens -RemoveOlderThanOrEqualTo "V$script:CurrentVer" -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath -KeepLoadedSession -Confirm:$false

            foreach ($root in $script:MockModuleRoots)
            {
                (Test-Path -LiteralPath $root) | Should -BeFalse
            }
            (Test-Path -LiteralPath $script:MockCliRoot) | Should -BeFalse
        }

        It 'Copies Public and Private directories to both module roots and bin, and executes the installed CLI launcher cleanly' {
            & $script:InstallScriptPath -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            foreach ($root in $script:MockModuleRoots)
            {
                $verDir = Join-Path -Path $root -ChildPath $script:CurrentVer
                (Test-Path -LiteralPath (Join-Path $verDir 'Public\Convert-ArchiveToText.ps1')) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $verDir 'Private\FileClassification.ps1')) | Should -BeTrue
            }

            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Public\Convert-ArchiveToText.ps1')) | Should -BeTrue
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Private\FileClassification.ps1')) | Should -BeTrue

            $zipPath = Join-Path $script:WorkDir 'InstalledCliSmoke.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'hello.txt'; Bytes = $utf8.GetBytes("from installed bin`n") }
            )

            $installedCli = Join-Path $script:MockCliBin 'ArchiveToText.ps1'
            $pwshExe = (Get-Process -Id $PID).Path
            $proc = Start-Process -FilePath $pwshExe -ArgumentList @('-NoLogo', '-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$installedCli`"", "`"$zipPath`"", '-AsJson') -Wait -NoNewWindow -PassThru
            $proc.ExitCode | Should -Be 0

            $outJson = Join-Path $script:WorkDir 'InstalledCliSmoke.json'
            (Test-Path -LiteralPath $outJson) | Should -BeTrue
            $parsed = [System.IO.File]::ReadAllText($outJson, $utf8) | ConvertFrom-Json
            $parsed.version | Should -Be $script:CurrentVer
            $parsed.files[0].content | Should -BeExactly "from installed bin`n"
        }

        It 'Synchronizes bin cleanly when downgrading to a legacy flat version and when syncing to a modular version via Install.ps1 -Uninstall' {
            # 1. Install modular current version alongside a legacy flat 0.4.0
            & $script:InstallScriptPath -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath
            New-MockInstalledVersion -VersionString '0.4.0' -Layout 'Flat'

            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Public')) | Should -BeTrue
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Private')) | Should -BeTrue

            # 2. Remove current modular version -> bin must downgrade to flat 0.4.0 with no stale Public/Private folders
            & $script:InstallScriptPath -Uninstall -TargetVersion $script:CurrentVer -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            $cliManifest = Import-PowerShellDataFile -Path (Join-Path $script:MockCliBin 'ArchiveLens.psd1')
            $cliManifest['ModuleVersion'] | Should -Be '0.4.0'
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Public')) | Should -BeFalse
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Private')) | Should -BeFalse

            # 3. Add a modular 1.0.0 and flat 2.0.0, then remove 2.0.0 -> bin must sync to modular 1.0.0 with Public and Private restored
            New-MockInstalledVersion -VersionString '1.0.0' -Layout 'Modular'
            New-MockInstalledVersion -VersionString '2.0.0' -Layout 'Flat'
            & $script:InstallScriptPath -Uninstall -TargetVersion '2.0.0' -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            $cliManifestAfter = Import-PowerShellDataFile -Path (Join-Path $script:MockCliBin 'ArchiveLens.psd1')
            $cliManifestAfter['ModuleVersion'] | Should -Be '1.0.0'
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Public\Convert-ArchiveToText.ps1')) | Should -BeTrue
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Private\LifecycleHelpers.ps1')) | Should -BeTrue
        }

        It 'Synchronizes bin cleanly across mixed flat and modular versions via Uninstall-ArchiveLens' {
            # 1. Install modular current version alongside legacy flat 0.5.0
            & $script:InstallScriptPath -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath
            New-MockInstalledVersion -VersionString '0.5.0' -Layout 'Flat'

            # 2. Downgrade to legacy flat 0.5.0 via Uninstall-ArchiveLens -> stale Public/Private folders must be removed from bin
            Uninstall-ArchiveLens -TargetVersion $script:CurrentVer -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath -KeepLoadedSession -Confirm:$false

            $cliManifest = Import-PowerShellDataFile -Path (Join-Path $script:MockCliBin 'ArchiveLens.psd1')
            $cliManifest['ModuleVersion'] | Should -Be '0.5.0'
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Public')) | Should -BeFalse
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Private')) | Should -BeFalse

            # 3. Add modular 0.9.0 and flat 1.0.0, then remove 1.0.0 -> bin must restore modular Public/Private from 0.9.0
            New-MockInstalledVersion -VersionString '0.9.0' -Layout 'Modular'
            New-MockInstalledVersion -VersionString '1.0.0' -Layout 'Flat'
            Uninstall-ArchiveLens -TargetVersion '1.0.0' -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath -KeepLoadedSession -Confirm:$false

            $cliManifestAfter = Import-PowerShellDataFile -Path (Join-Path $script:MockCliBin 'ArchiveLens.psd1')
            $cliManifestAfter['ModuleVersion'] | Should -Be '0.9.0'
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Public\Convert-ArchiveToText.ps1')) | Should -BeTrue
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'Private\ReportWriters.ps1')) | Should -BeTrue
        }
    }
}