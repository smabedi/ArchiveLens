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
                'ConvertTo-ArchiveRelativePath',
                'Get-ArchiveFormatInfo',
                'Expand-ZipArchiveSafely',
                'Read-ZipEntryBytesBounded',
                'Invoke-SevenZipSinglePass',
                'Read-AndClassifyFile',
                'ConvertTo-ArchiveLensJsonReport',
                'Copy-ArchiveLensPackageToDirectory',
                'Initialize-ArchiveLensTokenEstimator',
                'Measure-ArchiveLensTokenCount',
                'Measure-ArchiveLensSizeBasedTokenCount',
                'Initialize-ArchiveLensIgnoreMatcher',
                'ConvertFrom-ArchiveLensIgnoreContent',
                'New-ArchiveLensIgnoreRuleSet',
                'Test-ArchiveLensIgnoreMatch',
                'ConvertTo-ArchiveLensSecureString',
                'Invoke-WithUnprotectedSecret',
                'Resolve-ArchiveLensSecret',
                'Clear-ArchiveLensSecretHandle',
                'Test-ArchiveLensInteractiveAllowed',
                'Read-ArchiveLensSecretInteractive',
                'Remove-ArchiveLensSensitiveText',
                'Test-ZipArchiveEncrypted',
                'Format-SevenZipWin32Argument',
                'Test-SevenZipEncryptionErrorText',
                'New-ArchiveLensCryptoException',
                'Invoke-SevenZipProcess',
                'Get-GitHubDefaultOutputPath',
                'Remove-ArchiveSingleRootPrefix',
                'Test-GitHubRepositoryUrl',
                'ConvertFrom-GitHubRepositoryUrl',
                'Get-GitHubCliToken',
                'Resolve-GitHubAccessToken',
                'Test-GitHubDownloadHostAllowed',
                'New-GitHubDownloadException',
                'Invoke-GitHubZipballHttpDownload',
                'Get-GitHubRepositoryZipball',
                'Get-RemoteRepoDefaultOutputPath',
                'Get-DirectoryDefaultOutputPath',
                'Get-DirectoryEntriesSafely',
                'Test-GitLabRepositoryUrl',
                'ConvertFrom-GitLabRepositoryUrl',
                'Get-GitLabCliToken',
                'Resolve-GitLabAccessToken',
                'Test-GitLabDownloadHostAllowed',
                'Test-GitLabLoginRedirectUri',
                'New-GitLabDownloadException',
                'Invoke-GitLabZipballHttpDownload',
                'Get-GitLabRepositoryZipball'
            )
            foreach ($helperName in $privateHelpers)
            {
                (Get-Command -Name $helperName -ErrorAction SilentlyContinue) | Should -BeNullOrEmpty
            }
        }
    }

    Context 'Basic ZIP Behavior and Output Path Resolution' {
        It 'Extracts a ZIP with nested directories, preserves deterministic order, and defaults output to the archive base name with a .txt extension' {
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

    Context 'Security and Edge-Case Hardening' {
        It 'Enforces cumulative -MaxTotalSizeMB across multiple ZIP entries with spoofed zero-length Central Directory headers' {
            $zipPath = Join-Path $script:WorkDir 'SpoofedMultiEntry.zip'
            $outPath = Join-Path $script:WorkDir 'SpoofedMultiEntry.txt'
            $chunkBytes = [System.Text.Encoding]::ASCII.GetBytes(('A' * 700000))

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'part1.txt'; Bytes = $chunkBytes },
                @{ Path = 'part2.txt'; Bytes = $chunkBytes }
            )

            # Zero out the Central Directory Uncompressed Size (offset +24..+27) for every entry
            $zipBytes = [System.IO.File]::ReadAllBytes($zipPath)
            $eocdPos = -1
            for ($i = $zipBytes.Length - 22; $i -ge 0; $i--)
            {
                if ($zipBytes[$i] -eq 0x50 -and $zipBytes[$i + 1] -eq 0x4B -and $zipBytes[$i + 2] -eq 0x05 -and $zipBytes[$i + 3] -eq 0x06)
                {
                    $eocdPos = $i
                    break
                }
            }
            $eocdPos | Should -BeGreaterOrEqual 0

            $cdSize = [BitConverter]::ToInt32($zipBytes, $eocdPos + 12)
            $cdOffset = [BitConverter]::ToInt32($zipBytes, $eocdPos + 16)
            $pos = $cdOffset
            $patchedEntries = 0

            while (($pos + 46) -le ($cdOffset + $cdSize))
            {
                if ($zipBytes[$pos] -eq 0x50 -and $zipBytes[$pos + 1] -eq 0x4B -and $zipBytes[$pos + 2] -eq 0x01 -and $zipBytes[$pos + 3] -eq 0x02)
                {
                    $zipBytes[$pos + 24] = 0
                    $zipBytes[$pos + 25] = 0
                    $zipBytes[$pos + 26] = 0
                    $zipBytes[$pos + 27] = 0
                    $nameLen = [int][BitConverter]::ToUInt16($zipBytes, $pos + 28)
                    $extraLen = [int][BitConverter]::ToUInt16($zipBytes, $pos + 30)
                    $commentLen = [int][BitConverter]::ToUInt16($zipBytes, $pos + 32)
                    $pos += 46 + $nameLen + $extraLen + $commentLen
                    $patchedEntries++
                }
                else
                {
                    break
                }
            }

            $patchedEntries | Should -Be 2
            [System.IO.File]::WriteAllBytes($zipPath, $zipBytes)

            # Combined decompressed payload (~1.4 MB) must never bypass 1 MB limit despite both headers claiming 0 bytes:
            # - On Windows PowerShell 5.1 / unpatched .NET: Expand-ZipArchiveSafely aborts and throws on stream overflow
            # - On .NET 10.0.16+ (CVE-2026-133285 fix): ZipArchiveEntry itself clamps reads to the declared 0-byte header
            $spoofThrew = $false
            $spoofResult = $null
            try
            {
                $spoofResult = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -MaxTotalSizeMB 1 -PassThru -ErrorAction Stop
            }
            catch
            {
                $spoofThrew = $true
                $_.Exception.Message | Should -BeLike '*Decompressed stream size exceeded the safety limit*'
            }

            if ($spoofThrew)
            {
                (Test-Path -LiteralPath $outPath) | Should -BeFalse
            }
            else
            {
                $spoofResult | Should -Not -BeNullOrEmpty
                $spoofResult.TotalBytes | Should -Be 0
            }

            # Verify multi-entry cumulative cap also fails fast with valid headers across both runtimes
            $normalMultiZip = Join-Path $script:WorkDir 'NormalMultiEntry.zip'
            New-TestZipFromHashtables -ZipPath $normalMultiZip -Entries @(
                @{ Path = 'part1.txt'; Bytes = $chunkBytes },
                @{ Path = 'part2.txt'; Bytes = $chunkBytes }
            )
            { Convert-ArchiveToText -ArchivePath $normalMultiZip -MaxTotalSizeMB 1 -Stdout -ErrorAction Stop } | Should -Throw '*exceeds the configured safety limit*'
        }

        It 'Safely ignores literal dot entries in ZIP archives during full extraction and fast -ListOnly' {
            $zipPath = Join-Path $script:WorkDir 'DotEntry.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '.'; Bytes = $null },
                @{ Path = 'hello.txt'; Bytes = $utf8.GetBytes("dot entry safe`n") }
            )

            $fullJson = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -Stdout | ConvertFrom-Json
            $fullJson.summary.totalDiscovered | Should -Be 1
            $fullJson.files[0].relativePath | Should -Be 'hello.txt'

            $fastJson = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -AsJson | ConvertFrom-Json
            $fastJson.summary.totalDiscovered | Should -Be 1
            $fastJson.inventory[0].relativePath | Should -Be 'hello.txt'
        }

        It 'Does not misclassify unencrypted archive paths containing the word Encrypted as password errors' -Skip:$Skip7z {
            InModuleScope 'ArchiveLens' {
                Test-SevenZipEncryptionErrorText -OutputText 'ERROR: C:\Backups\Encrypted.7z : Can not open the file as archive' -PasswordWasSupplied $false | Should -BeFalse
                Test-SevenZipEncryptionErrorText -OutputText 'ERROR: Wrong password : secret.txt' -PasswordWasSupplied $true | Should -BeTrue
                Test-SevenZipEncryptionErrorText -OutputText 'ERROR: Can not open encrypted archive : secret.7z' -PasswordWasSupplied $false | Should -BeTrue
                Test-SevenZipEncryptionErrorText -OutputText 'ERROR: Enter password (will not be echoed):' -PasswordWasSupplied $false | Should -BeTrue
            }

            $corruptNamedEncrypted = Join-Path $script:WorkDir 'Encrypted_Corrupt.7z'
            [System.IO.File]::WriteAllBytes($corruptNamedEncrypted, [byte[]]@(0x37, 0x7A, 0xBC, 0xAF, 0x27, 0x1C, 0xFF, 0xFF, 0x00))

            $caughtEx = $null
            try
            {
                Convert-ArchiveToText -ArchivePath $corruptNamedEncrypted -NoInteractive -ErrorAction Stop
            }
            catch
            {
                $caughtEx = $_.Exception
            }

            $caughtEx | Should -Not -BeNullOrEmpty
            $caughtEx.GetType().FullName | Should -Be 'System.IO.InvalidDataException'
            $caughtEx.Message | Should -Match '7-Zip failed to inspect'
            $caughtEx.Message | Should -Not -Match 'Incorrect password|requires a password'
        }

        It 'Normalizes Windows backslashes in -ExcludePattern and avoids BZip2 and TAR magic false positives on plain text' {
            $zipPath = Join-Path $script:WorkDir 'BackslashAndMagic.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            # Plain text > 512 bytes with 'ustar ' at offset 257 and zero NUL bytes
            $tarProse = ('A' * 257) + 'ustar ' + ('B' * 260) + "`n"
            $bz2Prose = "BZh9 is discussed in this plain text document.`n"

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'dist/bundle.js'; Bytes = $utf8.GetBytes("ignored via backslash pattern`n") },
                @{ Path = 'src/app.js'; Bytes = $utf8.GetBytes("kept`n") },
                @{ Path = 'docs/tar_notes.txt'; Bytes = $utf8.GetBytes($tarProse) },
                @{ Path = 'docs/bzip_notes.txt'; Bytes = $utf8.GetBytes($bz2Prose) }
            )

            $parsed = Convert-ArchiveToText -ArchivePath $zipPath -ExcludePattern 'dist\*' -AsJson -Stdout | ConvertFrom-Json
            $included = @($parsed.files | ForEach-Object { $_.relativePath })

            $included | Should -Not -Contain 'dist/bundle.js'
            $included | Should -Contain 'src/app.js'
            $included | Should -Contain 'docs/tar_notes.txt'
            $included | Should -Contain 'docs/bzip_notes.txt'
        }

        It 'Isolates token-estimate placeholder replacement from archive filenames and remote metadata strings' {
            $zipPath = Join-Path $script:WorkDir 'PlaceholderCollision.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $trickyName = '__ARCHIVELENS_REPORT_TOKENS_PLACEHOLDER__.txt'

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = $trickyName; Bytes = $utf8.GetBytes("literal placeholder filename test`n") }
            )

            # 1. Text report preserves the literal filename in Sections B and D while substituting Section A
            $textReport = Convert-ArchiveToText -ArchivePath $zipPath -EstimateTokens -Stdout
            $textReport | Should -Match 'Estimated Tokens \(Report\)\s*:\s*~[1-9]\d* tokens'
            $textReport | Should -Match ('\[Text\s*\] ' + [regex]::Escape($trickyName))
            $textReport | Should -Match ('BEGIN FILE: ' + [regex]::Escape($trickyName))

            # 2. JSON report replaces only the unquoted summary sentinel even when an earlier field contains '"estimatedTotalTokens": 0'
            InModuleScope 'ArchiveLens' {
                $inv = [System.Collections.Generic.List[hashtable]]::new()
                $inv.Add(@{
                    RelativePath    = 'a.txt'
                    SizeBytes       = 5L
                    Status          = 'Text'
                    Encoding        = 'UTF-8'
                    Reason          = 'Included'
                    EstimatedTokens = 2
                })
                $files = [System.Collections.Generic.List[hashtable]]::new()
                $files.Add(@{
                    RelativePath    = 'a.txt'
                    Encoding        = 'UTF-8'
                    SizeBytes       = 5L
                    EstimatedTokens = 2
                    Content         = "hello"
                })
                $trickyRef = 'feat/"estimatedTotalTokens": 0'
                $src = @{
                    Provider      = 'github'
                    Repository    = 'owner/repo'
                    NormalizedUrl = "https://github.com/owner/repo/tree/$trickyRef"
                    Ref           = $trickyRef
                }
                [long]$totalTokens = 0L
                $rawJson = ConvertTo-ArchiveLensJsonReport `
                    -Version '0.10.0' `
                    -ArchivePath $src.NormalizedUrl `
                    -ArchiveFormat 'ZIP' `
                    -StartTimeUtc ([DateTime]::UtcNow) `
                    -EndTimeUtc ([DateTime]::UtcNow) `
                    -TotalDiscovered 1 `
                    -IncludedCount 1 `
                    -SkippedCount 0 `
                    -ExcludedCount 0 `
                    -FailedCount 0 `
                    -TotalBytesScanned 5L `
                    -OverallStatus 'COMPLETED SUCCESSFULLY' `
                    -ExitCode 0 `
                    -InventoryList $inv `
                    -FilesList $files `
                    -EstimateTokens `
                    -TokenizerModel 'heuristic' `
                    -EstimatedContentTokens 2L `
                    -EstimatedTotalTokensRef ([ref]$totalTokens) `
                    -RemoteSource $src

                $parsed = $rawJson | ConvertFrom-Json
                $parsed.source.ref | Should -BeExactly $trickyRef
                $parsed.summary.estimatedTotalTokens | Should -BeGreaterThan 0
                $parsed.summary.estimatedTotalTokens | Should -Be $totalTokens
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
            $parsed.schemaVersion | Should -Be '1.2.0'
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
            $parsed.schemaVersion | Should -Be '1.2.0'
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

    Context 'Token and Context Budget Estimator (-EstimateTokens)' {
        It 'Preserves backward-compatible Text and JSON 1.2.0 output and null PassThru token fields when -EstimateTokens is omitted' {
            $zipPath = Join-Path $script:WorkDir 'DefaultNoTokens.zip'
            $txtOut = Join-Path $script:WorkDir 'DefaultNoTokens.txt'
            $jsonOut = Join-Path $script:WorkDir 'DefaultNoTokens.json'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'app.py'; Bytes = $utf8.GetBytes("def greet(name):`n    return f'Hello {name}'`n") },
                @{ Path = 'logo.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A) }
            )

            $resTxt = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $txtOut -PassThru
            $resTxt.ExitCode | Should -Be 0
            $resTxt.TokenizerModel | Should -BeNullOrEmpty
            $resTxt.EstimatedContentTokens | Should -BeNullOrEmpty
            $resTxt.EstimatedTotalTokens | Should -BeNullOrEmpty

            $txtContent = [System.IO.File]::ReadAllText($txtOut, $utf8)
            $txtContent | Should -Not -Match 'Tokenizer Profile'
            $txtContent | Should -Not -Match 'Estimated Tokens'
            $txtContent | Should -Match 'Format: \[Status\] RelativePath \| Size \(Bytes\) \| Encoding \| Details'
            $txtContent | Should -Not -Match 'Tokens='

            $resJson = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $jsonOut -AsJson -PassThru
            $resJson.ExitCode | Should -Be 0
            $resJson.TokenizerModel | Should -BeNullOrEmpty
            $resJson.EstimatedContentTokens | Should -BeNullOrEmpty
            $resJson.EstimatedTotalTokens | Should -BeNullOrEmpty

            $rawJson = [System.IO.File]::ReadAllText($jsonOut, $utf8)
            $parsed = $rawJson | ConvertFrom-Json
            $parsed.schemaVersion | Should -Be '1.2.0'
            ($null -eq $parsed.summary.PSObject.Properties['tokenizerModel']) | Should -BeTrue
            ($null -eq $parsed.summary.PSObject.Properties['tokenEstimationMethod']) | Should -BeTrue
            ($null -eq $parsed.summary.PSObject.Properties['estimatedContentTokens']) | Should -BeTrue
            ($null -eq $parsed.summary.PSObject.Properties['estimatedTotalTokens']) | Should -BeTrue
            ($null -eq $parsed.inventory[0].PSObject.Properties['estimatedTokens']) | Should -BeTrue
            ($null -eq $parsed.files[0].PSObject.Properties['estimatedTokens']) | Should -BeTrue
        }

        It 'Emits a warning and leaves output unchanged when -TokenizerModel is explicitly specified without -EstimateTokens' {
            $zipPath = Join-Path $script:WorkDir 'WarnTokenizerOnly.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'readme.md'; Bytes = $utf8.GetBytes("# Warning check`n") }
            )

            $warnMessages = $null
            $res = Convert-ArchiveToText -ArchivePath $zipPath -TokenizerModel o200k_base -AsJson -PassThru -WarningVariable warnMessages -WarningAction SilentlyContinue
            $res.ExitCode | Should -Be 0
            $res.TokenizerModel | Should -BeNullOrEmpty
            $res.EstimatedContentTokens | Should -BeNullOrEmpty
            $res.EstimatedTotalTokens | Should -BeNullOrEmpty
            ($warnMessages -join ' ') | Should -Match 'TokenizerModel.*has no effect without -EstimateTokens'

            $parsed = [System.IO.File]::ReadAllText($res.OutputPath, $utf8) | ConvertFrom-Json
            $parsed.schemaVersion | Should -Be '1.2.0'
            ($null -eq $parsed.summary.PSObject.Properties['tokenizerModel']) | Should -BeTrue
        }

        It 'Populates Section A, Section B, Section D, and PassThru token metrics accurately in Text reports' {
            $zipPath = Join-Path $script:WorkDir 'TextTokens.zip'
            $outPath = Join-Path $script:WorkDir 'TextTokens.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'src/main.js'; Bytes = $utf8.GetBytes("function addNumbers(alphaValue, betaValue) { return alphaValue + betaValue; }`n") },
                @{ Path = 'empty.txt'; Bytes = [byte[]]@() },
                @{ Path = 'photo.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A) },
                @{ Path = '.git/config'; Bytes = $utf8.GetBytes("[core]`n") }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -EstimateTokens -PassThru
            $res.ExitCode | Should -Be 0
            $res.TokenizerModel | Should -Be 'heuristic'
            $res.EstimatedContentTokens | Should -BeGreaterThan 0
            $res.EstimatedTotalTokens | Should -BeGreaterThan $res.EstimatedContentTokens

            $report = [System.IO.File]::ReadAllText($outPath, $utf8)
            $report | Should -Match 'Tokenizer Profile\s*:\s*heuristic \(heuristic\)'
            $report | Should -Match ("Estimated Tokens \(Content\)\s*:\s*~" + $res.EstimatedContentTokens + ' tokens')
            $report | Should -Match ("Estimated Tokens \(Report\)\s*:\s*~" + $res.EstimatedTotalTokens + ' tokens')
            $report | Should -Match 'Format: \[Status\] RelativePath \| Size \(Bytes\) \| Tokens \| Encoding \| Details'
            $report | Should -Match '\[Text\s*\] empty\.txt \| 0 B \| ~0 \| UTF-8 \(Empty\) \|'
            $report | Should -Match '\[Skipped\s*\] photo\.png \| 8 B \| - \| - \|'
            $report | Should -Match '\[Excluded\] \.git/config \| 7 B \| - \| - \|'

            $mainInvMatch = [regex]::Match($report, '\[Text\s*\] src/main\.js \| \d+ B \| ~(\d+) \| UTF-8 \| Included')
            $mainInvMatch.Success | Should -BeTrue
            $mainTokens = [int]$mainInvMatch.Groups[1].Value
            $mainTokens | Should -BeGreaterThan 0
            $res.EstimatedContentTokens | Should -Be $mainTokens

            $report | Should -Match ("Metadata: Size= \d+ bytes \| Tokens= ~$mainTokens \| Encoding= UTF-8")
            $report | Should -Match 'Metadata: Size= 0 bytes \| Tokens= ~0 \| Encoding= UTF-8 \(Empty\)'
        }

        It 'Emits schemaVersion 1.2.0 JSON with token summary, inventory, and file estimates matching PassThru' {
            $zipPath = Join-Path $script:WorkDir 'JsonTokens.zip'
            $outPath = Join-Path $script:WorkDir 'JsonTokens.json'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'a_code.py'; Bytes = $utf8.GetBytes("for idx in range(10):`n    print(idx * 2)`n") },
                @{ Path = 'b_empty.txt'; Bytes = [byte[]]@() },
                @{ Path = 'c_bin.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A) },
                @{ Path = '.git/HEAD'; Bytes = $utf8.GetBytes("ref: refs/heads/main`n") }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $outPath -EstimateTokens -TokenizerModel cl100k_base -PassThru
            $res.ExitCode | Should -Be 0
            $res.OutputFormat | Should -Be 'JSON'
            $res.TokenizerModel | Should -Be 'cl100k_base'
            $res.EstimatedContentTokens | Should -BeGreaterThan 0
            $res.EstimatedTotalTokens | Should -BeGreaterThan $res.EstimatedContentTokens

            $rawBytes = [System.IO.File]::ReadAllBytes($outPath)
            ($rawBytes.Length -ge 3 -and $rawBytes[0] -eq 0xEF -and $rawBytes[1] -eq 0xBB -and $rawBytes[2] -eq 0xBF) | Should -BeFalse

            $rawJson = [System.IO.File]::ReadAllText($outPath, $utf8)
            $rawJson | Should -Not -Match "`r`n"
            $rawJson | Should -Match '"startTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
            $rawJson | Should -Match '"endTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
            $rawJson | Should -Match '"estimatedTokens"\s*:\s*null'

            $parsed = $rawJson | ConvertFrom-Json
            $parsed.schemaVersion | Should -Be '1.2.0'
            $parsed.summary.tokenizerModel | Should -Be 'cl100k_base'
            $parsed.summary.tokenEstimationMethod | Should -Be 'content'
            $parsed.summary.estimatedContentTokens | Should -Be $res.EstimatedContentTokens
            $parsed.summary.estimatedTotalTokens | Should -Be $res.EstimatedTotalTokens

            $invCode = $parsed.inventory | Where-Object { $_.relativePath -eq 'a_code.py' }
            $invEmpty = $parsed.inventory | Where-Object { $_.relativePath -eq 'b_empty.txt' }
            $invBin = $parsed.inventory | Where-Object { $_.relativePath -eq 'c_bin.png' }
            $invGit = $parsed.inventory | Where-Object { $_.relativePath -eq '.git/HEAD' }

            $invCode.estimatedTokens | Should -BeGreaterThan 0
            $invEmpty.estimatedTokens | Should -Be 0
            $invBin.estimatedTokens | Should -BeNullOrEmpty
            $invGit.estimatedTokens | Should -BeNullOrEmpty

            $fileCode = $parsed.files | Where-Object { $_.relativePath -eq 'a_code.py' }
            $fileEmpty = $parsed.files | Where-Object { $_.relativePath -eq 'b_empty.txt' }
            $fileCode.estimatedTokens | Should -Be $invCode.estimatedTokens
            $fileEmpty.estimatedTokens | Should -Be 0
            ($fileCode.estimatedTokens + $fileEmpty.estimatedTokens) | Should -Be $parsed.summary.estimatedContentTokens
        }

        It 'Produces deterministic, script-aware, and profile-calibrated estimates across all supported TokenizerModel values' {
            $zipPath = Join-Path $script:WorkDir 'MultilingualCalibration.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            $englishProse = ("the quick brown fox jumps over a lazy dog in the quiet park today and walks home slowly ") * 3
            $denseCode = ("if (cfg_map[idx] !== null) { totalSum += parseInt(rawItems[idx].val_01, 10); } // ok! `n") * 3
            $persianText = ("سلام دنیا این یک متن آزمایشی فارسی برای بررسی دقیق تخمین توکن در پروفایل مدل زبانی است ") * 3
            $cjkText = ("これは大規模言語モデルのトークン数推定を検証するための日本語と中文の混在テスト文字列です。") * 3

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '01_english.txt'; Bytes = $utf8.GetBytes($englishProse) },
                @{ Path = '02_code.js'; Bytes = $utf8.GetBytes($denseCode) },
                @{ Path = '03_persian.txt'; Bytes = $utf8.GetBytes($persianText) },
                @{ Path = '04_cjk.txt'; Bytes = $utf8.GetBytes($cjkText) }
            )

            $resultsByProfile = @{}
            foreach ($profileName in @('heuristic', 'cl100k_base', 'o200k_base', 'claude'))
            {
                $jsonStr = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -Stdout -EstimateTokens -TokenizerModel $profileName
                $parsed = $jsonStr | ConvertFrom-Json
                $parsed.schemaVersion | Should -Be '1.2.0'
                $parsed.summary.tokenizerModel | Should -Be $profileName
                $resultsByProfile[$profileName] = $parsed
            }

            # Verify determinism on repeated run
            $repeatJson = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -Stdout -EstimateTokens -TokenizerModel 'o200k_base' | ConvertFrom-Json
            $repeatJson.summary.estimatedContentTokens | Should -Be $resultsByProfile['o200k_base'].summary.estimatedContentTokens

            # Verify higher token density for code and non-Latin scripts relative to plain English prose
            $heurFiles = @{}
            foreach ($f in $resultsByProfile['heuristic'].files) { $heurFiles[$f.relativePath] = $f.estimatedTokens }
            $heurFiles['02_code.js'] | Should -BeGreaterThan $heurFiles['01_english.txt']
            $heurFiles['03_persian.txt'] | Should -BeGreaterThan $heurFiles['01_english.txt']
            $heurFiles['04_cjk.txt'] | Should -BeGreaterThan $heurFiles['01_english.txt']

            # Verify cl100k_base estimates higher non-Latin token counts than o200k_base
            $cl100kPersian = ($resultsByProfile['cl100k_base'].files | Where-Object { $_.relativePath -eq '03_persian.txt' }).estimatedTokens
            $o200kPersian = ($resultsByProfile['o200k_base'].files | Where-Object { $_.relativePath -eq '03_persian.txt' }).estimatedTokens
            $cl100kPersian | Should -BeGreaterThan $o200kPersian

            $cl100kCjk = ($resultsByProfile['cl100k_base'].files | Where-Object { $_.relativePath -eq '04_cjk.txt' }).estimatedTokens
            $o200kCjk = ($resultsByProfile['o200k_base'].files | Where-Object { $_.relativePath -eq '04_cjk.txt' }).estimatedTokens
            $cl100kCjk | Should -BeGreaterThan $o200kCjk

            # Verify invalid profile name is rejected by ValidateSet
            { Convert-ArchiveToText -ArchivePath $zipPath -EstimateTokens -TokenizerModel 'invalid_model' -Stdout -ErrorAction Stop } | Should -Throw
        }

        It 'Composes -EstimateTokens cleanly with fast -ListOnly (size-based) and -ListOnly -DeepScan (content-based) across Text and JSON' {
            $zipPath = Join-Path $script:WorkDir 'ListOnlyTokens.zip'
            $deepTxtOut = Join-Path $script:WorkDir 'ListOnlyDeep.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'readable.txt'; Bytes = $utf8.GetBytes("This is readable documentation text for token budgeting.`n") },
                @{ Path = 'disguised.txt'; Bytes = [byte[]]@(0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x00, 0x01, 0x02, 0x03, 0x04) },
                @{ Path = 'icon.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A) }
            )

            # 1. Fast -ListOnly -EstimateTokens -Stdout (Text) uses size-based approximation
            $fastText = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -EstimateTokens -Stdout
            $fastText | Should -Match 'Tokenizer Profile\s*:\s*heuristic \(heuristic, size-based\)'
            $fastText | Should -Match 'size-based token approximation'
            $fastText | Should -Match '\[Skipped\s*\] icon\.png \| 6 B \| - \| - \|'
            $fastText | Should -Not -Match 'SECTION D: READABLE FILE CONTENTS'

            # 2. Fast -ListOnly -AsJson -EstimateTokens omits files and flags size-based method
            $fastJson = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -AsJson -EstimateTokens | ConvertFrom-Json
            $fastJson.schemaVersion | Should -Be '1.2.0'
            ($null -eq $fastJson.PSObject.Properties['files']) | Should -BeTrue
            $fastJson.summary.tokenEstimationMethod | Should -Be 'size-based'
            $fastJson.summary.estimatedContentTokens | Should -BeGreaterThan 0
            $fastJson.summary.estimatedTotalTokens | Should -BeGreaterThan 0
            ($fastJson.inventory | Where-Object { $_.relativePath -eq 'icon.png' }).estimatedTokens | Should -BeNullOrEmpty

            # 3. -ListOnly -DeepScan -AsJson -EstimateTokens decodes content, catches disguised binary, and matches full content estimate
            $deepJson = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -DeepScan -AsJson -EstimateTokens | ConvertFrom-Json
            $fullJson = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -Stdout -EstimateTokens | ConvertFrom-Json

            $deepJson.schemaVersion | Should -Be '1.2.0'
            ($null -eq $deepJson.PSObject.Properties['files']) | Should -BeTrue
            $deepJson.summary.tokenEstimationMethod | Should -Be 'content'
            $deepJson.summary.included | Should -Be 1
            $deepJson.summary.skipped | Should -Be 2
            ($deepJson.inventory | Where-Object { $_.relativePath -eq 'disguised.txt' }).estimatedTokens | Should -BeNullOrEmpty
            $deepJson.summary.estimatedContentTokens | Should -Be $fullJson.summary.estimatedContentTokens

            # 4. -ListOnly -DeepScan -EstimateTokens -SaveReport writes content-calibrated text report without Section D
            $savedDeep = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $deepTxtOut -ListOnly -DeepScan -EstimateTokens -SaveReport -PassThru
            $savedDeep.ExitCode | Should -Be 0
            $savedDeep.EstimatedContentTokens | Should -Be $fullJson.summary.estimatedContentTokens
            $savedDeepText = [System.IO.File]::ReadAllText($deepTxtOut, $utf8)
            $savedDeepText | Should -Match 'Tokenizer Profile\s*:\s*heuristic \(heuristic\)'
            $savedDeepText | Should -Not -Match 'size-based'
            $savedDeepText | Should -Not -Match 'SECTION D: READABLE FILE CONTENTS'
        }

        It 'Handles empty archives, binary-only archives, and partial-success decoding failures cleanly with -EstimateTokens' {
            $emptyZip = Join-Path $script:WorkDir 'EmptyTokens.zip'
            $binZip = Join-Path $script:WorkDir 'BinaryTokens.zip'
            $partialZip = Join-Path $script:WorkDir 'PartialTokens.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $emptyZip -Entries @()
            New-TestZipFromHashtables -ZipPath $binZip -Entries @(
                @{ Path = 'logo.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A) }
            )
            New-TestZipFromHashtables -ZipPath $partialZip -Entries @(
                @{ Path = 'good.txt'; Bytes = $utf8.GetBytes("Valid UTF-8 content for token counting.`n") },
                @{ Path = 'broken.txt'; Bytes = [byte[]]@(0x41, 0x42, 0xC0, 0xAF, 0xFE, 0xFF, 0x43) }
            )

            # Empty archive (JSON & Text)
            $emptyJson = Convert-ArchiveToText -ArchivePath $emptyZip -AsJson -Stdout -EstimateTokens | ConvertFrom-Json
            $emptyJson.schemaVersion | Should -Be '1.2.0'
            $emptyJson.summary.estimatedContentTokens | Should -Be 0
            $emptyJson.summary.estimatedTotalTokens | Should -BeGreaterThan 0

            $emptyTxt = Convert-ArchiveToText -ArchivePath $emptyZip -Stdout -EstimateTokens
            $emptyTxt | Should -Match 'Estimated Tokens \(Content\)\s*:\s*~0 tokens'
            $emptyTxt | Should -Match 'Estimated Tokens \(Report\)\s*:\s*~[1-9]\d* tokens'

            # Binary-only archive
            $binJson = Convert-ArchiveToText -ArchivePath $binZip -AsJson -Stdout -EstimateTokens | ConvertFrom-Json
            $binJson.summary.estimatedContentTokens | Should -Be 0
            $binJson.summary.estimatedTotalTokens | Should -BeGreaterThan 0
            $binJson.inventory[0].estimatedTokens | Should -BeNullOrEmpty

            # Partial success (exit code 2): failed file has null/- tokens and is excluded from content total
            $partialRes = Convert-ArchiveToText -ArchivePath $partialZip -AsJson -FallbackEncodingCodePage 0 -EstimateTokens -PassThru
            $partialRes.ExitCode | Should -Be 2
            $partialParsed = [System.IO.File]::ReadAllText($partialRes.OutputPath, $utf8) | ConvertFrom-Json
            $partialParsed.summary.exitCode | Should -Be 2
            $partialParsed.summary.failed | Should -Be 1
            ($partialParsed.inventory | Where-Object { $_.relativePath -eq 'broken.txt' }).estimatedTokens | Should -BeNullOrEmpty
            $goodTokens = ($partialParsed.inventory | Where-Object { $_.relativePath -eq 'good.txt' }).estimatedTokens
            $goodTokens | Should -BeGreaterThan 0
            $partialParsed.summary.estimatedContentTokens | Should -Be $goodTokens

            $partialText = Convert-ArchiveToText -ArchivePath $partialZip -Stdout -FallbackEncodingCodePage 0 -EstimateTokens
            $LASTEXITCODE | Should -Be 2
            $partialText | Should -Match '\[Failed\s*\] broken\.txt \| 7 B \| - \| - \|'
        }

        It 'Forwards -EstimateTokens and -TokenizerModel cleanly in ArchiveToText.ps1 across file banner, stdout, and stderr warnings' {
            $zipPath = Join-Path $script:WorkDir 'CliTokens.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'script.ps1'; Bytes = $utf8.GetBytes("Write-Output 'Token CLI test'`n") }
            )

            $pwshExe = (Get-Process -Id $PID).Path

            function Invoke-TokenCliCaptured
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

            # 1. File mode with -EstimateTokens prints the extra Token Estimate banner line
            $runBanner = Invoke-TokenCliCaptured "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$script:CliScriptPath`" `"$zipPath`" -EstimateTokens -TokenizerModel claude -Force"
            $runBanner.ExitCode | Should -Be 0
            $runBanner.StdErr | Should -BeNullOrEmpty
            $runBanner.StdOut | Should -Match 'Token Estimate: Content=~\d+ \| Report=~\d+ \(Profile: claude\)'

            # 2. File mode without -EstimateTokens omits the Token Estimate banner line
            $runNoBanner = Invoke-TokenCliCaptured "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$script:CliScriptPath`" `"$zipPath`" -Force"
            $runNoBanner.ExitCode | Should -Be 0
            $runNoBanner.StdOut | Should -Not -Match 'Token Estimate:'

            # 3. JSON stdout mode with -EstimateTokens streams clean schemaVersion 1.2.0 JSON with zero banner pollution
            $runStdout = Invoke-TokenCliCaptured "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$script:CliScriptPath`" `"$zipPath`" -AsJson -Stdout -EstimateTokens -TokenizerModel o200k_base"
            $runStdout.ExitCode | Should -Be 0
            $runStdout.StdErr | Should -BeNullOrEmpty
            $runStdout.StdOut | Should -Not -Match 'Token Estimate:'
            $parsedStdout = $runStdout.StdOut | ConvertFrom-Json
            $parsedStdout.schemaVersion | Should -Be '1.2.0'
            $parsedStdout.summary.tokenizerModel | Should -Be 'o200k_base'
            $parsedStdout.summary.estimatedContentTokens | Should -BeGreaterThan 0

            # 4. JSON stdout mode with -TokenizerModel alone routes warning to stderr without corrupting stdout JSON
            $runWarn = Invoke-TokenCliCaptured "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$script:CliScriptPath`" `"$zipPath`" -AsJson -Stdout -TokenizerModel claude"
            $runWarn.ExitCode | Should -Be 0
            $runWarn.StdErr | Should -Match 'WARNING:.*TokenizerModel.*has no effect without -EstimateTokens'
            $parsedWarn = $runWarn.StdOut | ConvertFrom-Json
            $parsedWarn.schemaVersion | Should -Be '1.2.0'
            ($null -eq $parsedWarn.summary.PSObject.Properties['tokenizerModel']) | Should -BeTrue
        }
    }

    Context 'Ignore Files (.archivelensignore, -UseGitIgnore, -IgnoreFiles, -NoRootIgnore)' {
        It 'Evaluates full .gitignore syntax in archive .archivelensignore and preserves self-inclusion' {
            $zipPath = Join-Path $script:WorkDir 'IgnoreSyntax.zip'
            $txtOut = Join-Path $script:WorkDir 'IgnoreSyntax.txt'
            $jsonOut = Join-Path $script:WorkDir 'IgnoreSyntax.json'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            $ignoreRules = @(
                '# Comment line should be ignored',
                '',
                '\#literalhash.txt',
                'trimmed.tmp   ',
                'escapedspace\ ',
                'build/',
                '/rootonly.txt',
                'src/temp',
                '**/cache/**',
                'logs/**/*.log',
                'a/**/b.txt',
                'item?.txt',
                'part[a-c].txt',
                'neg[!0-9].txt'
            ) -join "`n"

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '.archivelensignore'; Bytes = $utf8.GetBytes("$ignoreRules`n") },
                @{ Path = '#literalhash.txt'; Bytes = $utf8.GetBytes("hash file`n") },
                @{ Path = 'trimmed.tmp'; Bytes = $utf8.GetBytes("trimmed`n") },
                @{ Path = 'escapedspace'; Bytes = $utf8.GetBytes("no trailing space`n") },
                @{ Path = 'build/app.js'; Bytes = $utf8.GetBytes("built`n") },
                @{ Path = 'nested/build/out.js'; Bytes = $utf8.GetBytes("nested built`n") },
                @{ Path = 'other/build'; Bytes = $utf8.GetBytes("file named build`n") },
                @{ Path = 'rootonly.txt'; Bytes = $utf8.GetBytes("root`n") },
                @{ Path = 'sub/rootonly.txt'; Bytes = $utf8.GetBytes("sub rootonly`n") },
                @{ Path = 'src/temp/x.txt'; Bytes = $utf8.GetBytes("temp x`n") },
                @{ Path = 'other/src/temp/y.txt'; Bytes = $utf8.GetBytes("other temp y`n") },
                @{ Path = 'pkg/cache/deep/data.txt'; Bytes = $utf8.GetBytes("cached`n") },
                @{ Path = 'logs/app.log'; Bytes = $utf8.GetBytes("root log`n") },
                @{ Path = 'logs/2026/12/run.log'; Bytes = $utf8.GetBytes("nested log`n") },
                @{ Path = 'a/b.txt'; Bytes = $utf8.GetBytes("zero segments`n") },
                @{ Path = 'a/x/y/b.txt'; Bytes = $utf8.GetBytes("two segments`n") },
                @{ Path = 'item1.txt'; Bytes = $utf8.GetBytes("qmark match`n") },
                @{ Path = 'item12.txt'; Bytes = $utf8.GetBytes("qmark no match`n") },
                @{ Path = 'partb.txt'; Bytes = $utf8.GetBytes("class match`n") },
                @{ Path = 'partz.txt'; Bytes = $utf8.GetBytes("class no match`n") },
                @{ Path = 'negx.txt'; Bytes = $utf8.GetBytes("neg class match`n") },
                @{ Path = 'neg5.txt'; Bytes = $utf8.GetBytes("neg class no match`n") }
            )

            $res = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $txtOut -PassThru
            $res.ExitCode | Should -Be 0

            $resJson = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $jsonOut -AsJson -PassThru
            $resJson.ExitCode | Should -Be 0

            $rawJson = [System.IO.File]::ReadAllText($jsonOut, $utf8)
            $rawJson | Should -Match '"startTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
            $parsed = $rawJson | ConvertFrom-Json

            $includedPaths = @($parsed.files | ForEach-Object { $_.relativePath })
            $excludedByPath = @{}
            foreach ($inv in $parsed.inventory)
            {
                if ($inv.status -eq 'Excluded')
                {
                    $excludedByPath[$inv.relativePath] = $inv.reason
                }
            }

            # Self-inclusion and non-matching files must remain included
            $includedPaths | Should -Contain '.archivelensignore'
            $includedPaths | Should -Contain 'escapedspace'
            $includedPaths | Should -Contain 'other/build'
            $includedPaths | Should -Contain 'sub/rootonly.txt'
            $includedPaths | Should -Contain 'other/src/temp/y.txt'
            $includedPaths | Should -Contain 'item12.txt'
            $includedPaths | Should -Contain 'partz.txt'
            $includedPaths | Should -Contain 'neg5.txt'

            # Matching patterns must be excluded with clear rule reasons
            $excludedByPath['#literalhash.txt'] | Should -Be "Excluded by .archivelensignore rule ('\#literalhash.txt')"
            $excludedByPath['trimmed.tmp'] | Should -Be "Excluded by .archivelensignore rule ('trimmed.tmp')"
            $excludedByPath['build/app.js'] | Should -Be "Excluded by .archivelensignore rule ('build/')"
            $excludedByPath['nested/build/out.js'] | Should -Be "Excluded by .archivelensignore rule ('build/')"
            $excludedByPath['rootonly.txt'] | Should -Be "Excluded by .archivelensignore rule ('/rootonly.txt')"
            $excludedByPath['src/temp/x.txt'] | Should -Be "Excluded by .archivelensignore rule ('src/temp')"
            $excludedByPath['pkg/cache/deep/data.txt'] | Should -Be "Excluded by .archivelensignore rule ('**/cache/**')"
            $excludedByPath['logs/app.log'] | Should -Be "Excluded by .archivelensignore rule ('logs/**/*.log')"
            $excludedByPath['logs/2026/12/run.log'] | Should -Be "Excluded by .archivelensignore rule ('logs/**/*.log')"
            $excludedByPath['a/b.txt'] | Should -Be "Excluded by .archivelensignore rule ('a/**/b.txt')"
            $excludedByPath['a/x/y/b.txt'] | Should -Be "Excluded by .archivelensignore rule ('a/**/b.txt')"
            $excludedByPath['item1.txt'] | Should -Be "Excluded by .archivelensignore rule ('item?.txt')"
            $excludedByPath['partb.txt'] | Should -Be "Excluded by .archivelensignore rule ('part[a-c].txt')"
            $excludedByPath['negx.txt'] | Should -Be "Excluded by .archivelensignore rule ('neg[!0-9].txt')"

            $txtReport = [System.IO.File]::ReadAllText($txtOut, $utf8)
            $txtReport | Should -Match "build/app\.js \[Excluded\] -- Excluded by \.archivelensignore rule \('build/'\)"
            $txtReport | Should -Match 'BEGIN FILE: \.archivelensignore'
        }

        It 'Preserves escaped trailing spaces in fast -ListOnly in-memory ZIP matching' {
            $zipPath = Join-Path $script:WorkDir 'TrailingSpaceZip.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '.archivelensignore'; Bytes = $utf8.GetBytes("trail\ `n") },
                @{ Path = 'trail '; Bytes = $utf8.GetBytes("has trailing space`n") },
                @{ Path = 'trail'; Bytes = $utf8.GetBytes("no trailing space`n") }
            )

            $parsed = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -AsJson | ConvertFrom-Json
            ($parsed.inventory | Where-Object { $_.relativePath -eq 'trail ' }).status | Should -Be 'Excluded'
            ($parsed.inventory | Where-Object { $_.relativePath -eq 'trail' }).status | Should -Be 'Text'
        }

        It 'Honors negation (!) and .gitignore directory pruning semantics plus literal escaped exclamation marks' {
            $zipPath = Join-Path $script:WorkDir 'NegationAndPruning.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            $ignoreRules = @(
                '*.log',
                '!keep.log',
                'pruned_dir/',
                '!pruned_dir/cannot_rescue.txt',
                'reopened_dir/',
                '!reopened_dir/',
                '\!important.txt'
            ) -join "`n"

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '.archivelensignore'; Bytes = $utf8.GetBytes("$ignoreRules`n") },
                @{ Path = 'drop.log'; Bytes = $utf8.GetBytes("drop`n") },
                @{ Path = 'keep.log'; Bytes = $utf8.GetBytes("keep`n") },
                @{ Path = 'pruned_dir/cannot_rescue.txt'; Bytes = $utf8.GetBytes("pruned`n") },
                @{ Path = 'reopened_dir/rescued.txt'; Bytes = $utf8.GetBytes("rescued`n") },
                @{ Path = '!important.txt'; Bytes = $utf8.GetBytes("literal bang`n") }
            )

            $parsed = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -Stdout | ConvertFrom-Json
            $included = @($parsed.files | ForEach-Object { $_.relativePath })

            $included | Should -Contain 'keep.log'
            $included | Should -Contain 'reopened_dir/rescued.txt'
            $included | Should -Not -Contain 'drop.log'
            $included | Should -Not -Contain 'pruned_dir/cannot_rescue.txt'
            $included | Should -Not -Contain '!important.txt'

            ($parsed.inventory | Where-Object { $_.relativePath -eq 'pruned_dir/cannot_rescue.txt' }).reason | Should -Be "Excluded by .archivelensignore rule ('pruned_dir/')"
            ($parsed.inventory | Where-Object { $_.relativePath -eq '!important.txt' }).reason | Should -Be "Excluded by .archivelensignore rule ('\!important.txt')"
        }

        It 'Enforces strict three-layer precedence with .archivelensignore overriding .gitignore and ordered -IgnoreFiles rules winning last' {
            $hostDir = Join-Path $script:WorkDir 'PrecedenceHost'
            [void][System.IO.Directory]::CreateDirectory($hostDir)
            $zipPath = Join-Path $hostDir 'Layered.zip'
            $explicitIgnore = Join-Path $script:WorkDir 'custom.ignore'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            # Layer 1: Archive .gitignore (root + nested)
            $rootGitIgnore = "*.log`ndist/`n!debug.log`ngit_only.txt`n"
            $nestedGitIgnore = "*.tmp`n"

            # Layer 2: Archive .archivelensignore (overrides .gitignore contradictions)
            $archiveIgnore = "!important.log`n!dist/`ndebug.log`n*.bak`n"

            # Layer 3 (ordered explicit): CWD .archivelensignore (via '.') followed by custom.ignore
            [System.IO.File]::WriteAllText((Join-Path $hostDir '.archivelensignore'), "!cwd_keep.log`ncwd_drop.txt`n*.cache`n", $utf8)
            [System.IO.File]::WriteAllText($explicitIgnore, "!explicit_keep.cache`nexplicit_drop.txt`n", $utf8)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '.gitignore'; Bytes = $utf8.GetBytes($rootGitIgnore) },
                @{ Path = 'sub/.gitignore'; Bytes = $utf8.GetBytes($nestedGitIgnore) },
                @{ Path = '.archivelensignore'; Bytes = $utf8.GetBytes($archiveIgnore) },
                @{ Path = 'plain.log'; Bytes = $utf8.GetBytes("plain log`n") },
                @{ Path = 'important.log'; Bytes = $utf8.GetBytes("important log`n") },
                @{ Path = 'cwd_keep.log'; Bytes = $utf8.GetBytes("cwd keep`n") },
                @{ Path = 'debug.log'; Bytes = $utf8.GetBytes("debug log`n") },
                @{ Path = 'dist/bundle.js'; Bytes = $utf8.GetBytes("bundle`n") },
                @{ Path = 'git_only.txt'; Bytes = $utf8.GetBytes("git ignored`n") },
                @{ Path = 'sub/scoped.tmp'; Bytes = $utf8.GetBytes("scoped tmp`n") },
                @{ Path = 'other/outside.tmp'; Bytes = $utf8.GetBytes("outside tmp`n") },
                @{ Path = 'old.bak'; Bytes = $utf8.GetBytes("backup`n") },
                @{ Path = 'cwd_drop.txt'; Bytes = $utf8.GetBytes("cwd drop`n") },
                @{ Path = 'drop.cache'; Bytes = $utf8.GetBytes("drop cache`n") },
                @{ Path = 'explicit_keep.cache'; Bytes = $utf8.GetBytes("keep cache`n") },
                @{ Path = 'explicit_drop.txt'; Bytes = $utf8.GetBytes("explicit drop`n") }
            )

            # Without -UseGitIgnore or -IgnoreFiles: archive .archivelensignore applies, but host-directory .archivelensignore is NOT implicitly loaded
            $withoutGit = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -Stdout | ConvertFrom-Json
            @($withoutGit.files | ForEach-Object { $_.relativePath }) | Should -Contain 'git_only.txt'
            @($withoutGit.files | ForEach-Object { $_.relativePath }) | Should -Contain 'sub/scoped.tmp'
            @($withoutGit.files | ForEach-Object { $_.relativePath }) | Should -Contain 'cwd_drop.txt'
            @($withoutGit.files | ForEach-Object { $_.relativePath }) | Should -Not -Contain 'old.bak'

            # With -UseGitIgnore + ordered -IgnoreFiles '.', $explicitIgnore: full 3-layer precedence
            Push-Location -LiteralPath $hostDir
            try
            {
                $full = Convert-ArchiveToText -ArchivePath $zipPath -UseGitIgnore -IgnoreFiles '.', $explicitIgnore -AsJson -Stdout | ConvertFrom-Json
            }
            finally
            {
                Pop-Location
            }

            $inc = @($full.files | ForEach-Object { $_.relativePath })
            $reasons = @{}
            foreach ($inv in $full.inventory) { $reasons[$inv.relativePath] = $inv.reason }

            # Archive .archivelensignore wins contradictions against .gitignore
            $inc | Should -Contain 'important.log'
            $inc | Should -Contain 'dist/bundle.js'
            $inc | Should -Not -Contain 'debug.log'
            $reasons['debug.log'] | Should -Be "Excluded by .archivelensignore rule ('debug.log')"

            # Non-contradicted .gitignore rules still apply (and nested .gitignore stays scoped)
            $inc | Should -Not -Contain 'plain.log'
            $reasons['plain.log'] | Should -Be "Excluded by .gitignore rule ('*.log')"
            $inc | Should -Not -Contain 'git_only.txt'
            $reasons['git_only.txt'] | Should -Be "Excluded by .gitignore rule ('git_only.txt')"
            $inc | Should -Not -Contain 'sub/scoped.tmp'
            $reasons['sub/scoped.tmp'] | Should -Be "Excluded by .gitignore rule ('*.tmp'; sub/.gitignore)"
            $inc | Should -Contain 'other/outside.tmp'

            # First -IgnoreFiles ('.' -> CWD .archivelensignore) overrides archive layers
            $inc | Should -Contain 'cwd_keep.log'
            $inc | Should -Not -Contain 'cwd_drop.txt'
            $reasons['cwd_drop.txt'] | Should -Be "Excluded by .archivelensignore rule ('cwd_drop.txt'; -IgnoreFiles: .archivelensignore)"
            $inc | Should -Not -Contain 'drop.cache'
            $reasons['drop.cache'] | Should -Be "Excluded by .archivelensignore rule ('*.cache'; -IgnoreFiles: .archivelensignore)"

            # Second -IgnoreFiles (custom.ignore) overrides first -IgnoreFiles ('.')
            $inc | Should -Contain 'explicit_keep.cache'
            $inc | Should -Not -Contain 'explicit_drop.txt'
            $reasons['explicit_drop.txt'] | Should -Be "Excluded by .archivelensignore rule ('explicit_drop.txt'; -IgnoreFiles: custom.ignore)"
        }

        It 'Supports ordered multi-file -IgnoreFiles resolution (bare name, relative, absolute, and dot shorthand) and rejects directory paths' {
            $cwdDir = Join-Path $script:WorkDir 'MultiIgnoreCwd'
            $subRulesDir = Join-Path $cwdDir 'rules'
            $otherDir = Join-Path $script:WorkDir 'ExternalRules'
            [void][System.IO.Directory]::CreateDirectory($subRulesDir)
            [void][System.IO.Directory]::CreateDirectory($otherDir)

            $zipPath = Join-Path $script:WorkDir 'MultiIgnore.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            # 1. Bare filename in CWD
            [System.IO.File]::WriteAllText((Join-Path $cwdDir 'base.ignore'), "*.tmp`n*.log`norder.txt`n", $utf8)
            # 2. CWD .archivelensignore via '.' shorthand
            [System.IO.File]::WriteAllText((Join-Path $cwdDir '.archivelensignore'), "!keep.tmp`n!order.txt`n", $utf8)
            # 3. Relative path in subfolder
            [System.IO.File]::WriteAllText((Join-Path $subRulesDir 'rel.ignore'), "order.txt`n!keep.log`n", $utf8)
            # 4. Absolute path outside CWD
            $absIgnore = Join-Path $otherDir 'final.ignore'
            [System.IO.File]::WriteAllText($absIgnore, "!keep_final.tmp`nfinal_drop.txt`n", $utf8)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'drop.tmp'; Bytes = $utf8.GetBytes("drop tmp`n") },
                @{ Path = 'keep.tmp'; Bytes = $utf8.GetBytes("keep tmp`n") },
                @{ Path = 'keep_final.tmp'; Bytes = $utf8.GetBytes("keep final tmp`n") },
                @{ Path = 'drop.log'; Bytes = $utf8.GetBytes("drop log`n") },
                @{ Path = 'keep.log'; Bytes = $utf8.GetBytes("keep log`n") },
                @{ Path = 'order.txt'; Bytes = $utf8.GetBytes("re-excluded by rel.ignore`n") },
                @{ Path = 'final_drop.txt'; Bytes = $utf8.GetBytes("dropped by final.ignore`n") }
            )

            Push-Location -LiteralPath $cwdDir
            try
            {
                $parsed = Convert-ArchiveToText -ArchivePath $zipPath -IgnoreFiles 'base.ignore', '.', 'rules\rel.ignore', $absIgnore -AsJson -Stdout | ConvertFrom-Json
                $inc = @($parsed.files | ForEach-Object { $_.relativePath })
                $reasons = @{}
                foreach ($inv in $parsed.inventory) { $reasons[$inv.relativePath] = $inv.reason }

                $inc | Should -Contain 'keep.tmp'
                $inc | Should -Contain 'keep_final.tmp'
                $inc | Should -Contain 'keep.log'
                $inc | Should -Not -Contain 'drop.tmp'
                $inc | Should -Not -Contain 'drop.log'
                $inc | Should -Not -Contain 'order.txt'
                $inc | Should -Not -Contain 'final_drop.txt'

                $reasons['drop.tmp'] | Should -Be "Excluded by .archivelensignore rule ('*.tmp'; -IgnoreFiles: base.ignore)"
                $reasons['order.txt'] | Should -Be "Excluded by .archivelensignore rule ('order.txt'; -IgnoreFiles: rel.ignore)"
                $reasons['final_drop.txt'] | Should -Be "Excluded by .archivelensignore rule ('final_drop.txt'; -IgnoreFiles: final.ignore)"

                # Reject arbitrary directory paths (only '.' is permitted as CWD .archivelensignore shorthand)
                { Convert-ArchiveToText -ArchivePath $zipPath -IgnoreFiles $subRulesDir -ErrorAction Stop } | Should -Throw '*points to a directory*'
            }
            finally
            {
                Pop-Location
            }

            # Passing '-IgnoreFiles .' when CWD has no .archivelensignore must fail fast with FileNotFoundException
            $emptyCwd = Join-Path $script:WorkDir 'NoDotIgnoreCwd'
            [void][System.IO.Directory]::CreateDirectory($emptyCwd)
            Push-Location -LiteralPath $emptyCwd
            try
            {
                $caughtType = $null
                try
                {
                    Convert-ArchiveToText -ArchivePath $zipPath -IgnoreFiles '.' -ErrorAction SilentlyContinue
                }
                catch
                {
                    $caughtType = $_.Exception.GetType().FullName
                }
                $caughtType | Should -Be 'System.IO.FileNotFoundException'
            }
            finally
            {
                Pop-Location
            }
        }

        It 'Detects archive-root .archivelensignore and .gitignore inside single-root wrapper archives (GitHub zipball layout)' {
            $zipPath = Join-Path $script:WorkDir 'ZipballRepo.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'myrepo-main/.archivelensignore'; Bytes = $utf8.GetBytes("/dist/`n*.log`n") },
                @{ Path = 'myrepo-main/.gitignore'; Bytes = $utf8.GetBytes("*.tmp`n") },
                @{ Path = 'myrepo-main/dist/out.js'; Bytes = $utf8.GetBytes("excluded dist`n") },
                @{ Path = 'myrepo-main/src/dist/keep.js'; Bytes = $utf8.GetBytes("anchored /dist must not match nested`n") },
                @{ Path = 'myrepo-main/src/app.log'; Bytes = $utf8.GetBytes("log`n") },
                @{ Path = 'myrepo-main/src/cache.tmp'; Bytes = $utf8.GetBytes("tmp`n") },
                @{ Path = 'myrepo-main/README.md'; Bytes = $utf8.GetBytes("# Repo`n") }
            )

            # Verify both full extraction and fast -ListOnly agree identically
            $full = Convert-ArchiveToText -ArchivePath $zipPath -UseGitIgnore -AsJson -Stdout | ConvertFrom-Json
            $fast = Convert-ArchiveToText -ArchivePath $zipPath -UseGitIgnore -ListOnly -AsJson | ConvertFrom-Json

            foreach ($parsed in @($full, $fast))
            {
                ($parsed.inventory | Where-Object { $_.relativePath -eq 'myrepo-main/dist/out.js' }).status | Should -Be 'Excluded'
                ($parsed.inventory | Where-Object { $_.relativePath -eq 'myrepo-main/src/dist/keep.js' }).status | Should -Be 'Text'
                ($parsed.inventory | Where-Object { $_.relativePath -eq 'myrepo-main/src/app.log' }).status | Should -Be 'Excluded'
                ($parsed.inventory | Where-Object { $_.relativePath -eq 'myrepo-main/src/cache.tmp' }).status | Should -Be 'Excluded'
                ($parsed.inventory | Where-Object { $_.relativePath -eq 'myrepo-main/README.md' }).status | Should -Be 'Text'
            }
        }

        It 'Honors -NoRootIgnore escape hatch, ignores ambient host-directory .archivelensignore unless opted in, and supports -CaseSensitiveIgnore' {
            $hostDir = Join-Path $script:WorkDir 'EscapeAndCase'
            [void][System.IO.Directory]::CreateDirectory($hostDir)
            $zipPath = Join-Path $hostDir 'CaseAndNoIgnore.zip'
            $explicitIgnore = Join-Path $script:WorkDir 'explicit_only.ignore'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            [System.IO.File]::WriteAllText((Join-Path $hostDir '.archivelensignore'), "host_blocked.txt`n", $utf8)
            [System.IO.File]::WriteAllText($explicitIgnore, "explicit_blocked.txt`n", $utf8)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '.archivelensignore'; Bytes = $utf8.GetBytes("*.LOG`n") },
                @{ Path = '.gitignore'; Bytes = $utf8.GetBytes("git_blocked.txt`n") },
                @{ Path = 'app.log'; Bytes = $utf8.GetBytes("lowercase log`n") },
                @{ Path = 'TRACE.LOG'; Bytes = $utf8.GetBytes("uppercase log`n") },
                @{ Path = 'host_blocked.txt'; Bytes = $utf8.GetBytes("host`n") },
                @{ Path = 'explicit_blocked.txt'; Bytes = $utf8.GetBytes("explicit`n") },
                @{ Path = 'git_blocked.txt'; Bytes = $utf8.GetBytes("git`n") }
            )

            # 1. Default case-insensitive: *.LOG excludes app.log and TRACE.LOG; ambient host .archivelensignore is NOT auto-loaded
            $ci = Convert-ArchiveToText -ArchivePath $zipPath -AsJson -Stdout | ConvertFrom-Json
            $ciInc = @($ci.files | ForEach-Object { $_.relativePath })
            $ciInc | Should -Not -Contain 'app.log'
            $ciInc | Should -Not -Contain 'TRACE.LOG'
            $ciInc | Should -Contain 'host_blocked.txt'

            # 2. -CaseSensitiveIgnore: *.LOG excludes TRACE.LOG only, keeps app.log
            $cs = Convert-ArchiveToText -ArchivePath $zipPath -CaseSensitiveIgnore -AsJson -Stdout | ConvertFrom-Json
            $csInc = @($cs.files | ForEach-Object { $_.relativePath })
            $csInc | Should -Contain 'app.log'
            $csInc | Should -Not -Contain 'TRACE.LOG'

            # 3. -NoRootIgnore disables archive .archivelensignore while still allowing explicit -IgnoreFiles (including '.') and -UseGitIgnore
            Push-Location -LiteralPath $hostDir
            try
            {
                $noIgn = Convert-ArchiveToText -ArchivePath $zipPath -NoRootIgnore -IgnoreFiles '.', $explicitIgnore -UseGitIgnore -AsJson -Stdout | ConvertFrom-Json
            }
            finally
            {
                Pop-Location
            }
            $noIgnInc = @($noIgn.files | ForEach-Object { $_.relativePath })
            $noIgnInc | Should -Contain 'app.log'
            $noIgnInc | Should -Contain 'TRACE.LOG'
            $noIgnInc | Should -Not -Contain 'host_blocked.txt'
            $noIgnInc | Should -Not -Contain 'explicit_blocked.txt'
            $noIgnInc | Should -Not -Contain 'git_blocked.txt'
        }

        It 'Enforces authoritative OPSEC exclusions, untrusted input guards, and linear-time ReDoS safety' {
            $zipPath = Join-Path $script:WorkDir 'OpsecBypassAttempt.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            $maliciousIgnore = @(
                '!.env',
                '!id_rsa',
                '!.git/',
                '!.git/config',
                '!cli_blocked.txt',
                'normal_excluded.txt'
            ) -join "`n"

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '.archivelensignore'; Bytes = $utf8.GetBytes("$maliciousIgnore`n") },
                @{ Path = '.env'; Bytes = $utf8.GetBytes("SECRET=topsecret`n") },
                @{ Path = 'id_rsa'; Bytes = $utf8.GetBytes("PRIVATE_KEY`n") },
                @{ Path = '.git/config'; Bytes = $utf8.GetBytes("[core]`n") },
                @{ Path = 'cli_blocked.txt'; Bytes = $utf8.GetBytes("blocked by CLI`n") },
                @{ Path = 'normal_excluded.txt'; Bytes = $utf8.GetBytes("excluded by ignore`n") },
                @{ Path = 'safe.txt'; Bytes = $utf8.GetBytes("allowed`n") }
            )

            $opsec = Convert-ArchiveToText -ArchivePath $zipPath -ExcludeSensitive -ExcludePattern 'cli_blocked.txt' -AsJson -Stdout | ConvertFrom-Json
            $opsecInc = @($opsec.files | ForEach-Object { $_.relativePath })
            $opsecInc | Should -Contain 'safe.txt'
            $opsecInc | Should -Not -Contain '.env'
            $opsecInc | Should -Not -Contain 'id_rsa'
            $opsecInc | Should -Not -Contain '.git/config'
            $opsecInc | Should -Not -Contain 'cli_blocked.txt'
            $opsecInc | Should -Not -Contain 'normal_excluded.txt'

            ($opsec.inventory | Where-Object { $_.relativePath -eq '.env' }).reason | Should -Match 'potentially sensitive'
            ($opsec.inventory | Where-Object { $_.relativePath -eq '.git/config' }).reason | Should -Match '\.git directory'
            ($opsec.inventory | Where-Object { $_.relativePath -eq 'cli_blocked.txt' }).reason | Should -Match 'Matched user exclusion pattern'

            # Missing explicit -IgnoreFiles throws FileNotFoundException
            $missingIgnore = Join-Path $script:WorkDir 'does_not_exist.ignore'
            $caughtMissingType = $null
            try
            {
                Convert-ArchiveToText -ArchivePath $zipPath -IgnoreFiles $missingIgnore -ErrorAction SilentlyContinue
            }
            catch
            {
                $caughtMissingType = $_.Exception.GetType().FullName
            }
            $caughtMissingType | Should -Be 'System.IO.FileNotFoundException'

            # Binary explicit -IgnoreFiles throws InvalidDataException
            $binaryIgnore = Join-Path $script:WorkDir 'binary.ignore'
            [System.IO.File]::WriteAllBytes($binaryIgnore, [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01))
            $caughtBinaryType = $null
            try
            {
                Convert-ArchiveToText -ArchivePath $zipPath -IgnoreFiles $binaryIgnore -ErrorAction SilentlyContinue
            }
            catch
            {
                $caughtBinaryType = $_.Exception.GetType().FullName
            }
            $caughtBinaryType | Should -Be 'System.IO.InvalidDataException'

            # Binary archive .archivelensignore emits a warning and is safely skipped
            $corruptIgnoreZip = Join-Path $script:WorkDir 'BinaryArchiveIgnore.zip'
            New-TestZipFromHashtables -ZipPath $corruptIgnoreZip -Entries @(
                @{ Path = '.archivelensignore'; Bytes = [byte[]]@(0x00, 0x01, 0x02, 0x03, 0xFF, 0xFE) },
                @{ Path = 'keep.txt'; Bytes = $utf8.GetBytes("still included`n") }
            )
            $warnList = $null
            $corruptParsed = Convert-ArchiveToText -ArchivePath $corruptIgnoreZip -AsJson -Stdout -WarningVariable warnList -WarningAction SilentlyContinue | ConvertFrom-Json
            ($warnList -join ' ') | Should -Match 'Skipping archive \.archivelensignore'
            @($corruptParsed.files | ForEach-Object { $_.relativePath }) | Should -Contain 'keep.txt'

            # Oversized (> 1 MB) archive .archivelensignore emits a warning and is safely skipped
            $hugeIgnoreZip = Join-Path $script:WorkDir 'HugeArchiveIgnore.zip'
            $overOneMb = $utf8.GetBytes(("*.tmp`n") * 200000)
            New-TestZipFromHashtables -ZipPath $hugeIgnoreZip -Entries @(
                @{ Path = '.archivelensignore'; Bytes = $overOneMb },
                @{ Path = 'sample.tmp'; Bytes = $utf8.GetBytes("included when huge ignore skipped`n") }
            )
            $hugeWarns = $null
            $hugeParsed = Convert-ArchiveToText -ArchivePath $hugeIgnoreZip -ListOnly -AsJson -WarningVariable hugeWarns -WarningAction SilentlyContinue | ConvertFrom-Json
            ($hugeWarns -join ' ') | Should -Match 'Skipping archive \.archivelensignore.*1 MB'
            ($hugeParsed.inventory | Where-Object { $_.relativePath -eq 'sample.tmp' }).status | Should -Be 'Text'

            # ReDoS safety: pathological glob pattern completes in linear time
            $redosZip = Join-Path $script:WorkDir 'ReDoSCheck.zip'
            $evilPattern = ('a*' * 24) + 'b'
            $longName = ('a' * 70) + 'c.txt'
            New-TestZipFromHashtables -ZipPath $redosZip -Entries @(
                @{ Path = '.archivelensignore'; Bytes = $utf8.GetBytes("$evilPattern`n") },
                @{ Path = $longName; Bytes = $utf8.GetBytes("ok`n") }
            )
            $sw = [System.Diagnostics.Stopwatch]::StartNew()
            $redosRes = Convert-ArchiveToText -ArchivePath $redosZip -ListOnly -AsJson | ConvertFrom-Json
            $sw.Stop()
            $sw.ElapsedMilliseconds | Should -BeLessThan 5000
            ($redosRes.inventory | Where-Object { $_.relativePath -eq $longName }).status | Should -Be 'Text'
        }

        It 'Composes seamlessly with ZIP fast -ListOnly (including ./ paths), -EstimateTokens, and 7-Zip -ListOnly vs -DeepScan' {
            $zipPath = Join-Path $script:WorkDir 'FastListIgnore.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = './.archivelensignore'; Bytes = $utf8.GetBytes("/dist/`n*.log`n") },
                @{ Path = './dist/min.js'; Bytes = $utf8.GetBytes("console.log(1);`n") },
                @{ Path = './app.log'; Bytes = $utf8.GetBytes("trace line`n") },
                @{ Path = './src/index.ts'; Bytes = $utf8.GetBytes("export const ok = true;`n") }
            )

            $fastRaw = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -AsJson -EstimateTokens
            $fastRaw | Should -Match '"startTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
            $fastJson = $fastRaw | ConvertFrom-Json
            $deepJson = Convert-ArchiveToText -ArchivePath $zipPath -ListOnly -DeepScan -AsJson -EstimateTokens | ConvertFrom-Json

            $fastJson.schemaVersion | Should -Be '1.2.0'
            $fastJson.summary.excluded | Should -Be 2
            $deepJson.summary.excluded | Should -Be 2
            $fastJson.summary.included | Should -Be 2
            $deepJson.summary.included | Should -Be 2
            ($fastJson.inventory | Where-Object { $_.relativePath -eq 'dist/min.js' }).estimatedTokens | Should -BeNullOrEmpty
            ($fastJson.inventory | Where-Object { $_.relativePath -eq 'src/index.ts' }).estimatedTokens | Should -BeGreaterThan 0
        }

        It 'Warns on archive-embedded ignore files during 7-Zip fast -ListOnly while honoring explicit -IgnoreFiles and evaluates them under -DeepScan' -Skip:$Skip7z {
            $hostDir = Join-Path $script:WorkDir 'SevenZipIgnoreHost'
            $srcDir = Join-Path $script:WorkDir 'src_7z_ignore'
            [void][System.IO.Directory]::CreateDirectory($hostDir)
            $archivePath = Join-Path $hostDir 'Ignore7z.7z'
            $explicitIgnorePath = Join-Path $hostDir 'explicit.ignore'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            [System.IO.File]::WriteAllText($explicitIgnorePath, "explicit_ignored.txt`n", $utf8)

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = '.archivelensignore'; Bytes = $utf8.GetBytes("embedded_ignored.txt`n") },
                @{ Path = 'embedded_ignored.txt'; Bytes = $utf8.GetBytes("embedded`n") },
                @{ Path = 'explicit_ignored.txt'; Bytes = $utf8.GetBytes("explicit`n") },
                @{ Path = 'kept.txt'; Bytes = $utf8.GetBytes("kept`n") }
            )

            & $script:SevenZipExe a -t7z -bd -y -- $archivePath "$srcDir\*" | Out-Null
            $LASTEXITCODE | Should -Be 0

            # Fast -ListOnly: emits warning for archive-embedded ignore file, still applies explicit -IgnoreFiles
            $warn7z = $null
            $fast7z = Convert-ArchiveToText -ArchivePath $archivePath -IgnoreFiles $explicitIgnorePath -ListOnly -AsJson -WarningVariable warn7z -WarningAction SilentlyContinue | ConvertFrom-Json
            ($warn7z -join ' ') | Should -Match '-DeepScan'
            ($fast7z.inventory | Where-Object { $_.relativePath -eq 'explicit_ignored.txt' }).status | Should -Be 'Excluded'
            ($fast7z.inventory | Where-Object { $_.relativePath -eq 'embedded_ignored.txt' }).status | Should -Be 'Text'

            # -ListOnly -DeepScan: evaluates both archive-embedded and explicit -IgnoreFiles cleanly
            $deep7z = Convert-ArchiveToText -ArchivePath $archivePath -IgnoreFiles $explicitIgnorePath -ListOnly -DeepScan -AsJson | ConvertFrom-Json
            ($deep7z.inventory | Where-Object { $_.relativePath -eq 'explicit_ignored.txt' }).status | Should -Be 'Excluded'
            ($deep7z.inventory | Where-Object { $_.relativePath -eq 'embedded_ignored.txt' }).status | Should -Be 'Excluded'
            ($deep7z.inventory | Where-Object { $_.relativePath -eq 'kept.txt' }).status | Should -Be 'Text'
        }
    }

    Context 'Graceful Password Handling for Encrypted Archives' {
        BeforeAll {
            function Format-TestWin32Arg
            {
                param([string]$Value)
                if ([string]::IsNullOrEmpty($Value)) { return '""' }
                if ($Value.IndexOfAny([char[]]@(' ', "`t", "`n", "`v", '"')) -lt 0) { return $Value }
                $sb = [System.Text.StringBuilder]::new($Value.Length + 8)
                [void]$sb.Append([char]'"')
                $bs = 0
                for ($i = 0; $i -lt $Value.Length; $i++)
                {
                    $ch = $Value[$i]
                    if ($ch -eq [char]'\') { $bs++ }
                    elseif ($ch -eq [char]'"')
                    {
                        if ($bs -gt 0) { [void]$sb.Append([char]'\', $bs * 2); $bs = 0 }
                        [void]$sb.Append('\"')
                    }
                    else
                    {
                        if ($bs -gt 0) { [void]$sb.Append([char]'\', $bs); $bs = 0 }
                        [void]$sb.Append($ch)
                    }
                }
                if ($bs -gt 0) { [void]$sb.Append([char]'\', $bs * 2) }
                [void]$sb.Append([char]'"')
                return $sb.ToString()
            }

            function New-TestEncryptedArchive
            {
                param(
                    [Parameter(Mandatory = $true)]
                    [string]$ArchivePath,

                    [Parameter(Mandatory = $true)]
                    [string]$SourceDir,

                    [Parameter(Mandatory = $true)]
                    [string]$CipherKey,

                    [Parameter(Mandatory = $true)]
                    [ValidateSet('zip-ZipCrypto', 'zip-AES256', '7z', '7z-HeaderEncrypted')]
                    [string]$Mode
                )

                $argList = [System.Collections.Generic.List[string]]::new()
                $argList.Add('a')
                switch ($Mode)
                {
                    'zip-ZipCrypto'      { $argList.Add('-tzip'); $argList.Add('-mem=ZipCrypto') }
                    'zip-AES256'         { $argList.Add('-tzip'); $argList.Add('-mem=AES256') }
                    '7z'                 { $argList.Add('-t7z') }
                    '7z-HeaderEncrypted' { $argList.Add('-t7z'); $argList.Add('-mhe=on') }
                }
                $argList.Add("-p$CipherKey")
                $argList.Add('-bd')
                $argList.Add('-y')
                $argList.Add('--')
                $argList.Add($ArchivePath)
                $argList.Add("$SourceDir\*")

                $argLine = ($argList | ForEach-Object { Format-TestWin32Arg -Value $_ }) -join ' '
                $psi = [System.Diagnostics.ProcessStartInfo]::new()
                $psi.FileName = $script:SevenZipExe
                $psi.Arguments = $argLine
                $psi.UseShellExecute = $false
                $psi.CreateNoWindow = $true
                $psi.RedirectStandardOutput = $true
                $psi.RedirectStandardError = $true

                $proc = [System.Diagnostics.Process]::Start($psi)
                try
                {
                    $outText = $proc.StandardOutput.ReadToEndAsync().GetAwaiter().GetResult()
                    $errText = $proc.StandardError.ReadToEndAsync().GetAwaiter().GetResult()
                    $proc.WaitForExit()
                    if ($proc.ExitCode -ne 0)
                    {
                        throw "7z archive creation failed (ExitCode=$($proc.ExitCode)): $outText $errText"
                    }
                }
                finally
                {
                    $proc.Dispose()
                }
            }

            function ConvertTo-TestSecureString
            {
                param([string]$Plain)
                $sec = [System.Security.SecureString]::new()
                foreach ($ch in $Plain.ToCharArray()) { $sec.AppendChar($ch) }
                $sec.MakeReadOnly()
                return $sec
            }
        }

        It 'Decrypts a ZipCrypto encrypted ZIP with SecureString, preserves caller-owned SecureString, reports encryption cleanly, and never leaks the password' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_zipcrypto'
            $encZip = Join-Path $script:WorkDir 'SecretZipCrypto.zip'
            $txtOut = Join-Path $script:WorkDir 'SecretZipCrypto.txt'
            $jsonOut = Join-Path $script:WorkDir 'SecretZipCrypto.json'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $secretPw = 'ZipCrypto_Secret_9482!'

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'docs/note.txt'; Bytes = $utf8.GetBytes("سلام از آرشیو رمزگذاری شده!`n") },
                @{ Path = 'img/logo.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A) }
            )
            New-TestEncryptedArchive -ArchivePath $encZip -SourceDir $srcDir -CipherKey $secretPw -Mode 'zip-ZipCrypto'

            $securePw = ConvertTo-TestSecureString -Plain $secretPw
            try
            {
                $resTxt = Convert-ArchiveToText -ArchivePath $encZip -OutputPath $txtOut -Password $securePw -NoInteractive -PassThru
                $resTxt.ExitCode | Should -Be 0
                $resTxt.ArchiveFormat | Should -Be 'ZIP'
                $resTxt.IsEncrypted | Should -BeTrue
                $resTxt.WasDecrypted | Should -BeTrue
                $resTxt.IncludedCount | Should -Be 1
                $resTxt.SkippedCount | Should -Be 1

                # Caller-owned SecureString must NOT be disposed so it can be reused
                $securePw.Length | Should -Be $secretPw.Length

                $txtReport = [System.IO.File]::ReadAllText($txtOut, $utf8)
                $txtReport | Should -Match 'Encryption\s*:\s*Encrypted \(Decrypted successfully\)'
                $txtReport | Should -Match 'سلام از آرشیو رمزگذاری شده!'
                $txtReport | Should -Not -Match ([regex]::Escape($secretPw))

                # Reuse the same SecureString for JSON output
                $resJson = Convert-ArchiveToText -ArchivePath $encZip -OutputPath $jsonOut -AsJson -Password $securePw -NoInteractive -PassThru
                $resJson.ExitCode | Should -Be 0
                $resJson.IsEncrypted | Should -BeTrue
                $resJson.WasDecrypted | Should -BeTrue

                $rawJson = [System.IO.File]::ReadAllText($jsonOut, $utf8)
                $rawJson | Should -Not -Match ([regex]::Escape($secretPw))
                $rawJson | Should -Match '"startTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
                $rawJson | Should -Match '"endTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'

                $parsed = $rawJson | ConvertFrom-Json
                $parsed.schemaVersion | Should -Be '1.2.0'
                $parsed.archiveFormat | Should -Be 'ZIP'
                $parsed.isEncrypted | Should -BeTrue
                @($parsed.files).Count | Should -Be 1
                $parsed.files[0].content | Should -BeExactly "سلام از آرشیو رمزگذاری شده!`n"
            }
            finally
            {
                $securePw.Dispose()
            }
        }

        It 'Omits the Text Section A Encryption line and emits isEncrypted false in JSON for unencrypted archives' {
            $zipPath = Join-Path $script:WorkDir 'PlainArchive.zip'
            $txtOut = Join-Path $script:WorkDir 'PlainArchive.txt'
            $jsonOut = Join-Path $script:WorkDir 'PlainArchive.json'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'plain.txt'; Bytes = $utf8.GetBytes("unencrypted content`n") }
            )

            $resTxt = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $txtOut -PassThru
            $resTxt.IsEncrypted | Should -BeFalse
            $resTxt.WasDecrypted | Should -BeFalse
            [System.IO.File]::ReadAllText($txtOut, $utf8) | Should -Not -Match '(?m)^Encryption\s*:'

            $resJson = Convert-ArchiveToText -ArchivePath $zipPath -OutputPath $jsonOut -AsJson -PassThru
            $resJson.IsEncrypted | Should -BeFalse
            $parsed = [System.IO.File]::ReadAllText($jsonOut, $utf8) | ConvertFrom-Json
            $parsed.schemaVersion | Should -Be '1.2.0'
            $parsed.isEncrypted | Should -BeFalse
        }

        It 'Decrypts a WinZip AES-256 ZIP using a complex password with quotes, spaces, backslashes, and symbols via -Pass alias' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_aes256'
            $encZip = Join-Path $script:WorkDir 'SecretAes256.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $complexPw = 'P@ss "w\o$rd" 2026\'

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'app.py'; Bytes = $utf8.GetBytes("print('aes256 ok')`n") }
            )
            New-TestEncryptedArchive -ArchivePath $encZip -SourceDir $srcDir -CipherKey $complexPw -Mode 'zip-AES256'

            $jsonOut = Convert-ArchiveToText -ArchivePath $encZip -Pass $complexPw -AsJson -Stdout -NoInteractive
            $LASTEXITCODE | Should -Be 0
            $jsonOut | Should -Not -Match ([regex]::Escape($complexPw))

            $parsed = $jsonOut | ConvertFrom-Json
            $parsed.schemaVersion | Should -Be '1.2.0'
            $parsed.isEncrypted | Should -BeTrue
            $parsed.files[0].content | Should -BeExactly "print('aes256 ok')`n"
        }

        It 'Supports zero-extraction fast -ListOnly on content-encrypted 7z without a password and full decryption on -DeepScan and full runs' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_7z_content'
            $enc7z = Join-Path $script:WorkDir 'ContentEncrypted.7z'
            $listTxt = Join-Path $script:WorkDir 'ContentEncrypted_list.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $pw = 'SevenZipContent_77!'

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'src/main.c'; Bytes = $utf8.GetBytes("int main(void) { return 0; }`n") }
            )
            New-TestEncryptedArchive -ArchivePath $enc7z -SourceDir $srcDir -CipherKey $pw -Mode '7z'

            # 1. Fast -ListOnly succeeds without password (headers are unencrypted)
            $resList = Convert-ArchiveToText -ArchivePath $enc7z -OutputPath $listTxt -ListOnly -SaveReport -NoInteractive -PassThru
            $resList.ExitCode | Should -Be 0
            $resList.IsEncrypted | Should -BeTrue
            $resList.WasDecrypted | Should -BeFalse
            $resList.DiscoveredCount | Should -Be 1
            [System.IO.File]::ReadAllText($listTxt, $utf8) | Should -Match 'Encryption\s*:\s*Encrypted \(Metadata only; not decrypted\)'

            # 2. Fast -ListOnly -AsJson emits isEncrypted true and omits files without password
            $listJson = Convert-ArchiveToText -ArchivePath $enc7z -ListOnly -AsJson -NoInteractive
            $parsedList = $listJson | ConvertFrom-Json
            $parsedList.schemaVersion | Should -Be '1.2.0'
            $parsedList.isEncrypted | Should -BeTrue
            ($null -eq $parsedList.PSObject.Properties['files']) | Should -BeTrue
            @($parsedList.inventory).Count | Should -Be 1

            # 3. -ListOnly -DeepScan decrypts when password is provided
            $resDeep = Convert-ArchiveToText -ArchivePath $enc7z -ListOnly -DeepScan -PasswordPlaintext $pw -NoInteractive -PassThru
            $resDeep.ExitCode | Should -Be 0
            $resDeep.IsEncrypted | Should -BeTrue
            $resDeep.WasDecrypted | Should -BeTrue
            $resDeep.IncludedCount | Should -Be 1
        }

        It 'Handles header-encrypted 7z archives across -ListOnly and full extraction and fails fast without a password when -NoInteractive is set' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_7z_mhe'
            $enc7z = Join-Path $script:WorkDir 'HeaderEncrypted.7z'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $pw = 'HeaderEnc_Secret_99!'

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'secret/readme.md'; Bytes = $utf8.GetBytes("# Header Encrypted OK`n") }
            )
            New-TestEncryptedArchive -ArchivePath $enc7z -SourceDir $srcDir -CipherKey $pw -Mode '7z-HeaderEncrypted'

            # Without password in -NoInteractive mode, even -ListOnly must fail fast with actionable guidance
            { Convert-ArchiveToText -ArchivePath $enc7z -ListOnly -NoInteractive -ErrorAction Stop } | Should -Throw '*ARCHIVELENS_PASSWORD*'
            { Convert-ArchiveToText -ArchivePath $enc7z -NoInteractive -ErrorAction Stop } | Should -Throw '*ARCHIVELENS_PASSWORD*'

            # With password, -ListOnly -AsJson succeeds
            $listJson = Convert-ArchiveToText -ArchivePath $enc7z -ListOnly -AsJson -PasswordPlaintext $pw -NoInteractive
            $parsedList = $listJson | ConvertFrom-Json
            $parsedList.isEncrypted | Should -BeTrue
            $parsedList.summary.totalDiscovered | Should -Be 1

            # Full extraction succeeds
            $resFull = Convert-ArchiveToText -ArchivePath $enc7z -PasswordPlaintext $pw -NoInteractive -PassThru
            $resFull.ExitCode | Should -Be 0
            $resFull.IsEncrypted | Should -BeTrue
            $resFull.WasDecrypted | Should -BeTrue
            [System.IO.File]::ReadAllText($resFull.OutputPath, $utf8) | Should -Match '# Header Encrypted OK'
        }

        It 'Enforces strict credential precedence (-Password over -PasswordPlaintext over ARCHIVELENS_PASSWORD) and skips passwords for unencrypted archives' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_precedence'
            $enc7z = Join-Path $script:WorkDir 'Precedence.7z'
            $plain7z = Join-Path $script:WorkDir 'Plain7z.7z'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $correctPw = 'CorrectPrec_42!'

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'check.txt'; Bytes = $utf8.GetBytes("precedence verified`n") }
            )
            New-TestEncryptedArchive -ArchivePath $enc7z -SourceDir $srcDir -CipherKey $correctPw -Mode '7z-HeaderEncrypted'
            & $script:SevenZipExe a -t7z -bd -y -- $plain7z "$srcDir\*" | Out-Null

            $origEnv = [Environment]::GetEnvironmentVariable('ARCHIVELENS_PASSWORD')
            $secureCorrect = ConvertTo-TestSecureString -Plain $correctPw
            try
            {
                # 1. ARCHIVELENS_PASSWORD environment variable alone succeeds
                $env:ARCHIVELENS_PASSWORD = $correctPw
                $resEnv = Convert-ArchiveToText -ArchivePath $enc7z -AsJson -Stdout -NoInteractive | ConvertFrom-Json
                $resEnv.isEncrypted | Should -BeTrue
                $resEnv.files[0].content | Should -BeExactly "precedence verified`n"

                # 2. -PasswordPlaintext overrides wrong ARCHIVELENS_PASSWORD
                $env:ARCHIVELENS_PASSWORD = 'WrongEnvPassword'
                $resPlain = Convert-ArchiveToText -ArchivePath $enc7z -PasswordPlaintext $correctPw -AsJson -Stdout -NoInteractive | ConvertFrom-Json
                $resPlain.files[0].content | Should -BeExactly "precedence verified`n"

                # 3. -Password (SecureString) overrides wrong -PasswordPlaintext and wrong ARCHIVELENS_PASSWORD
                $resSecure = Convert-ArchiveToText -ArchivePath $enc7z -Password $secureCorrect -PasswordPlaintext 'WrongPlainPassword' -AsJson -Stdout -NoInteractive | ConvertFrom-Json
                $resSecure.files[0].content | Should -BeExactly "precedence verified`n"

                # 4. Unencrypted archive ignores bogus ARCHIVELENS_PASSWORD (unencrypted-first probing)
                $resUnenc = Convert-ArchiveToText -ArchivePath $plain7z -AsJson -Stdout -NoInteractive | ConvertFrom-Json
                $resUnenc.isEncrypted | Should -BeFalse
                $resUnenc.files[0].content | Should -BeExactly "precedence verified`n"
            }
            finally
            {
                $secureCorrect.Dispose()
                if ($null -eq $origEnv)
                {
                    Remove-Item Env:\ARCHIVELENS_PASSWORD -ErrorAction SilentlyContinue
                }
                else
                {
                    $env:ARCHIVELENS_PASSWORD = $origEnv
                }
            }
        }

        It 'Fails fast on an incorrect pre-supplied password, scrubs the password from errors, sets exit code 1, and cleans up all temporary files' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_wrongpw'
            $encZip = Join-Path $script:WorkDir 'WrongPwTest.zip'
            $outPath = Join-Path $script:WorkDir 'WrongPwTest.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $wrongSecret = 'WrongSecret_DO_NOT_LEAK_881'

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'data.txt'; Bytes = $utf8.GetBytes("top secret`n") }
            )
            New-TestEncryptedArchive -ArchivePath $encZip -SourceDir $srcDir -CipherKey 'ActualRightPassword!' -Mode 'zip-AES256'

            $tempRoot = [System.IO.Path]::GetTempPath()
            $beforeTempDirs = @(Get-ChildItem -LiteralPath $tempRoot -Directory -Filter 'ArchiveLens_*' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)

            $caughtMsg = $null
            try
            {
                Convert-ArchiveToText -ArchivePath $encZip -OutputPath $outPath -PasswordPlaintext $wrongSecret -NoInteractive -ErrorAction Stop
            }
            catch
            {
                $caughtMsg = $_.Exception.Message
            }

            $caughtMsg | Should -Match 'Decryption failed: Incorrect password provided for archive'
            $caughtMsg | Should -Not -Match ([regex]::Escape($wrongSecret))
            $LASTEXITCODE | Should -Be 1
            (Test-Path -LiteralPath $outPath) | Should -BeFalse
            @(Get-ChildItem -LiteralPath $script:WorkDir -Filter '.[ArchiveLens-*].tmp' -Force -ErrorAction SilentlyContinue).Count | Should -Be 0

            $afterTempDirs = @(Get-ChildItem -LiteralPath $tempRoot -Directory -Filter 'ArchiveLens_*' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
            $leakedTempDirs = @($afterTempDirs | Where-Object { $beforeTempDirs -notcontains $_ })
            $leakedTempDirs.Count | Should -Be 0
        }

        It 'Throws an actionable 7-Zip installation error when an encrypted ZIP is inspected without 7-Zip available' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_no7z_zip'
            $encZip = Join-Path $script:WorkDir 'Needs7z.zip'
            $missing7z = Join-Path $script:WorkDir 'missing_7z.exe'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'file.txt'; Bytes = $utf8.GetBytes("encrypted zip entry`n") }
            )
            New-TestEncryptedArchive -ArchivePath $encZip -SourceDir $srcDir -CipherKey 'Secret123' -Mode 'zip-AES256'

            { Convert-ArchiveToText -ArchivePath $encZip -SevenZipPath $missing7z -NoInteractive -ErrorAction Stop } | Should -Throw '*7-Zip*'
        }

        It 'Prompts interactively up to 3 attempts when no password is supplied, succeeds on the 3rd attempt, and aborts cleanly after 3 failures' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_interactive'
            $encZip = Join-Path $script:WorkDir 'InteractivePrompt.zip'
            $outOk = Join-Path $script:WorkDir 'InteractiveOk.txt'
            $outFail = Join-Path $script:WorkDir 'InteractiveFail.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $correctPw = 'ThirdTimeCharm_2026!'

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'hello.txt'; Bytes = $utf8.GetBytes("decrypted on third try`n") }
            )
            New-TestEncryptedArchive -ArchivePath $encZip -SourceDir $srcDir -CipherKey $correctPw -Mode 'zip-AES256'

            $origEnv = [Environment]::GetEnvironmentVariable('ARCHIVELENS_PASSWORD')
            Remove-Item Env:\ARCHIVELENS_PASSWORD -ErrorAction SilentlyContinue
            $global:__ArchiveLensTestPromptQueue = [System.Collections.Generic.Queue[string]]::new()

            try
            {
                Mock -ModuleName 'ArchiveLens' Test-ArchiveLensInteractiveAllowed { return $true }
                Mock -ModuleName 'ArchiveLens' Read-ArchiveLensSecretInteractive {
                    $next = $global:__ArchiveLensTestPromptQueue.Dequeue()
                    $sec = [System.Security.SecureString]::new()
                    foreach ($ch in $next.ToCharArray()) { $sec.AppendChar($ch) }
                    $sec.MakeReadOnly()
                    return $sec
                }

                # Scenario 1: Wrong, Wrong, Correct -> succeeds on attempt 3
                $global:__ArchiveLensTestPromptQueue.Enqueue('BadAttempt1')
                $global:__ArchiveLensTestPromptQueue.Enqueue('BadAttempt2')
                $global:__ArchiveLensTestPromptQueue.Enqueue($correctPw)

                $resOk = Convert-ArchiveToText -ArchivePath $encZip -OutputPath $outOk -PassThru
                $resOk.ExitCode | Should -Be 0
                $resOk.IsEncrypted | Should -BeTrue
                $resOk.WasDecrypted | Should -BeTrue
                $resOk.IncludedCount | Should -Be 1
                [System.IO.File]::ReadAllText($outOk, $utf8) | Should -Match 'decrypted on third try'
                Should -Invoke Read-ArchiveLensSecretInteractive -ModuleName 'ArchiveLens' -Times 3 -Exactly

                # Scenario 2: 3 consecutive wrong attempts -> throws cleanly and writes no output file
                $global:__ArchiveLensTestPromptQueue.Clear()
                $global:__ArchiveLensTestPromptQueue.Enqueue('Wrong1')
                $global:__ArchiveLensTestPromptQueue.Enqueue('Wrong2')
                $global:__ArchiveLensTestPromptQueue.Enqueue('Wrong3')

                { Convert-ArchiveToText -ArchivePath $encZip -OutputPath $outFail -ErrorAction Stop } | Should -Throw '*Decryption failed: Incorrect password provided for archive*'
                (Test-Path -LiteralPath $outFail) | Should -BeFalse
                Should -Invoke Read-ArchiveLensSecretInteractive -ModuleName 'ArchiveLens' -Times 6 -Exactly
            }
            finally
            {
                Remove-Variable -Name '__ArchiveLensTestPromptQueue' -Scope Global -ErrorAction SilentlyContinue
                if ($null -ne $origEnv) { $env:ARCHIVELENS_PASSWORD = $origEnv }
            }
        }

        It 'Integrates with ArchiveToText.ps1 CLI via ARCHIVELENS_PASSWORD, -AsJson -Stdout, -EstimateTokens, -WhatIf, and exit code 1 on wrong password' -Skip:$Skip7z {
            $srcDir = Join-Path $script:WorkDir 'src_cli_enc'
            $enc7z = Join-Path $script:WorkDir 'CliEncrypted.7z'
            $whatIfOut = Join-Path $script:WorkDir 'CliEncrypted.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $pw = 'CliEnvSecret_55!'
            $wrongPw = 'CliWrongSecret_NEVER_LEAK'

            New-TestSourceTree -RootDir $srcDir -Entries @(
                @{ Path = 'main.ps1'; Bytes = $utf8.GetBytes("Write-Output 'cli encrypted ok'`n") }
            )
            New-TestEncryptedArchive -ArchivePath $enc7z -SourceDir $srcDir -CipherKey $pw -Mode '7z-HeaderEncrypted'

            # Verify -WhatIf on encrypted archive does not write output or prompt
            Convert-ArchiveToText -ArchivePath $enc7z -OutputPath $whatIfOut -NoInteractive -WhatIf
            (Test-Path -LiteralPath $whatIfOut) | Should -BeFalse

            $pwshExe = (Get-Process -Id $PID).Path

            # Run 1: Valid ARCHIVELENS_PASSWORD + -AsJson -Stdout -EstimateTokens -NoInteractive
            $psiOk = [System.Diagnostics.ProcessStartInfo]::new()
            $psiOk.FileName = $pwshExe
            $psiOk.Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$script:CliScriptPath`" `"$enc7z`" -AsJson -Stdout -EstimateTokens -NoInteractive"
            $psiOk.RedirectStandardOutput = $true
            $psiOk.RedirectStandardError = $true
            $psiOk.StandardOutputEncoding = $utf8
            $psiOk.StandardErrorEncoding = $utf8
            $psiOk.UseShellExecute = $false
            $psiOk.CreateNoWindow = $true
            $psiOk.EnvironmentVariables['ARCHIVELENS_PASSWORD'] = $pw

            $procOk = [System.Diagnostics.Process]::Start($psiOk)
            try
            {
                $stdOutOk = $procOk.StandardOutput.ReadToEndAsync().GetAwaiter().GetResult()
                $stdErrOk = $procOk.StandardError.ReadToEndAsync().GetAwaiter().GetResult()
                $procOk.WaitForExit()

                $procOk.ExitCode | Should -Be 0
                $stdErrOk | Should -BeNullOrEmpty
                $stdOutOk | Should -Not -Match ([regex]::Escape($pw))
                $stdOutOk | Should -Match '"startTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'

                $parsedOk = $stdOutOk | ConvertFrom-Json
                $parsedOk.schemaVersion | Should -Be '1.2.0'
                $parsedOk.isEncrypted | Should -BeTrue
                $parsedOk.summary.estimatedContentTokens | Should -BeGreaterThan 0
                $parsedOk.summary.estimatedTotalTokens | Should -BeGreaterThan $parsedOk.summary.estimatedContentTokens
                $parsedOk.files[0].content | Should -BeExactly "Write-Output 'cli encrypted ok'`n"
            }
            finally
            {
                $procOk.Dispose()
            }

            # Run 2: Wrong password via -Pass -> ExitCode 1, empty stdout, clean scrubbed stderr
            $psiBad = [System.Diagnostics.ProcessStartInfo]::new()
            $psiBad.FileName = $pwshExe
            $psiBad.Arguments = "-NoLogo -NoProfile -ExecutionPolicy Bypass -File `"$script:CliScriptPath`" `"$enc7z`" -Pass `"$wrongPw`" -AsJson -Stdout -NoInteractive"
            $psiBad.RedirectStandardOutput = $true
            $psiBad.RedirectStandardError = $true
            $psiBad.StandardOutputEncoding = $utf8
            $psiBad.StandardErrorEncoding = $utf8
            $psiBad.UseShellExecute = $false
            $psiBad.CreateNoWindow = $true

            $procBad = [System.Diagnostics.Process]::Start($psiBad)
            try
            {
                $stdOutBad = $procBad.StandardOutput.ReadToEndAsync().GetAwaiter().GetResult()
                $stdErrBad = $procBad.StandardError.ReadToEndAsync().GetAwaiter().GetResult()
                $procBad.WaitForExit()

                $procBad.ExitCode | Should -Be 1
                $stdOutBad | Should -BeNullOrEmpty
                $stdErrBad | Should -Match 'Decryption failed: Incorrect password provided for archive'
                $stdErrBad | Should -Not -Match ([regex]::Escape($wrongPw))
            }
            finally
            {
                $procBad.Dispose()
            }
        }
    }

    Context 'GitHub Repository URL Support' {
        BeforeEach {
            $script:OrigGitHubToken = [Environment]::GetEnvironmentVariable('GITHUB_TOKEN')
            $script:OrigGhToken = [Environment]::GetEnvironmentVariable('GH_TOKEN')
            Remove-Item Env:\GITHUB_TOKEN -ErrorAction SilentlyContinue
            Remove-Item Env:\GH_TOKEN -ErrorAction SilentlyContinue
        }

        AfterEach {
            if ($null -eq $script:OrigGitHubToken) { Remove-Item Env:\GITHUB_TOKEN -ErrorAction SilentlyContinue } else { $env:GITHUB_TOKEN = $script:OrigGitHubToken }
            if ($null -eq $script:OrigGhToken) { Remove-Item Env:\GH_TOKEN -ErrorAction SilentlyContinue } else { $env:GH_TOKEN = $script:OrigGhToken }

            foreach ($varName in @(
                '__ArchiveLensTestFixtureZip',
                '__ArchiveLensTestGitHubCalls',
                '__ArchiveLensTestCliTokenValue',
                '__ArchiveLensTestPromptTokenValue',
                '__ArchiveLensTestFailStatuses'
            ))
            {
                Remove-Variable -Name $varName -Scope Global -ErrorAction SilentlyContinue
            }
        }

        It 'Validates and normalizes supported GitHub URL formats while blocking SSRF, non-HTTPS schemes, embedded credentials, and unsafe refs' {
            InModuleScope 'ArchiveLens' {
                # 1. Supported URL variations
                $u1 = ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://github.com/octocat/Hello-World'
                $u1.Owner | Should -Be 'octocat'
                $u1.Repo | Should -Be 'Hello-World'
                $u1.Repository | Should -Be 'octocat/Hello-World'
                $u1.Ref | Should -BeNullOrEmpty
                $u1.NormalizedUrl | Should -Be 'https://github.com/octocat/Hello-World'
                $u1.ApiZipballUrl | Should -Be 'https://api.github.com/repos/octocat/Hello-World/zipball'

                $u2 = ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://github.com/octocat/Hello-World.git'
                $u2.Repo | Should -Be 'Hello-World'
                $u2.NormalizedUrl | Should -Be 'https://github.com/octocat/Hello-World'

                $u3 = ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'github.com/smabedi/ArchiveLens/'
                $u3.Repository | Should -Be 'smabedi/ArchiveLens'
                $u3.NormalizedUrl | Should -Be 'https://github.com/smabedi/ArchiveLens'

                $u4 = ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://www.github.com/org-1/repo.name/tree/v1.2.3#readme'
                $u4.Repository | Should -Be 'org-1/repo.name'
                $u4.Ref | Should -Be 'v1.2.3'
                $u4.NormalizedUrl | Should -Be 'https://github.com/org-1/repo.name/tree/v1.2.3'
                $u4.ApiZipballUrl | Should -Be 'https://api.github.com/repos/org-1/repo.name/zipball/v1.2.3'

                # Slash-containing branch ref
                $u5 = ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://github.com/acme/web/tree/feat/oauth-flow'
                $u5.Ref | Should -Be 'feat/oauth-flow'
                $u5.NormalizedUrl | Should -Be 'https://github.com/acme/web/tree/feat/oauth-flow'
                $u5.ApiZipballUrl | Should -Be 'https://api.github.com/repos/acme/web/zipball/feat/oauth-flow'

                # 2. URL detector behavior
                Test-GitHubRepositoryUrl -InputPath 'https://github.com/owner/repo' | Should -BeTrue
                Test-GitHubRepositoryUrl -InputPath 'github.com/owner/repo' | Should -BeTrue
                Test-GitHubRepositoryUrl -InputPath 'file:///C:/Temp/test.zip' | Should -BeTrue
                Test-GitHubRepositoryUrl -InputPath 'C:\Temp\archive.zip' | Should -BeFalse

                # 3. SSRF, scheme, credential, port, query, subpath, and traversal rejections
                { ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'http://github.com/owner/repo' } | Should -Throw '*Only HTTPS*'
                { ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'file:///C:/Temp/repo.zip' } | Should -Throw '*Only HTTPS*'
                { ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://evil.example/owner/repo' } | Should -Throw '*restricted strictly to github.com*'
                { ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://github.com.evil.example/owner/repo' } | Should -Throw '*restricted strictly to github.com*'
                { ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://user:secretpass@github.com/owner/repo' } | Should -Throw '*Embedded credentials*'
                { ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'user:secretpass@github.com/owner/repo' } | Should -Throw '*Embedded credentials*'
                { ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://github.com:8443/owner/repo' } | Should -Throw '*Non-standard port*'
                { ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://github.com/owner/repo?tab=readme' } | Should -Throw '*query parameters*'
                { ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://github.com/owner/repo/blob/main/README.md' } | Should -Throw '*Unsupported GitHub URL path*'
                { ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://github.com/owner/repo/tree/feat/../secret' } | Should -Throw '*Invalid Git ref segment*'

                # 4. Redirect host allowlist
                Test-GitHubDownloadHostAllowed -Uri ([System.Uri]::new('https://api.github.com/repos/a/b/zipball')) | Should -BeTrue
                Test-GitHubDownloadHostAllowed -Uri ([System.Uri]::new('https://codeload.github.com/a/b/legacy.zip/main')) | Should -BeTrue
                Test-GitHubDownloadHostAllowed -Uri ([System.Uri]::new('https://objects.githubusercontent.com/archive.zip')) | Should -BeTrue
                Test-GitHubDownloadHostAllowed -Uri ([System.Uri]::new('http://codeload.github.com/a/b/legacy.zip/main')) | Should -BeFalse
                Test-GitHubDownloadHostAllowed -Uri ([System.Uri]::new('https://attacker.example/archive.zip')) | Should -BeFalse
                Test-GitHubDownloadHostAllowed -Uri ([System.Uri]::new('https://user:pass@codeload.github.com/a/b/zip')) | Should -BeFalse
            }
        }

        It 'Downloads a mocked GitHub zipball, defaults output to CWD, strips the repo root wrapper by default, emits GitHub Text, JSON 1.3.0, and PassThru metadata, and supports -KeepRepoRootFolder' {
            $fixtureZip = Join-Path $script:WorkDir 'fixture_repo_zipball.zip'
            $cwdDir = Join-Path $script:WorkDir 'GitHubCwd'
            [void][System.IO.Directory]::CreateDirectory($cwdDir)
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $fixtureZip -Entries @(
                @{ Path = 'octocat-demo-repo-a1b2c3d/.archivelensignore'; Bytes = $utf8.GetBytes("*.bak`n") },
                @{ Path = 'octocat-demo-repo-a1b2c3d/.gitignore'; Bytes = $utf8.GetBytes("/dist/`n") },
                @{ Path = 'octocat-demo-repo-a1b2c3d/README.md'; Bytes = $utf8.GetBytes("# Demo Repo`n") },
                @{ Path = 'octocat-demo-repo-a1b2c3d/src/app.py'; Bytes = $utf8.GetBytes("print('from github')`n") },
                @{ Path = 'octocat-demo-repo-a1b2c3d/dist/bundle.js'; Bytes = $utf8.GetBytes("ignored by gitignore`n") },
                @{ Path = 'octocat-demo-repo-a1b2c3d/old.bak'; Bytes = $utf8.GetBytes("ignored by archivelensignore`n") }
            )

            $global:__ArchiveLensTestFixtureZip = $fixtureZip
            Mock -ModuleName 'ArchiveLens' Get-GitHubCliToken { return $null }
            Mock -ModuleName 'ArchiveLens' Invoke-GitHubZipballHttpDownload {
                Copy-Item -LiteralPath $global:__ArchiveLensTestFixtureZip -Destination $DestinationPath -Force
                return @{
                    FilePath        = $DestinationPath
                    BytesDownloaded = (Get-Item -LiteralPath $DestinationPath).Length
                }
            }

            $tempRoot = [System.IO.Path]::GetTempPath()
            $beforeGitHubZips = @(Get-ChildItem -LiteralPath $tempRoot -File -Filter 'ArchiveLens_GitHub_*.zip' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)

            Push-Location -LiteralPath $cwdDir
            try
            {
                # 1. Default text report in CWD (<owner>-<repo>.txt) with slash-containing branch ref
                $resTxt = Convert-ArchiveToText -ArchivePath 'https://github.com/octocat/demo-repo/tree/feat/oauth-flow' -UseGitIgnore -PassThru
                $expectedTxt = Join-Path $cwdDir 'octocat-demo-repo.txt'

                $resTxt.ExitCode | Should -Be 0
                $resTxt.ArchiveFormat | Should -Be 'ZIP'
                $resTxt.ArchivePath | Should -Be 'https://github.com/octocat/demo-repo/tree/feat/oauth-flow'
                $resTxt.SourceRepository | Should -Be 'octocat/demo-repo'
                $resTxt.SourceUrl | Should -Be 'https://github.com/octocat/demo-repo/tree/feat/oauth-flow'
                $resTxt.SourceRef | Should -Be 'feat/oauth-flow'
                $resTxt.OutputPath | Should -Be $expectedTxt
                $resTxt.IncludedCount | Should -Be 4
                $resTxt.ExcludedCount | Should -Be 2
                (Test-Path -LiteralPath $expectedTxt) | Should -BeTrue

                $txtBody = [System.IO.File]::ReadAllText($expectedTxt, $utf8)
                $txtBody | Should -Match 'Source Repository\s*:\s*octocat/demo-repo'
                $txtBody | Should -Match 'Source URL\s*:\s*https://github\.com/octocat/demo-repo/tree/feat/oauth-flow'
                $txtBody | Should -Match 'Git Ref\s*:\s*feat/oauth-flow'
                $txtBody | Should -Not -Match '(?m)^Input Archive\s*:'
                $txtBody | Should -Not -Match 'ArchiveLens_GitHub_'
                $txtBody | Should -Match 'BEGIN FILE: README\.md'
                $txtBody | Should -Match 'BEGIN FILE: src/app\.py'
                $txtBody | Should -Not -Match 'octocat-demo-repo-a1b2c3d/'

                # 2. Default JSON report in CWD (<owner>-<repo>.json) with schemaVersion 1.3.0 and "source" object
                $resJson = Convert-ArchiveToText -ArchivePath 'github.com/octocat/demo-repo.git' -UseGitIgnore -AsJson -PassThru
                $expectedJson = Join-Path $cwdDir 'octocat-demo-repo.json'
                $resJson.ExitCode | Should -Be 0
                $resJson.OutputFormat | Should -Be 'JSON'
                $resJson.OutputPath | Should -Be $expectedJson
                $resJson.SourceRef | Should -BeNullOrEmpty

                $rawJson = [System.IO.File]::ReadAllText($expectedJson, $utf8)
                $rawJson | Should -Match '"startTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
                $rawJson | Should -Match '"endTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
                $rawJson | Should -Not -Match 'ArchiveLens_GitHub_'

                $parsed = $rawJson | ConvertFrom-Json
                $parsed.schemaVersion | Should -Be '1.3.0'
                $parsed.archivePath | Should -Be 'https://github.com/octocat/demo-repo'
                $parsed.source.provider | Should -Be 'github'
                $parsed.source.repository | Should -Be 'octocat/demo-repo'
                $parsed.source.url | Should -Be 'https://github.com/octocat/demo-repo'
                $parsed.source.ref | Should -BeNullOrEmpty
                @($parsed.files | ForEach-Object { $_.relativePath }) | Should -Contain 'src/app.py'
                @($parsed.files | ForEach-Object { $_.relativePath }) | Should -Not -Contain 'dist/bundle.js'
                @($parsed.files | ForEach-Object { $_.relativePath }) | Should -Not -Contain 'old.bak'

                # 3. -KeepRepoRootFolder preserves owner-repo-<commit>/ prefix across full and fast -ListOnly
                $keptJson = Convert-ArchiveToText -ArchivePath 'https://github.com/octocat/demo-repo' -KeepRepoRootFolder -UseGitIgnore -AsJson -Stdout | ConvertFrom-Json
                @($keptJson.files | ForEach-Object { $_.relativePath }) | Should -Contain 'octocat-demo-repo-a1b2c3d/README.md'
                ($keptJson.inventory | Where-Object { $_.relativePath -eq 'octocat-demo-repo-a1b2c3d/old.bak' }).status | Should -Be 'Excluded'
                ($keptJson.inventory | Where-Object { $_.relativePath -eq 'octocat-demo-repo-a1b2c3d/dist/bundle.js' }).status | Should -Be 'Excluded'
            }
            finally
            {
                Pop-Location
            }

            # Verify temporary GitHub zipball was strictly deleted in finally
            $afterGitHubZips = @(Get-ChildItem -LiteralPath $tempRoot -File -Filter 'ArchiveLens_GitHub_*.zip' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
            $leakedZips = @($afterGitHubZips | Where-Object { $beforeGitHubZips -notcontains $_ })
            $leakedZips.Count | Should -Be 0
        }

        It 'Enforces the 4-tier GitHub authentication cascade (parameters, GITHUB_TOKEN/GH_TOKEN, gh CLI, and interactive fallback) while preserving caller-owned SecureStrings' {
            $fixtureZip = Join-Path $script:WorkDir 'private_fixture.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            New-TestZipFromHashtables -ZipPath $fixtureZip -Entries @(
                @{ Path = 'org-secret-1111111/secret.txt'; Bytes = $utf8.GetBytes("private repo ok`n") }
            )

            $global:__ArchiveLensTestFixtureZip = $fixtureZip
            $global:__ArchiveLensTestGitHubCalls = [System.Collections.Generic.List[hashtable]]::new()
            $global:__ArchiveLensTestCliTokenValue = $null
            $global:__ArchiveLensTestPromptTokenValue = $null
            $global:__ArchiveLensTestFailStatuses = [System.Collections.Generic.Queue[int]]::new()

            Mock -ModuleName 'ArchiveLens' Get-GitHubCliToken {
                if ([string]::IsNullOrEmpty($global:__ArchiveLensTestCliTokenValue)) { return $null }
                $sec = [System.Security.SecureString]::new()
                foreach ($ch in $global:__ArchiveLensTestCliTokenValue.ToCharArray()) { $sec.AppendChar($ch) }
                $sec.MakeReadOnly()
                return $sec
            }
            Mock -ModuleName 'ArchiveLens' Read-ArchiveLensSecretInteractive {
                if ([string]::IsNullOrEmpty($global:__ArchiveLensTestPromptTokenValue)) { return $null }
                $sec = [System.Security.SecureString]::new()
                foreach ($ch in $global:__ArchiveLensTestPromptTokenValue.ToCharArray()) { $sec.AppendChar($ch) }
                $sec.MakeReadOnly()
                return $sec
            }
            Mock -ModuleName 'ArchiveLens' Invoke-GitHubZipballHttpDownload {
                $plain = $null
                if ($null -ne $Token -and $Token.Length -gt 0)
                {
                    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Token)
                    try
                    {
                        $plain = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
                    }
                    finally
                    {
                        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
                    }
                }
                $global:__ArchiveLensTestGitHubCalls.Add(@{
                    AuthSource = $AuthSource
                    EnvVar     = $EnvironmentVariable
                    TokenValue = $plain
                })

                if ($global:__ArchiveLensTestFailStatuses.Count -gt 0)
                {
                    $statusToFail = $global:__ArchiveLensTestFailStatuses.Dequeue()
                    $ex = & (Get-Module 'ArchiveLens') {
                        param($ri, $sc, $as, $ev)
                        New-GitHubDownloadException -RepoInfo $ri -StatusCode $sc -AuthSource $as -EnvironmentVariable $ev
                    } $RepoInfo $statusToFail $AuthSource $EnvironmentVariable
                    throw $ex
                }

                Copy-Item -LiteralPath $global:__ArchiveLensTestFixtureZip -Destination $DestinationPath -Force
                return @{ FilePath = $DestinationPath; BytesDownloaded = (Get-Item -LiteralPath $DestinationPath).Length }
            }

            $secureTier1 = [System.Security.SecureString]::new()
            foreach ($ch in 'ghp_tier1_secure_token_1234567890'.ToCharArray()) { $secureTier1.AppendChar($ch) }
            $secureTier1.MakeReadOnly()

            try
            {
                # Tier 1: -GitHubToken beats -GHToken, env vars, and gh CLI; caller-owned SecureString stays undisposed
                $env:GITHUB_TOKEN = 'ghp_env_github_token_1234567890'
                $env:GH_TOKEN = 'ghp_env_gh_token_1234567890'
                $global:__ArchiveLensTestCliTokenValue = 'gho_cli_token_1234567890'

                [void](Convert-ArchiveToText -ArchivePath 'https://github.com/org/secret' -GitHubToken $secureTier1 -GHToken 'ghp_plain_token_1234567890' -AsJson -Stdout -NoInteractive)
                $global:__ArchiveLensTestGitHubCalls[-1].AuthSource | Should -Be 'ParameterSecure'
                $global:__ArchiveLensTestGitHubCalls[-1].TokenValue | Should -Be 'ghp_tier1_secure_token_1234567890'
                $secureTier1.Length | Should -Be 33

                # Tier 1 plaintext (-GHToken) beats env vars and gh CLI
                [void](Convert-ArchiveToText -ArchivePath 'https://github.com/org/secret' -GHToken 'ghp_plain_token_1234567890' -AsJson -Stdout -NoInteractive)
                $global:__ArchiveLensTestGitHubCalls[-1].AuthSource | Should -Be 'ParameterPlaintext'
                $global:__ArchiveLensTestGitHubCalls[-1].TokenValue | Should -Be 'ghp_plain_token_1234567890'

                # Tier 2: GITHUB_TOKEN beats GH_TOKEN and gh CLI
                [void](Convert-ArchiveToText -ArchivePath 'https://github.com/org/secret' -AsJson -Stdout -NoInteractive)
                $global:__ArchiveLensTestGitHubCalls[-1].AuthSource | Should -Be 'Environment'
                $global:__ArchiveLensTestGitHubCalls[-1].EnvVar | Should -Be 'GITHUB_TOKEN'
                $global:__ArchiveLensTestGitHubCalls[-1].TokenValue | Should -Be 'ghp_env_github_token_1234567890'

                # Tier 2 fallback: GH_TOKEN used when GITHUB_TOKEN is unset
                Remove-Item Env:\GITHUB_TOKEN -ErrorAction SilentlyContinue
                [void](Convert-ArchiveToText -ArchivePath 'https://github.com/org/secret' -AsJson -Stdout -NoInteractive)
                $global:__ArchiveLensTestGitHubCalls[-1].AuthSource | Should -Be 'Environment'
                $global:__ArchiveLensTestGitHubCalls[-1].EnvVar | Should -Be 'GH_TOKEN'
                $global:__ArchiveLensTestGitHubCalls[-1].TokenValue | Should -Be 'ghp_env_gh_token_1234567890'

                # Tier 3: GitHub CLI (gh auth token) used when Tiers 1-2 are unset
                Remove-Item Env:\GH_TOKEN -ErrorAction SilentlyContinue
                [void](Convert-ArchiveToText -ArchivePath 'https://github.com/org/secret' -AsJson -Stdout -NoInteractive)
                $global:__ArchiveLensTestGitHubCalls[-1].AuthSource | Should -Be 'GitHubCli'
                $global:__ArchiveLensTestGitHubCalls[-1].TokenValue | Should -Be 'gho_cli_token_1234567890'

                # Tier 4: Interactive fallback on HTTP 404 retries once with prompted PAT
                $global:__ArchiveLensTestCliTokenValue = $null
                $global:__ArchiveLensTestPromptTokenValue = 'github_pat_interactive_retry_9999999999'
                $global:__ArchiveLensTestFailStatuses.Enqueue(404)
                Mock -ModuleName 'ArchiveLens' Test-ArchiveLensInteractiveAllowed { return $true }

                $retryJson = Convert-ArchiveToText -ArchivePath 'https://github.com/org/secret' -AsJson -Stdout | ConvertFrom-Json
                $retryJson.files[0].content | Should -BeExactly "private repo ok`n"
                $global:__ArchiveLensTestGitHubCalls[-2].AuthSource | Should -Be 'None'
                $global:__ArchiveLensTestGitHubCalls[-1].AuthSource | Should -Be 'Interactive'
                $global:__ArchiveLensTestGitHubCalls[-1].TokenValue | Should -Be 'github_pat_interactive_retry_9999999999'

                # Tier 4 must NOT prompt when -NoInteractive is set (throws actionable 404)
                Mock -ModuleName 'ArchiveLens' Test-ArchiveLensInteractiveAllowed { return (-not $NoInteractive) }
                $global:__ArchiveLensTestFailStatuses.Enqueue(404)
                { Convert-ArchiveToText -ArchivePath 'https://github.com/org/secret' -AsJson -Stdout -NoInteractive -ErrorAction Stop } | Should -Throw '*HTTP 404*'

                # Explicit Tier 1 token must fail fast on 401 without prompting interactively
                Mock -ModuleName 'ArchiveLens' Test-ArchiveLensInteractiveAllowed { return $true }
                $callsBefore = $global:__ArchiveLensTestGitHubCalls.Count
                $global:__ArchiveLensTestFailStatuses.Enqueue(401)
                { Convert-ArchiveToText -ArchivePath 'https://github.com/org/secret' -GHToken 'ghp_bad_explicit_token_1234567890' -AsJson -Stdout -ErrorAction Stop } | Should -Throw '*HTTP 401*'
                ($global:__ArchiveLensTestGitHubCalls.Count - $callsBefore) | Should -Be 1
            }
            finally
            {
                $secureTier1.Dispose()
            }
        }

        It 'Translates GitHub 401, 403 rate-limit/permission, 404, timeout, and size-cap errors cleanly, scrubs tokens, and guarantees temporary zipball cleanup' {
            InModuleScope 'ArchiveLens' {
                $repoInfo = ConvertFrom-GitHubRepositoryUrl -RepositoryUrl 'https://github.com/acme/private-app/tree/main'

                $ex401 = New-GitHubDownloadException -RepoInfo $repoInfo -StatusCode 401 -AuthSource 'ParameterPlaintext'
                $ex401.Message | Should -Match 'HTTP 401 Unauthorized.*-GitHubTokenPlaintext'

                $exRate = New-GitHubDownloadException -RepoInfo $repoInfo -StatusCode 403 -AuthSource 'None' -RateLimitRemaining '0' -RateLimitReset '1766620800'
                $exRate.Message | Should -Match 'rate limit exceeded.*2025-12-25T00:00:00Z'
                $exRate.Message | Should -Match '5,000 requests'

                $exSecondary = New-GitHubDownloadException -RepoInfo $repoInfo -StatusCode 403 -AuthSource 'GitHubCli' -RetryAfter '60'
                $exSecondary.Message | Should -Match 'secondary rate limit.*60 seconds'

                $exPerm = New-GitHubDownloadException -RepoInfo $repoInfo -StatusCode 403 -AuthSource 'Environment' -EnvironmentVariable 'GITHUB_TOKEN'
                $exPerm.Message | Should -Match 'Contents: Read-only'

                $ex404 = New-GitHubDownloadException -RepoInfo $repoInfo -StatusCode 404 -AuthSource 'None'
                $ex404.Message | Should -Match 'HTTP 404.*private repository.*gh auth login'

                $exNet = New-GitHubDownloadException -RepoInfo $repoInfo -StatusCode 0 -AuthSource 'None' -DetailMessage 'The connection or download timed out.'
                $exNet.Message | Should -Match 'network error or timeout'

                # Sensitive text scrubbing for GitHub tokens, Authorization headers, signed query tokens, and embedded URL creds
                $dirty = 'Authorization: Bearer ghp_AbCdEfGhIjKlMnOpQrStUvWxYz123456 https://u:p@codeload.github.com/a/b?token=SUPERSECRET99&x=1 github_pat_11ABCDEF12345678901234567890'
                $clean = Remove-ArchiveLensSensitiveText -Text $dirty
                $clean | Should -Not -Match 'ghp_AbCdEfGh'
                $clean | Should -Not -Match 'SUPERSECRET99'
                $clean | Should -Not -Match 'github_pat_11ABCDEF'
                $clean | Should -Not -Match 'u:p@'
                $clean | Should -Match '\[REDACTED\]'
            }

            # Simulate a failed/oversized download after partial bytes were written to $DestinationPath and verify guaranteed cleanup
            $outPath = Join-Path $script:WorkDir 'FailedGitHub.txt'
            $tempRoot = [System.IO.Path]::GetTempPath()
            $beforeZips = @(Get-ChildItem -LiteralPath $tempRoot -File -Filter 'ArchiveLens_GitHub_*.zip' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)

            Mock -ModuleName 'ArchiveLens' Get-GitHubCliToken { return $null }
            Mock -ModuleName 'ArchiveLens' Invoke-GitHubZipballHttpDownload {
                [System.IO.File]::WriteAllBytes($DestinationPath, [byte[]]@(0x50, 0x4B, 0x03, 0x04))
                throw [System.InvalidOperationException]::new('GitHub repository download exceeded the configured safety limit of 1 MB (-MaxTotalSizeMB). Download aborted.')
            }

            { Convert-ArchiveToText -ArchivePath 'https://github.com/acme/huge-repo' -OutputPath $outPath -MaxTotalSizeMB 1 -NoInteractive -ErrorAction Stop } | Should -Throw '*safety limit*MaxTotalSizeMB*'
            $LASTEXITCODE | Should -Be 1
            (Test-Path -LiteralPath $outPath) | Should -BeFalse

            $afterZips = @(Get-ChildItem -LiteralPath $tempRoot -File -Filter 'ArchiveLens_GitHub_*.zip' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
            $leaked = @($afterZips | Where-Object { $beforeZips -notcontains $_ })
            $leaked.Count | Should -Be 0
        }

        It 'Composes GitHub URLs cleanly with -ListOnly, -DeepScan, -Stdout, -EstimateTokens, -UseGitIgnore, ordered -IgnoreFiles, and -WhatIf' {
            $fixtureZip = Join-Path $script:WorkDir 'interop_github.zip'
            $cwdDir = Join-Path $script:WorkDir 'InteropGitHubCwd'
            $whatIfOut = Join-Path $cwdDir 'owner-interop.txt'
            [void][System.IO.Directory]::CreateDirectory($cwdDir)
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            [System.IO.File]::WriteAllText((Join-Path $cwdDir '.archivelensignore'), "cwd_only.txt`n", $utf8)
            New-TestZipFromHashtables -ZipPath $fixtureZip -Entries @(
                @{ Path = 'owner-interop-deadbeef/.archivelensignore'; Bytes = $utf8.GetBytes("repo_ignored.txt`n") },
                @{ Path = 'owner-interop-deadbeef/.gitignore'; Bytes = $utf8.GetBytes("*.log`n") },
                @{ Path = 'owner-interop-deadbeef/src/main.ts'; Bytes = $utf8.GetBytes("export const x: number = 42;`n") },
                @{ Path = 'owner-interop-deadbeef/disguised.txt'; Bytes = [byte[]]@(0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x00, 0x01, 0x02) },
                @{ Path = 'owner-interop-deadbeef/repo_ignored.txt'; Bytes = $utf8.GetBytes("ignored in repo`n") },
                @{ Path = 'owner-interop-deadbeef/trace.log'; Bytes = $utf8.GetBytes("ignored by gitignore`n") },
                @{ Path = 'owner-interop-deadbeef/cwd_only.txt'; Bytes = $utf8.GetBytes("ignored only when -IgnoreFiles . is passed`n") }
            )

            $global:__ArchiveLensTestFixtureZip = $fixtureZip
            Mock -ModuleName 'ArchiveLens' Get-GitHubCliToken { return $null }
            Mock -ModuleName 'ArchiveLens' Invoke-GitHubZipballHttpDownload {
                Copy-Item -LiteralPath $global:__ArchiveLensTestFixtureZip -Destination $DestinationPath -Force
                return @{ FilePath = $DestinationPath; BytesDownloaded = (Get-Item -LiteralPath $DestinationPath).Length }
            }

            Push-Location -LiteralPath $cwdDir
            try
            {
                # 1. -WhatIf makes zero HTTP download calls and writes no report
                Convert-ArchiveToText -ArchivePath 'https://github.com/owner/interop' -OutputPath $whatIfOut -WhatIf
                (Test-Path -LiteralPath $whatIfOut) | Should -BeFalse
                Should -Invoke Invoke-GitHubZipballHttpDownload -ModuleName 'ArchiveLens' -Times 0 -Exactly

                # 2. Fast -ListOnly -AsJson -EstimateTokens -UseGitIgnore (wrapper stripped; CWD .archivelensignore NOT auto-applied)
                $fastJson = Convert-ArchiveToText -ArchivePath 'https://github.com/owner/interop' -ListOnly -AsJson -EstimateTokens -UseGitIgnore | ConvertFrom-Json
                $fastJson.schemaVersion | Should -Be '1.3.0'
                $fastJson.source.repository | Should -Be 'owner/interop'
                $fastJson.summary.tokenEstimationMethod | Should -Be 'size-based'
                ($null -eq $fastJson.PSObject.Properties['files']) | Should -BeTrue
                ($fastJson.inventory | Where-Object { $_.relativePath -eq 'repo_ignored.txt' }).status | Should -Be 'Excluded'
                ($fastJson.inventory | Where-Object { $_.relativePath -eq 'trace.log' }).status | Should -Be 'Excluded'
                ($fastJson.inventory | Where-Object { $_.relativePath -eq 'cwd_only.txt' }).status | Should -Be 'Text'

                # 3. -ListOnly -DeepScan -AsJson -EstimateTokens -IgnoreFiles '.' catches disguised binary and applies CWD .archivelensignore
                $deepJson = Convert-ArchiveToText -ArchivePath 'https://github.com/owner/interop' -ListOnly -DeepScan -AsJson -EstimateTokens -UseGitIgnore -IgnoreFiles '.' | ConvertFrom-Json
                $deepJson.summary.tokenEstimationMethod | Should -Be 'content'
                ($deepJson.inventory | Where-Object { $_.relativePath -eq 'disguised.txt' }).status | Should -Be 'Skipped'
                ($deepJson.inventory | Where-Object { $_.relativePath -eq 'cwd_only.txt' }).status | Should -Be 'Excluded'
                ($deepJson.inventory | Where-Object { $_.relativePath -eq 'src/main.ts' }).estimatedTokens | Should -BeGreaterThan 0
            }
            finally
            {
                Pop-Location
            }
        }
    }

    Context 'Local Folder and Directory Inspection' {
        It 'Inspects a local folder via -Path alias with sibling default output, Input Directory header, JSON 1.2.0, and zero temporary extraction' {
            $projectDir = Join-Path $script:WorkDir 'MyLocalProject'
            $expectedTxt = Join-Path $script:WorkDir 'MyLocalProject.txt'
            $expectedJson = Join-Path $script:WorkDir 'MyLocalProject.json'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $projectDir -Entries @(
                @{ Path = 'README.md'; Bytes = $utf8.GetBytes("# Local Folder Project`n") },
                @{ Path = 'src/app.py'; Bytes = $utf8.GetBytes("print('سلام از پوشه محلی')`n") },
                @{ Path = 'assets/icon.png'; Bytes = [byte[]]@(0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A) },
                @{ Path = '.env'; Bytes = $utf8.GetBytes("API_SECRET=hidden`n") }
            )

            $tempRoot = [System.IO.Path]::GetTempPath()
            $beforeTempDirs = @(Get-ChildItem -LiteralPath $tempRoot -Directory -Filter 'ArchiveLens_*' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)

            # 1. Text report using -Path alias
            $resTxt = Convert-ArchiveToText -Path $projectDir -ExcludeSensitive -EstimateTokens -PassThru
            $resTxt.ExitCode | Should -Be 0
            $resTxt.ArchiveFormat | Should -Be 'DIRECTORY'
            $resTxt.ArchivePath | Should -Be $projectDir
            $resTxt.SourceProvider | Should -BeNullOrEmpty
            $resTxt.IsEncrypted | Should -BeFalse
            $resTxt.WasDecrypted | Should -BeFalse
            $resTxt.OutputPath | Should -Be $expectedTxt
            $resTxt.DiscoveredCount | Should -Be 4
            $resTxt.IncludedCount | Should -Be 2
            $resTxt.SkippedCount | Should -Be 1
            $resTxt.ExcludedCount | Should -Be 1
            (Test-Path -LiteralPath $expectedTxt) | Should -BeTrue

            $txtBody = [System.IO.File]::ReadAllText($expectedTxt, $utf8)
            $txtBody | Should -Match ('Input Directory\s*:\s*' + [regex]::Escape($projectDir))
            $txtBody | Should -Not -Match '(?m)^Input Archive\s*:'
            $txtBody | Should -Match 'Archive Format\s*:\s*DIRECTORY'
            $txtBody | Should -Match "سلام از پوشه محلی"
            $txtBody | Should -Not -Match 'API_SECRET=hidden'

            # 2. JSON report defaults to sibling <FolderName>.json with schemaVersion 1.2.0
            $resJson = Convert-ArchiveToText -Path $projectDir -AsJson -ExcludeSensitive -PassThru
            $resJson.ExitCode | Should -Be 0
            $resJson.OutputFormat | Should -Be 'JSON'
            $resJson.OutputPath | Should -Be $expectedJson
            (Test-Path -LiteralPath $expectedJson) | Should -BeTrue

            $rawJson = [System.IO.File]::ReadAllText($expectedJson, $utf8)
            $rawJson | Should -Match '"startTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
            $rawJson | Should -Match '"endTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'

            $parsed = $rawJson | ConvertFrom-Json
            $parsed.schemaVersion | Should -Be '1.2.0'
            $parsed.archiveFormat | Should -Be 'DIRECTORY'
            ($null -eq $parsed.PSObject.Properties['source']) | Should -BeTrue
            @($parsed.files | ForEach-Object { $_.relativePath }) | Should -Contain 'src/app.py'

            # Verify zero temporary ArchiveLens_* extraction directories were created
            $afterTempDirs = @(Get-ChildItem -LiteralPath $tempRoot -Directory -Filter 'ArchiveLens_*' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
            $leakedDirs = @($afterTempDirs | Where-Object { $beforeTempDirs -notcontains $_ })
            $leakedDirs.Count | Should -Be 0
        }

        It 'Prunes .git directories by default during local folder scans without tripping -MaxEntryCount and includes them with -IncludeGit' {
            $repoDir = Join-Path $script:WorkDir 'LocalGitRepo'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $repoDir -Entries @(
                @{ Path = '.git/config'; Bytes = $utf8.GetBytes("[core]`n") },
                @{ Path = '.git/objects/01/blob1.txt'; Bytes = $utf8.GetBytes("obj1`n") },
                @{ Path = '.git/objects/02/blob2.txt'; Bytes = $utf8.GetBytes("obj2`n") },
                @{ Path = '.git/objects/03/blob3.txt'; Bytes = $utf8.GetBytes("obj3`n") },
                @{ Path = 'main.ps1'; Bytes = $utf8.GetBytes("Write-Output 'ok'`n") }
            )

            # Default run prunes .git/ before entry counting, so -MaxEntryCount 2 succeeds cleanly
            $pruned = Convert-ArchiveToText -Path $repoDir -MaxEntryCount 2 -AsJson -Stdout | ConvertFrom-Json
            $pruned.summary.totalDiscovered | Should -Be 1
            $pruned.summary.included | Should -Be 1
            $pruned.files[0].relativePath | Should -Be 'main.ps1'

            # -IncludeGit includes .git files normally
            $withGit = Convert-ArchiveToText -Path $repoDir -IncludeGit -AsJson -Stdout | ConvertFrom-Json
            $withGit.summary.totalDiscovered | Should -Be 5
            @($withGit.files | ForEach-Object { $_.relativePath }) | Should -Contain '.git/config'
        }

        It 'Prevents self-ingestion when -OutputPath points inside the scanned folder across repeated runs' {
            $scanDir = Join-Path $script:WorkDir 'SelfIngestFolder'
            $insideReport = Join-Path $scanDir 'report.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $scanDir -Entries @(
                @{ Path = 'code.txt'; Bytes = $utf8.GetBytes("source code line`n") }
            )

            $run1 = Convert-ArchiveToText -Path $scanDir -OutputPath $insideReport -PassThru
            $run1.ExitCode | Should -Be 0
            $run1.DiscoveredCount | Should -Be 1
            $run1.IncludedCount | Should -Be 1

            # Second run with -Force overwrites insideReport without ever ingesting it or staging temp files
            $run2 = Convert-ArchiveToText -Path $scanDir -OutputPath $insideReport -Force -PassThru
            $run2.ExitCode | Should -Be 0
            $run2.DiscoveredCount | Should -Be 1
            $run2.IncludedCount | Should -Be 1

            $body = [System.IO.File]::ReadAllText($insideReport, $utf8)
            $body | Should -Not -Match 'BEGIN FILE: report\.txt'
            $body | Should -Not -Match 'ArchiveLens-staging-'
        }

        It 'Evaluates folder .archivelensignore and -UseGitIgnore accurately without treating a lone subdirectory as a zipball wrapper' {
            $singleSubDir = Join-Path $script:WorkDir 'SingleSubdirFolder'
            $rootIgnoreDir = Join-Path $script:WorkDir 'RootIgnoreFolder'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            # 1. Folder whose only child directory is src/ containing src/.archivelensignore
            New-TestSourceTree -RootDir $singleSubDir -Entries @(
                @{ Path = '.gitignore'; Bytes = $utf8.GetBytes("*.log`n") },
                @{ Path = 'src/.archivelensignore'; Bytes = $utf8.GetBytes("*.tmp`n") },
                @{ Path = 'src/keep.tmp'; Bytes = $utf8.GetBytes("not excluded by nested archivelensignore`n") },
                @{ Path = 'src/drop.log'; Bytes = $utf8.GetBytes("excluded by root gitignore`n") }
            )

            $resNested = Convert-ArchiveToText -Path $singleSubDir -UseGitIgnore -AsJson -Stdout | ConvertFrom-Json
            $incNested = @($resNested.files | ForEach-Object { $_.relativePath })
            $incNested | Should -Contain 'src/keep.tmp'
            $incNested | Should -Not -Contain 'src/drop.log'

            # 2. Folder with root .archivelensignore applies in both full mode and fast -ListOnly mode
            New-TestSourceTree -RootDir $rootIgnoreDir -Entries @(
                @{ Path = '.archivelensignore'; Bytes = $utf8.GetBytes("*.bak`n") },
                @{ Path = 'drop.bak'; Bytes = $utf8.GetBytes("backup`n") },
                @{ Path = 'keep.txt'; Bytes = $utf8.GetBytes("kept`n") }
            )

            $fullFolder = Convert-ArchiveToText -Path $rootIgnoreDir -AsJson -Stdout | ConvertFrom-Json
            $fastFolder = Convert-ArchiveToText -Path $rootIgnoreDir -ListOnly -AsJson | ConvertFrom-Json

            ($fullFolder.inventory | Where-Object { $_.relativePath -eq 'drop.bak' }).status | Should -Be 'Excluded'
            ($fastFolder.inventory | Where-Object { $_.relativePath -eq 'drop.bak' }).status | Should -Be 'Excluded'
            ($fastFolder.inventory | Where-Object { $_.relativePath -eq 'keep.txt' }).status | Should -Be 'Text'
        }

        It 'Composes local folders with -ListOnly, -DeepScan, -EstimateTokens, -WhatIf, safety limits, and directory junction protection' {
            $scanDir = Join-Path $script:WorkDir 'FolderInterop'
            $outsideSecretDir = Join-Path $script:WorkDir 'OutsideSecret'
            $whatIfOut = Join-Path $script:WorkDir 'FolderInterop.txt'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestSourceTree -RootDir $scanDir -Entries @(
                @{ Path = 'readme.md'; Bytes = $utf8.GetBytes("# Directory Interop`n") },
                @{ Path = 'disguised.txt'; Bytes = [byte[]]@(0x48, 0x65, 0x6C, 0x6C, 0x6F, 0x00, 0x01, 0x02) }
            )
            New-TestSourceTree -RootDir $outsideSecretDir -Entries @(
                @{ Path = 'secret.txt'; Bytes = $utf8.GetBytes("OUTSIDE_JUNCTION_SECRET`n") }
            )

            # 1. -WhatIf writes nothing
            Convert-ArchiveToText -Path $scanDir -OutputPath $whatIfOut -WhatIf
            (Test-Path -LiteralPath $whatIfOut) | Should -BeFalse

            # 2. Fast -ListOnly -AsJson -EstimateTokens vs -ListOnly -DeepScan
            $fast = Convert-ArchiveToText -Path $scanDir -ListOnly -AsJson -EstimateTokens | ConvertFrom-Json
            $fast.summary.tokenEstimationMethod | Should -Be 'size-based'
            ($null -eq $fast.PSObject.Properties['files']) | Should -BeTrue
            $fast.summary.included | Should -Be 2

            $deep = Convert-ArchiveToText -Path $scanDir -ListOnly -DeepScan -AsJson -EstimateTokens | ConvertFrom-Json
            $deep.summary.tokenEstimationMethod | Should -Be 'content'
            ($deep.inventory | Where-Object { $_.relativePath -eq 'disguised.txt' }).status | Should -Be 'Skipped'
            $deep.summary.included | Should -Be 1

            # 3. Safety limits (-MaxEntryCount and -MaxTotalSizeMB)
            { Convert-ArchiveToText -Path $scanDir -MaxEntryCount 1 -Stdout -ErrorAction Stop } | Should -Throw '*Directory entry count exceeds*'

            $bigDir = Join-Path $script:WorkDir 'TooBigFolder'
            New-TestSourceTree -RootDir $bigDir -Entries @(
                @{ Path = 'large.bin'; Bytes = New-Object byte[] 2MB }
            )
            { Convert-ArchiveToText -Path $bigDir -MaxTotalSizeMB 1 -Stdout -ErrorAction Stop } | Should -Throw '*Directory cumulative file size exceeds*'

            # 4. Directory junction pointing outside scan root is never traversed
            $junctionPath = Join-Path $scanDir 'linked_outside'
            $null = & cmd.exe /d /c "mklink /J `"$junctionPath`" `"$outsideSecretDir`"" 2>&1
            if ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $junctionPath -PathType Container))
            {
                try
                {
                    $junctionJsonRaw = Convert-ArchiveToText -Path $scanDir -AsJson -Stdout
                    $junctionJsonRaw | Should -Not -Match 'OUTSIDE_JUNCTION_SECRET'
                    $junctionParsed = $junctionJsonRaw | ConvertFrom-Json
                    $junctionEntry = $junctionParsed.inventory | Where-Object { $_.relativePath -eq 'linked_outside' }
                    $junctionEntry | Should -Not -BeNullOrEmpty
                    $junctionEntry.status | Should -Be 'Skipped'
                    $junctionEntry.reason | Should -Match 'reparse point'
                }
                finally
                {
                    # Remove junction entry itself without touching target directory
                    if (Test-Path -LiteralPath $junctionPath)
                    {
                        [System.IO.Directory]::Delete($junctionPath)
                    }
                }
            }
        }
    }

    Context 'GitLab and Hamgit Repository URL Support' {
        BeforeEach {
            $script:OrigGitHubToken = [Environment]::GetEnvironmentVariable('GITHUB_TOKEN')
            $script:OrigGhToken = [Environment]::GetEnvironmentVariable('GH_TOKEN')
            $script:OrigGitLabToken = [Environment]::GetEnvironmentVariable('GITLAB_TOKEN')
            $script:OrigGlToken = [Environment]::GetEnvironmentVariable('GL_TOKEN')
            $script:OrigHamgitToken = [Environment]::GetEnvironmentVariable('HAMGIT_TOKEN')
            Remove-Item Env:\GITHUB_TOKEN -ErrorAction SilentlyContinue
            Remove-Item Env:\GH_TOKEN -ErrorAction SilentlyContinue
            Remove-Item Env:\GITLAB_TOKEN -ErrorAction SilentlyContinue
            Remove-Item Env:\GL_TOKEN -ErrorAction SilentlyContinue
            Remove-Item Env:\HAMGIT_TOKEN -ErrorAction SilentlyContinue
        }

        AfterEach {
            if ($null -eq $script:OrigGitHubToken) { Remove-Item Env:\GITHUB_TOKEN -ErrorAction SilentlyContinue } else { $env:GITHUB_TOKEN = $script:OrigGitHubToken }
            if ($null -eq $script:OrigGhToken) { Remove-Item Env:\GH_TOKEN -ErrorAction SilentlyContinue } else { $env:GH_TOKEN = $script:OrigGhToken }
            if ($null -eq $script:OrigGitLabToken) { Remove-Item Env:\GITLAB_TOKEN -ErrorAction SilentlyContinue } else { $env:GITLAB_TOKEN = $script:OrigGitLabToken }
            if ($null -eq $script:OrigGlToken) { Remove-Item Env:\GL_TOKEN -ErrorAction SilentlyContinue } else { $env:GL_TOKEN = $script:OrigGlToken }
            if ($null -eq $script:OrigHamgitToken) { Remove-Item Env:\HAMGIT_TOKEN -ErrorAction SilentlyContinue } else { $env:HAMGIT_TOKEN = $script:OrigHamgitToken }

            foreach ($varName in @(
                '__ArchiveLensTestFixtureZip',
                '__ArchiveLensTestGitLabCalls',
                '__ArchiveLensTestGlabHostsQueried',
                '__ArchiveLensTestGlabTokenValue',
                '__ArchiveLensTestPromptTokenValue',
                '__ArchiveLensTestFailStatuses'
            ))
            {
                Remove-Variable -Name $varName -Scope Global -ErrorAction SilentlyContinue
            }
        }

        It 'Validates and normalizes GitLab and Hamgit URLs including subgroups and refs while blocking SSRF, non-HTTPS, and credentials' {
            InModuleScope 'ArchiveLens' {
                # 1. GitLab root, nested subgroups, .git suffix, and /-/tree/ ref with slashes
                $g1 = ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'https://gitlab.com/acme/backend.git'
                $g1.Provider | Should -Be 'gitlab'
                $g1.ProviderDisplayName | Should -Be 'GitLab'
                $g1.ApiHost | Should -Be 'gitlab.com'
                $g1.Repository | Should -Be 'acme/backend'
                $g1.DefaultFileStem | Should -Be 'acme-backend'
                $g1.Ref | Should -BeNullOrEmpty
                $g1.NormalizedUrl | Should -Be 'https://gitlab.com/acme/backend'
                $g1.ApiZipballUrl | Should -Be 'https://gitlab.com/api/v4/projects/acme%2Fbackend/repository/archive.zip'

                $g2 = ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'https://gitlab.com/org/platform/sub/service/-/tree/feat/oauth-flow'
                $g2.Provider | Should -Be 'gitlab'
                $g2.Repository | Should -Be 'org/platform/sub/service'
                $g2.DefaultFileStem | Should -Be 'org-platform-sub-service'
                $g2.Ref | Should -Be 'feat/oauth-flow'
                $g2.NormalizedUrl | Should -Be 'https://gitlab.com/org/platform/sub/service/-/tree/feat/oauth-flow'
                $g2.ApiZipballUrl | Should -Be 'https://gitlab.com/api/v4/projects/org%2Fplatform%2Fsub%2Fservice/repository/archive.zip?sha=feat%2Foauth-flow'

                # 2. Hamgit (hamgit.ir) URLs, scheme-less shorthand, subgroups, and legacy /tree/ route
                $h1 = ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'hamgit.ir/sharif-cs/course/hw-repo.git'
                $h1.Provider | Should -Be 'hamgit'
                $h1.ProviderDisplayName | Should -Be 'Hamgit'
                $h1.ApiHost | Should -Be 'hamgit.ir'
                $h1.Repository | Should -Be 'sharif-cs/course/hw-repo'
                $h1.DefaultFileStem | Should -Be 'sharif-cs-course-hw-repo'
                $h1.NormalizedUrl | Should -Be 'https://hamgit.ir/sharif-cs/course/hw-repo'
                $h1.ApiZipballUrl | Should -Be 'https://hamgit.ir/api/v4/projects/sharif-cs%2Fcourse%2Fhw-repo/repository/archive.zip'

                $h2 = ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'https://www.hamgit.ir/team/app/-/tree/v2.0.0#readme'
                $h2.Provider | Should -Be 'hamgit'
                $h2.Repository | Should -Be 'team/app'
                $h2.Ref | Should -Be 'v2.0.0'
                $h2.NormalizedUrl | Should -Be 'https://hamgit.ir/team/app/-/tree/v2.0.0'

                $h3 = ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'https://hamgit.ir/owner/repo/tree/dev'
                $h3.Ref | Should -Be 'dev'
                $h3.NormalizedUrl | Should -Be 'https://hamgit.ir/owner/repo/-/tree/dev'

                # 3. Detector checks
                Test-GitLabRepositoryUrl -InputPath 'https://gitlab.com/a/b' | Should -BeTrue
                Test-GitLabRepositoryUrl -InputPath 'gitlab.com/a/b' | Should -BeTrue
                Test-GitLabRepositoryUrl -InputPath 'https://hamgit.ir/a/b' | Should -BeTrue
                Test-GitLabRepositoryUrl -InputPath 'hamgit.ir/a/b' | Should -BeTrue
                Test-GitLabRepositoryUrl -InputPath 'https://github.com/a/b' | Should -BeFalse
                Test-GitLabRepositoryUrl -InputPath 'C:\Projects\Repo' | Should -BeFalse

                # 4. SSRF, scheme, credential, port, query, subpath, and traversal rejections
                { ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'http://gitlab.com/a/b' } | Should -Throw '*Only HTTPS*'
                { ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'http://hamgit.ir/a/b' } | Should -Throw '*Only HTTPS*'
                { ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'https://evil.example/a/b' } | Should -Throw '*restricted strictly*'
                { ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'https://user:secret@gitlab.com/a/b' } | Should -Throw '*Embedded credentials*'
                { ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'user:secret@hamgit.ir/a/b' } | Should -Throw '*Embedded credentials*'
                { ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'https://hamgit.ir:8443/a/b' } | Should -Throw '*Non-standard port*'
                { ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'https://gitlab.com/a/b?ref=main' } | Should -Throw '*query parameters*'
                { ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'https://gitlab.com/a/b/-/blob/main/README.md' } | Should -Throw '*Unsupported GitLab URL path*'
                { ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'https://hamgit.ir/a/b/-/tree/feat/../secret' } | Should -Throw '*Invalid Git ref segment*'

                # 5. Redirect host allowlist isolates gitlab.com and hamgit.ir from each other and untrusted hosts
                Test-GitLabDownloadHostAllowed -Uri ([System.Uri]::new('https://gitlab.com/api/v4/projects/a%2Fb/repository/archive.zip')) -ExpectedApiHost 'gitlab.com' | Should -BeTrue
                Test-GitLabDownloadHostAllowed -Uri ([System.Uri]::new('https://cdn.gitlab.com/archive.zip')) -ExpectedApiHost 'gitlab.com' | Should -BeTrue
                Test-GitLabDownloadHostAllowed -Uri ([System.Uri]::new('https://hamgit.ir/archive.zip')) -ExpectedApiHost 'gitlab.com' | Should -BeFalse
                Test-GitLabDownloadHostAllowed -Uri ([System.Uri]::new('https://hamgit.ir/api/v4/projects/a%2Fb/repository/archive.zip')) -ExpectedApiHost 'hamgit.ir' | Should -BeTrue
                Test-GitLabDownloadHostAllowed -Uri ([System.Uri]::new('https://gitlab.com/archive.zip')) -ExpectedApiHost 'hamgit.ir' | Should -BeFalse
                Test-GitLabDownloadHostAllowed -Uri ([System.Uri]::new('http://hamgit.ir/archive.zip')) -ExpectedApiHost 'hamgit.ir' | Should -BeFalse
                Test-GitLabDownloadHostAllowed -Uri ([System.Uri]::new('https://attacker.example/archive.zip')) -ExpectedApiHost 'hamgit.ir' | Should -BeFalse

                # 6. Login-page redirect detection
                Test-GitLabLoginRedirectUri -Uri ([System.Uri]::new('https://hamgit.ir/users/sign_in')) | Should -BeTrue
                Test-GitLabLoginRedirectUri -Uri ([System.Uri]::new('https://gitlab.com/oauth/authorize?client_id=1')) | Should -BeTrue
                Test-GitLabLoginRedirectUri -Uri ([System.Uri]::new('https://hamgit.ir/api/v4/projects/a%2Fb/repository/archive.zip')) | Should -BeFalse
            }

            # Local directory literally named github.com/owner/repo must not be misrouted as a remote URL
            $shadowBase = Join-Path $script:WorkDir 'ShadowCheck'
            $shadowRepo = Join-Path $shadowBase 'github.com\owner\repo'
            [void][System.IO.Directory]::CreateDirectory($shadowRepo)
            Push-Location -LiteralPath $shadowBase
            try
            {
                InModuleScope 'ArchiveLens' {
                    Test-GitHubRepositoryUrl -InputPath 'github.com/owner/repo' | Should -BeFalse
                }
            }
            finally
            {
                Pop-Location
            }
        }

        It 'Downloads mocked GitLab and Hamgit zipballs with distinct source.provider values, subgroup CWD naming, wrapper stripping, and guaranteed cleanup' {
            $fixtureZip = Join-Path $script:WorkDir 'fixture_gitlab_zipball.zip'
            $cwdDir = Join-Path $script:WorkDir 'GitLabHamgitCwd'
            [void][System.IO.Directory]::CreateDirectory($cwdDir)
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $fixtureZip -Entries @(
                @{ Path = 'service-main-9f8e7d6c/.archivelensignore'; Bytes = $utf8.GetBytes("*.bak`n") },
                @{ Path = 'service-main-9f8e7d6c/.gitignore'; Bytes = $utf8.GetBytes("/build/`n") },
                @{ Path = 'service-main-9f8e7d6c/README.md'; Bytes = $utf8.GetBytes("# GitLab / Hamgit Repo`n") },
                @{ Path = 'service-main-9f8e7d6c/src/main.py'; Bytes = $utf8.GetBytes("print('ok')`n") },
                @{ Path = 'service-main-9f8e7d6c/build/out.bin'; Bytes = $utf8.GetBytes("ignored build`n") },
                @{ Path = 'service-main-9f8e7d6c/temp.bak'; Bytes = $utf8.GetBytes("ignored bak`n") }
            )

            $global:__ArchiveLensTestFixtureZip = $fixtureZip
            Mock -ModuleName 'ArchiveLens' Get-GitLabCliToken { return $null }
            Mock -ModuleName 'ArchiveLens' Invoke-GitLabZipballHttpDownload {
                Copy-Item -LiteralPath $global:__ArchiveLensTestFixtureZip -Destination $DestinationPath -Force
                return @{
                    FilePath        = $DestinationPath
                    BytesDownloaded = (Get-Item -LiteralPath $DestinationPath).Length
                }
            }

            $tempRoot = [System.IO.Path]::GetTempPath()
            $beforeZips = @(Get-ChildItem -LiteralPath $tempRoot -File -Filter 'ArchiveLens_*.zip' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)

            Push-Location -LiteralPath $cwdDir
            try
            {
                # 1. GitLab subgroup text report in CWD (acme-platform-service.txt)
                $resGl = Convert-ArchiveToText -ArchivePath 'https://gitlab.com/acme/platform/service/-/tree/feat/v2' -UseGitIgnore -PassThru
                $expectedGlTxt = Join-Path $cwdDir 'acme-platform-service.txt'

                $resGl.ExitCode | Should -Be 0
                $resGl.SourceProvider | Should -Be 'gitlab'
                $resGl.SourceRepository | Should -Be 'acme/platform/service'
                $resGl.SourceUrl | Should -Be 'https://gitlab.com/acme/platform/service/-/tree/feat/v2'
                $resGl.SourceRef | Should -Be 'feat/v2'
                $resGl.OutputPath | Should -Be $expectedGlTxt
                $resGl.IncludedCount | Should -Be 4
                $resGl.ExcludedCount | Should -Be 2
                (Test-Path -LiteralPath $expectedGlTxt) | Should -BeTrue

                $glTxt = [System.IO.File]::ReadAllText($expectedGlTxt, $utf8)
                $glTxt | Should -Match 'Source Provider\s*:\s*GitLab'
                $glTxt | Should -Match 'Source Repository\s*:\s*acme/platform/service'
                $glTxt | Should -Match 'Git Ref\s*:\s*feat/v2'
                $glTxt | Should -Not -Match '(?m)^Input Archive\s*:'
                $glTxt | Should -Match 'BEGIN FILE: src/main\.py'
                $glTxt | Should -Not -Match 'service-main-9f8e7d6c/'

                # 2. Hamgit JSON report in CWD (uni-cs-service.json) emits distinct provider 'hamgit'
                $resHg = Convert-ArchiveToText -Path 'hamgit.ir/uni/cs/service.git' -UseGitIgnore -AsJson -PassThru
                $expectedHgJson = Join-Path $cwdDir 'uni-cs-service.json'

                $resHg.ExitCode | Should -Be 0
                $resHg.SourceProvider | Should -Be 'hamgit'
                $resHg.OutputFormat | Should -Be 'JSON'
                $resHg.OutputPath | Should -Be $expectedHgJson
                (Test-Path -LiteralPath $expectedHgJson) | Should -BeTrue

                $rawHgJson = [System.IO.File]::ReadAllText($expectedHgJson, $utf8)
                $rawHgJson | Should -Match '"startTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
                $rawHgJson | Should -Match '"endTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
                $rawHgJson | Should -Not -Match 'ArchiveLens_Hamgit_'

                $parsedHg = $rawHgJson | ConvertFrom-Json
                $parsedHg.schemaVersion | Should -Be '1.3.0'
                $parsedHg.source.provider | Should -Be 'hamgit'
                $parsedHg.source.repository | Should -Be 'uni/cs/service'
                $parsedHg.source.url | Should -Be 'https://hamgit.ir/uni/cs/service'
                @($parsedHg.files | ForEach-Object { $_.relativePath }) | Should -Contain 'src/main.py'
                @($parsedHg.files | ForEach-Object { $_.relativePath }) | Should -Not -Contain 'build/out.bin'

                # 3. -KeepRepoRootFolder preserves wrapper prefix
                $keptHg = Convert-ArchiveToText -Path 'https://hamgit.ir/uni/cs/service' -KeepRepoRootFolder -UseGitIgnore -AsJson -Stdout | ConvertFrom-Json
                $keptHg.source.provider | Should -Be 'hamgit'
                @($keptHg.files | ForEach-Object { $_.relativePath }) | Should -Contain 'service-main-9f8e7d6c/README.md'
            }
            finally
            {
                Pop-Location
            }

            $afterZips = @(Get-ChildItem -LiteralPath $tempRoot -File -Filter 'ArchiveLens_*.zip' -ErrorAction SilentlyContinue | Select-Object -ExpandProperty FullName)
            $leaked = @($afterZips | Where-Object { $beforeZips -notcontains $_ })
            $leaked.Count | Should -Be 0
        }

        It 'Enforces unified -GitToken and -Token auth cascade, HAMGIT_TOKEN precedence, and host-scoped glab CLI isolation' {
            $fixtureZip = Join-Path $script:WorkDir 'private_gl_fixture.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            New-TestZipFromHashtables -ZipPath $fixtureZip -Entries @(
                @{ Path = 'proj-main-aaaa1111/secret.txt'; Bytes = $utf8.GetBytes("private gitlab/hamgit ok`n") }
            )

            $global:__ArchiveLensTestFixtureZip = $fixtureZip
            $global:__ArchiveLensTestGitLabCalls = [System.Collections.Generic.List[hashtable]]::new()
            $global:__ArchiveLensTestGlabHostsQueried = [System.Collections.Generic.List[string]]::new()
            $global:__ArchiveLensTestGlabTokenValue = $null
            $global:__ArchiveLensTestPromptTokenValue = $null
            $global:__ArchiveLensTestFailStatuses = [System.Collections.Generic.Queue[int]]::new()

            Mock -ModuleName 'ArchiveLens' Get-GitLabCliToken {
                $global:__ArchiveLensTestGlabHostsQueried.Add($ApiHost)
                if ([string]::IsNullOrEmpty($global:__ArchiveLensTestGlabTokenValue)) { return $null }
                $sec = [System.Security.SecureString]::new()
                foreach ($ch in $global:__ArchiveLensTestGlabTokenValue.ToCharArray()) { $sec.AppendChar($ch) }
                $sec.MakeReadOnly()
                return $sec
            }
            Mock -ModuleName 'ArchiveLens' Read-ArchiveLensSecretInteractive {
                if ([string]::IsNullOrEmpty($global:__ArchiveLensTestPromptTokenValue)) { return $null }
                $sec = [System.Security.SecureString]::new()
                foreach ($ch in $global:__ArchiveLensTestPromptTokenValue.ToCharArray()) { $sec.AppendChar($ch) }
                $sec.MakeReadOnly()
                return $sec
            }
            Mock -ModuleName 'ArchiveLens' Invoke-GitLabZipballHttpDownload {
                $plain = $null
                if ($null -ne $Token -and $Token.Length -gt 0)
                {
                    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Token)
                    try
                    {
                        $plain = [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
                    }
                    finally
                    {
                        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
                    }
                }
                $global:__ArchiveLensTestGitLabCalls.Add(@{
                    Provider   = $RepoInfo.Provider
                    ApiHost    = $RepoInfo.ApiHost
                    AuthSource = $AuthSource
                    EnvVar     = $EnvironmentVariable
                    TokenValue = $plain
                })

                if ($global:__ArchiveLensTestFailStatuses.Count -gt 0)
                {
                    $statusToFail = $global:__ArchiveLensTestFailStatuses.Dequeue()
                    $ex = & (Get-Module 'ArchiveLens') {
                        param($ri, $sc, $as, $ev)
                        New-GitLabDownloadException -RepoInfo $ri -StatusCode $sc -AuthSource $as -EnvironmentVariable $ev
                    } $RepoInfo $statusToFail $AuthSource $EnvironmentVariable
                    throw $ex
                }

                Copy-Item -LiteralPath $global:__ArchiveLensTestFixtureZip -Destination $DestinationPath -Force
                return @{ FilePath = $DestinationPath; BytesDownloaded = (Get-Item -LiteralPath $DestinationPath).Length }
            }

            $secureToken = [System.Security.SecureString]::new()
            foreach ($ch in 'glpat-tier1_secure_token_123456789'.ToCharArray()) { $secureToken.AppendChar($ch) }
            $secureToken.MakeReadOnly()

            try
            {
                $env:HAMGIT_TOKEN = 'glpat-env_hamgit_token_123456789'
                $env:GITLAB_TOKEN = 'glpat-env_gitlab_token_123456789'
                $env:GL_TOKEN = 'glpat-env_gl_token_123456789'
                $global:__ArchiveLensTestGlabTokenValue = 'glpat-glab_cli_token_123456789'

                # 1. Unified -GitToken (SecureString) beats -Token and env vars; stays undisposed
                [void](Convert-ArchiveToText -Path 'https://hamgit.ir/org/proj' -GitToken $secureToken -Token 'glpat-plain_token_123456789' -AsJson -Stdout -NoInteractive)
                $global:__ArchiveLensTestGitLabCalls[-1].AuthSource | Should -Be 'ParameterSecure'
                $global:__ArchiveLensTestGitLabCalls[-1].TokenValue | Should -Be 'glpat-tier1_secure_token_123456789'
                $secureToken.Length | Should -Be 34

                # 2. Unified -Token alias beats env vars
                [void](Convert-ArchiveToText -Path 'https://gitlab.com/org/proj' -Token 'glpat-plain_token_123456789' -AsJson -Stdout -NoInteractive)
                $global:__ArchiveLensTestGitLabCalls[-1].AuthSource | Should -Be 'ParameterPlaintext'
                $global:__ArchiveLensTestGitLabCalls[-1].TokenValue | Should -Be 'glpat-plain_token_123456789'

                # 3. Hamgit prefers HAMGIT_TOKEN over GITLAB_TOKEN and GL_TOKEN
                [void](Convert-ArchiveToText -Path 'https://hamgit.ir/org/proj' -AsJson -Stdout -NoInteractive)
                $global:__ArchiveLensTestGitLabCalls[-1].EnvVar | Should -Be 'HAMGIT_TOKEN'
                $global:__ArchiveLensTestGitLabCalls[-1].TokenValue | Should -Be 'glpat-env_hamgit_token_123456789'

                # 4. GitLab uses GITLAB_TOKEN and ignores HAMGIT_TOKEN
                [void](Convert-ArchiveToText -Path 'https://gitlab.com/org/proj' -AsJson -Stdout -NoInteractive)
                $global:__ArchiveLensTestGitLabCalls[-1].EnvVar | Should -Be 'GITLAB_TOKEN'
                $global:__ArchiveLensTestGitLabCalls[-1].TokenValue | Should -Be 'glpat-env_gitlab_token_123456789'

                # 5. Tier 3 glab CLI queries the exact host (hamgit.ir vs gitlab.com)
                Remove-Item Env:\HAMGIT_TOKEN -ErrorAction SilentlyContinue
                Remove-Item Env:\GITLAB_TOKEN -ErrorAction SilentlyContinue
                Remove-Item Env:\GL_TOKEN -ErrorAction SilentlyContinue

                [void](Convert-ArchiveToText -Path 'https://hamgit.ir/org/proj' -AsJson -Stdout -NoInteractive)
                $global:__ArchiveLensTestGitLabCalls[-1].AuthSource | Should -Be 'GitLabCli'
                $global:__ArchiveLensTestGlabHostsQueried[-1] | Should -Be 'hamgit.ir'

                [void](Convert-ArchiveToText -Path 'https://gitlab.com/org/proj' -AsJson -Stdout -NoInteractive)
                $global:__ArchiveLensTestGitLabCalls[-1].AuthSource | Should -Be 'GitLabCli'
                $global:__ArchiveLensTestGlabHostsQueried[-1] | Should -Be 'gitlab.com'

                # 6. Tier 4 interactive retry on HTTP 404
                $global:__ArchiveLensTestGlabTokenValue = $null
                $global:__ArchiveLensTestPromptTokenValue = 'glpat-interactive_retry_9999999'
                $global:__ArchiveLensTestFailStatuses.Enqueue(404)
                Mock -ModuleName 'ArchiveLens' Test-ArchiveLensInteractiveAllowed { return $true }

                $retryParsed = Convert-ArchiveToText -Path 'https://hamgit.ir/org/proj' -AsJson -Stdout | ConvertFrom-Json
                $retryParsed.files[0].content | Should -BeExactly "private gitlab/hamgit ok`n"
                $global:__ArchiveLensTestGitLabCalls[-2].AuthSource | Should -Be 'None'
                $global:__ArchiveLensTestGitLabCalls[-1].AuthSource | Should -Be 'Interactive'
                $global:__ArchiveLensTestGitLabCalls[-1].TokenValue | Should -Be 'glpat-interactive_retry_9999999'

                # 7. Explicit Tier 1 token fails fast on HTTP 401 without prompting interactively
                $callsBefore = $global:__ArchiveLensTestGitLabCalls.Count
                $global:__ArchiveLensTestFailStatuses.Enqueue(401)
                { Convert-ArchiveToText -Path 'https://hamgit.ir/org/proj' -Token 'glpat-bad_explicit_123456789' -AsJson -Stdout -ErrorAction Stop } | Should -Throw '*HTTP 401*'
                ($global:__ArchiveLensTestGitLabCalls.Count - $callsBefore) | Should -Be 1
            }
            finally
            {
                $secureToken.Dispose()
            }
        }

        It 'Translates GitLab and Hamgit HTTP errors, scrubs GitLab tokens and headers, and honors -WhatIf without network calls' {
            InModuleScope 'ArchiveLens' {
                $hgInfo = ConvertFrom-GitLabRepositoryUrl -RepositoryUrl 'https://hamgit.ir/team/app/-/tree/main'

                $ex401 = New-GitLabDownloadException -RepoInfo $hgInfo -StatusCode 401 -AuthSource 'ParameterPlaintext'
                $ex401.Message | Should -Match 'Hamgit authentication failed.*HTTP 401.*-GitTokenPlaintext'

                $exRate = New-GitLabDownloadException -RepoInfo $hgInfo -StatusCode 403 -AuthSource 'None' -RateLimitRemaining '0' -RateLimitReset '1766620800'
                $exRate.Message | Should -Match 'Hamgit API rate limit exceeded.*2025-12-25T00:00:00Z'

                $ex429 = New-GitLabDownloadException -RepoInfo $hgInfo -StatusCode 429 -AuthSource 'GitLabCli' -RetryAfter '30'
                $ex429.Message | Should -Match 'HTTP 429 Too Many Requests.*30 seconds'

                $ex404 = New-GitLabDownloadException -RepoInfo $hgInfo -StatusCode 404 -AuthSource 'None'
                $ex404.Message | Should -Match 'HAMGIT_TOKEN.*glab auth login --hostname hamgit\.ir'

                $dirty = 'PRIVATE-TOKEN: glpat-SecretTokenValue123456789 JOB-TOKEN: xyz987 https://hamgit.ir/a/b?private_token=TOPSECRET55 gloas-AbCdEfGhIjKlMnOpQr'
                $clean = Remove-ArchiveLensSensitiveText -Text $dirty
                $clean | Should -Not -Match 'SecretTokenValue'
                $clean | Should -Not -Match 'xyz987'
                $clean | Should -Not -Match 'TOPSECRET55'
                $clean | Should -Not -Match 'gloas-AbCdEf'
                $clean | Should -Match '\[REDACTED\]'
            }

            $whatIfOut = Join-Path $script:WorkDir 'HamgitWhatIf.txt'
            Mock -ModuleName 'ArchiveLens' Get-GitLabCliToken { return $null }
            Mock -ModuleName 'ArchiveLens' Invoke-GitLabZipballHttpDownload { throw 'Should not be called under -WhatIf' }

            Convert-ArchiveToText -Path 'https://hamgit.ir/team/app' -OutputPath $whatIfOut -WhatIf
            (Test-Path -LiteralPath $whatIfOut) | Should -BeFalse
            Should -Invoke Invoke-GitLabZipballHttpDownload -ModuleName 'ArchiveLens' -Times 0 -Exactly
        }
    }

    Context 'CLI Script and CMD Wrapper Exit Code Verification' {
        BeforeAll {
            function Invoke-ArchiveToTextCmd
            {
                param(
                    [Parameter(Mandatory = $true)]
                    [string]$ArgumentsAfterCmd,

                    [Parameter()]
                    [string]$WorkingDirectory = $script:WorkDir
                )

                $utf8 = [System.Text.UTF8Encoding]::new($false)
                $psi = [System.Diagnostics.ProcessStartInfo]::new()
                $psi.FileName = if (-not [string]::IsNullOrWhiteSpace($env:ComSpec)) { $env:ComSpec } else { 'cmd.exe' }
                $psi.Arguments = "/d /c `"`"$script:CmdLauncherPath`" $ArgumentsAfterCmd`""
                $psi.WorkingDirectory = $WorkingDirectory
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
        }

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

        It 'Supports /?, --help, and --version via ArchiveToText.cmd and blocks CWD executable hijacking' {
            # Plant bogus pwsh.exe and powershell.exe decoys in WorkingDirectory
            $decoyDir = Join-Path $script:WorkDir 'UntrustedCwd'
            [void][System.IO.Directory]::CreateDirectory($decoyDir)
            [System.IO.File]::WriteAllText((Join-Path $decoyDir 'pwsh.exe'), 'not a real executable')
            [System.IO.File]::WriteAllText((Join-Path $decoyDir 'powershell.exe'), 'not a real executable')

            $verRun = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd '--version' -WorkingDirectory $decoyDir
            $verRun.ExitCode | Should -Be 0
            $verRun.StdErr | Should -BeNullOrEmpty
            $verRun.StdOut.Trim() | Should -Be "ArchiveLens v$script:CurrentVer"

            $helpRun = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd '/?' -WorkingDirectory $decoyDir
            $helpRun.ExitCode | Should -Be 0
            $helpRun.StdErr | Should -BeNullOrEmpty
            $helpRun.StdOut | Should -Match 'USAGE:'
            $helpRun.StdOut | Should -Match '-IgnoreFiles'
            $helpRun.StdOut | Should -Match '-UseGitIgnore'
            $helpRun.StdOut | Should -Match '-ExcludePattern'
            $helpRun.StdOut | Should -Match '-GitHubToken'
            $helpRun.StdOut | Should -Match '-GHToken'
            $helpRun.StdOut | Should -Match '-KeepRepoRootFolder'
        }

        It 'Expands comma-separated -IgnoreFiles with dot shorthand and rejects untrusted remote URLs with ExitCode 1 via ArchiveToText.cmd' {
            $cmdCwd = Join-Path $script:WorkDir 'CmdMultiIgnore'
            $rulesSub = Join-Path $cmdCwd 'rules'
            [void][System.IO.Directory]::CreateDirectory($rulesSub)

            $zipPath = Join-Path $cmdCwd 'CmdOrderedIgnore.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            [System.IO.File]::WriteAllText((Join-Path $cmdCwd 'base.ignore'), "*.log`n*.tmp`n", $utf8)
            [System.IO.File]::WriteAllText((Join-Path $cmdCwd '.archivelensignore'), "!keep.log`n", $utf8)
            [System.IO.File]::WriteAllText((Join-Path $rulesSub 'override.ignore'), "!keep.tmp`ndrop_last.txt`n", $utf8)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'drop.log'; Bytes = $utf8.GetBytes("drop log`n") },
                @{ Path = 'keep.log'; Bytes = $utf8.GetBytes("keep log`n") },
                @{ Path = 'drop.tmp'; Bytes = $utf8.GetBytes("drop tmp`n") },
                @{ Path = 'keep.tmp'; Bytes = $utf8.GetBytes("keep tmp`n") },
                @{ Path = 'drop_last.txt'; Bytes = $utf8.GetBytes("drop last`n") },
                @{ Path = 'src/ok.txt'; Bytes = $utf8.GetBytes("ok`n") }
            )

            # 1. Comma-separated -IgnoreFiles with bare name, '.' CWD shorthand, and relative path
            $okCmd = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd "`"$zipPath`" -IgnoreFiles `"base.ignore, ., rules\override.ignore`" -AsJson -Stdout" -WorkingDirectory $cmdCwd
            $okCmd.ExitCode | Should -Be 0
            $okCmd.StdErr | Should -BeNullOrEmpty
            $parsed = $okCmd.StdOut | ConvertFrom-Json
            $inc = @($parsed.files | ForEach-Object { $_.relativePath })
            $inc | Should -Contain 'keep.log'
            $inc | Should -Contain 'keep.tmp'
            $inc | Should -Contain 'src/ok.txt'
            $inc | Should -Not -Contain 'drop.log'
            $inc | Should -Not -Contain 'drop.tmp'
            $inc | Should -Not -Contain 'drop_last.txt'

            # 2. Non-GitHub URL fails fast with ExitCode 1 and zero network calls
            $badUrl = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd "`"https://evil.example/owner/repo`" -NoInteractive" -WorkingDirectory $cmdCwd
            $badUrl.ExitCode | Should -Be 1
            $badUrl.StdErr | Should -Match 'restricted strictly to github\.com'
        }

        It 'Propagates ExitCodes 0, 1, and 2, handles spaces and ampersands in paths, and expands comma-separated -ExcludePattern via ArchiveToText.cmd' {
            $specialDir = Join-Path $script:WorkDir 'CMD Spaces & Symbols'
            [void][System.IO.Directory]::CreateDirectory($specialDir)
            $zipPath = Join-Path $specialDir 'My Archive & Demo.zip'
            $outPath = Join-Path $specialDir 'My Archive & Demo.txt'
            $partialZip = Join-Path $specialDir 'Partial.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = 'app.min.js'; Bytes = $utf8.GetBytes("minified`n") },
                @{ Path = 'dist/bundle.js'; Bytes = $utf8.GetBytes("bundle`n") },
                @{ Path = 'src/main.js'; Bytes = $utf8.GetBytes("console.log('cmd ok');`n") }
            )
            New-TestZipFromHashtables -ZipPath $partialZip -Entries @(
                @{ Path = 'good.txt'; Bytes = $utf8.GetBytes("valid`n") },
                @{ Path = 'bad.txt'; Bytes = [byte[]]@(0x41, 0xC0, 0xAF, 0xFE, 0xFF) }
            )

            # 1. Success (ExitCode 0) with spaces, '&', and comma-separated -ExcludePattern
            $okRun = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd "`"$zipPath`" -ExcludePattern `"*.min.js, dist/*`""
            $okRun.ExitCode | Should -Be 0
            $okRun.StdErr | Should -BeNullOrEmpty
            (Test-Path -LiteralPath $outPath) | Should -BeTrue
            $reportText = [System.IO.File]::ReadAllText($outPath, $utf8)
            $reportText | Should -Match "app\.min\.js \[Excluded\]"
            $reportText | Should -Match "dist/bundle\.js \[Excluded\]"
            $reportText | Should -Match "BEGIN FILE: src/main\.js"

            # 2. Fatal error (ExitCode 1): overwrite refused without -Force
            $failOverwrite = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd "`"$zipPath`""
            $failOverwrite.ExitCode | Should -Be 1
            $failOverwrite.StdErr | Should -Match 'already exists'

            # 3. Fatal error (ExitCode 1): missing explicit -IgnoreFiles
            $missingIgn = Join-Path $specialDir 'missing.ignore'
            $failIgnore = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd "`"$zipPath`" -IgnoreFiles `"$missingIgn`" -Force"
            $failIgnore.ExitCode | Should -Be 1
            $failIgnore.StdErr | Should -Match 'Explicit ignore file not found'

            # 4. Partial success (ExitCode 2)
            $partialRun = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd "`"$partialZip`" -FallbackEncodingCodePage 0"
            $partialRun.ExitCode | Should -Be 2
        }

        It 'Streams pure UTF-8 JSON with ignore precedence, token estimates, Persian text, and stderr warning isolation via ArchiveToText.cmd' {
            $zipPath = Join-Path $script:WorkDir 'CmdJsonIgnore.zip'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            $persianText = "سلام از خط فرمان ویندوز!`n"

            New-TestZipFromHashtables -ZipPath $zipPath -Entries @(
                @{ Path = '.gitignore'; Bytes = $utf8.GetBytes("*.log`n") },
                @{ Path = '.archivelensignore'; Bytes = $utf8.GetBytes("!keep.log`n") },
                @{ Path = 'drop.log'; Bytes = $utf8.GetBytes("ignored by gitignore`n") },
                @{ Path = 'keep.log'; Bytes = $utf8.GetBytes("kept by archivelensignore`n") },
                @{ Path = 'persian.txt'; Bytes = $utf8.GetBytes($persianText) }
            )

            # 1. Pure UTF-8 JSON to stdout with -UseGitIgnore and -EstimateTokens
            $jsonRun = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd "`"$zipPath`" -AsJson -Stdout -UseGitIgnore -EstimateTokens -TokenizerModel o200k_base"
            $jsonRun.ExitCode | Should -Be 0
            $jsonRun.StdErr | Should -BeNullOrEmpty
            $jsonRun.StdOut | Should -Match '"startTimeUtc"\s*:\s*"\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}\.\d{3}Z"'
            $parsed = $jsonRun.StdOut | ConvertFrom-Json
            $parsed.schemaVersion | Should -Be '1.2.0'
            $parsed.summary.tokenizerModel | Should -Be 'o200k_base'
            $parsed.summary.excluded | Should -Be 1
            @($parsed.files | ForEach-Object { $_.relativePath }) | Should -Contain 'keep.log'
            @($parsed.files | ForEach-Object { $_.relativePath }) | Should -Not -Contain 'drop.log'
            ($parsed.files | Where-Object { $_.relativePath -eq 'persian.txt' }).content | Should -BeExactly $persianText

            # 2. Warning routed cleanly to stderr without polluting piped stdout JSON
            $warnRun = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd "`"$zipPath`" -AsJson -Stdout -TokenizerModel claude"
            $warnRun.ExitCode | Should -Be 0
            $warnRun.StdErr | Should -Match 'WARNING:.*TokenizerModel.*has no effect without -EstimateTokens'
            ($warnRun.StdOut | ConvertFrom-Json).schemaVersion | Should -Be '1.2.0'
        }

        It 'Inspects a local folder via ArchiveToText.cmd and documents GitLab, Hamgit, and unified token options in built-in help' {
            $cmdFolder = Join-Path $script:WorkDir 'CmdLocalDir'
            $utf8 = [System.Text.UTF8Encoding]::new($false)
            New-TestSourceTree -RootDir $cmdFolder -Entries @(
                @{ Path = '.gitignore'; Bytes = $utf8.GetBytes("*.log`n") },
                @{ Path = 'ignore.log'; Bytes = $utf8.GetBytes("ignored`n") },
                @{ Path = 'app.py'; Bytes = $utf8.GetBytes("print('cmd folder ok')`n") }
            )

            $dirRun = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd "`"$cmdFolder`" -UseGitIgnore -AsJson -Stdout"
            $dirRun.ExitCode | Should -Be 0
            $dirRun.StdErr | Should -BeNullOrEmpty
            $parsedDir = $dirRun.StdOut | ConvertFrom-Json
            $parsedDir.archiveFormat | Should -Be 'DIRECTORY'
            $parsedDir.summary.excluded | Should -Be 1
            @($parsedDir.files | ForEach-Object { $_.relativePath }) | Should -Contain 'app.py'

            $helpRun = Invoke-ArchiveToTextCmd -ArgumentsAfterCmd '--help'
            $helpRun.ExitCode | Should -Be 0
            $helpRun.StdOut | Should -Match 'GitLab'
            $helpRun.StdOut | Should -Match 'Hamgit'
            $helpRun.StdOut | Should -Match '-GitToken'
            $helpRun.StdOut | Should -Match '-Token'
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

        It 'Default Install: installs the current version without touching existing version folders and keeps bin pinned to the highest installed version' {
            New-MockInstalledVersion -VersionString '0.1.0'
            New-MockInstalledVersion -VersionString '0.2.0'
            New-MockInstalledVersion -VersionString '1.0.0' -Layout 'Modular'

            & $script:InstallScriptPath -ModuleRoots $script:MockModuleRoots -InstallRoot $script:MockCliRoot -SkipEnvironmentPath

            foreach ($root in $script:MockModuleRoots)
            {
                (Test-Path -LiteralPath (Join-Path $root '0.1.0\ArchiveLens.psd1')) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $root '0.2.0\ArchiveLens.psd1')) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $root "$script:CurrentVer\ArchiveLens.psd1")) | Should -BeTrue
                (Test-Path -LiteralPath (Join-Path $root '1.0.0\ArchiveLens.psd1')) | Should -BeTrue
            }
            (Test-Path -LiteralPath (Join-Path $script:MockCliBin 'ArchiveToText.cmd')) | Should -BeTrue
            $cliManifest = Import-PowerShellDataFile -Path (Join-Path $script:MockCliBin 'ArchiveLens.psd1')
            $cliManifest['ModuleVersion'] | Should -Be '1.0.0'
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