#Requires -Version 5.1
Set-StrictMode -Version Latest

Add-Type -AssemblyName System.IO.Compression
Add-Type -AssemblyName System.IO.Compression.FileSystem

if ($PSVersionTable.PSVersion.Major -ge 6)
{
    [System.Text.Encoding]::RegisterProvider([System.Text.CodePagesEncodingProvider]::Instance)
}

#region Constants & Known Classifications

$script:ModuleRoot = $PSScriptRoot

$script:ModuleVersion = '0.10.0'
$manifestPath = Join-Path -Path $script:ModuleRoot -ChildPath 'ArchiveLens.psd1'
if (Test-Path -LiteralPath $manifestPath -PathType Leaf)
{
    $manifestData = Import-PowerShellDataFile -Path $manifestPath -ErrorAction Stop
    if ($manifestData.ContainsKey('ModuleVersion') -and -not [string]::IsNullOrWhiteSpace([string]$manifestData['ModuleVersion']))
    {
        $script:ModuleVersion = [string]$manifestData['ModuleVersion']
    }
}

$script:ExitCodeSuccess = 0
$script:ExitCodeFatalError = 1
$script:ExitCodePartialSuccess = 2

$script:SupportedExtensionsDisplay = '.zip, .rar, .7z, .tar, .gz, .tgz, .bz2, .xz, .zst'

# Extensions known to be non-text binary formats (SVG is intentionally excluded as it is XML text)
$script:KnownBinaryExtensions = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
@(
# Images & Media
    '.png', '.jpg', '.jpeg', '.gif', '.bmp', '.ico', '.webp', '.tiff', '.tif', '.psd', '.heic', '.raw',
    '.mp3', '.mp4', '.mov', '.avi', '.wav', '.mkv', '.flac', '.ogg', '.m4a', '.wmv', '.webm',
    # Archives & Disk Images
    '.zip', '.tar', '.gz', '.tgz', '.7z', '.rar', '.bz2', '.xz', '.zst', '.iso', '.img', '.vhd', '.vhdx',
    # Executables, Libraries & Bytecode
    '.exe', '.dll', '.so', '.dylib', '.class', '.jar', '.war', '.ear', '.bin', '.pyc', '.pyd', '.pyo',
    '.o', '.obj', '.a', '.lib', '.pdb', '.wasm', '.msi', '.cab', '.sys', '.drv',
    # Fonts
    '.ttf', '.otf', '.woff', '.woff2', '.eot',
    # Office, PDF & Databases
    '.pdf', '.doc', '.docx', '.xls', '.xlsx', '.ppt', '.pptx', '.odt', '.ods', '.odp',
    '.sqlite', '.sqlite3', '.db', '.db3', '.mdb', '.accdb', '.bak', '.mdf', '.ldf',
    # Serialization / Model Weights / Packages
    '.npy', '.npz', '.pkl', '.pt', '.pth', '.onnx', '.safetensors', '.gguf', '.parquet', '.avro', '.nupkg', '.whl'
) | ForEach-Object { [void]$script:KnownBinaryExtensions.Add($_) }

# Default sensitive file wildcard patterns when -ExcludeSensitive is active
$script:SensitiveFilePatterns = @(
    '.env',
    '.env.*',
    '*.pem',
    '*.key',
    '*.pfx',
    '*.p12',
    '*.kdbx',
    'id_rsa',
    'id_rsa.*',
    'id_ed25519',
    'id_ed25519.*',
    '*.keystore',
    '*.jks',
    '*credentials*.json',
    '*secrets*.json',
    '.npmrc',
    '.pypirc',
    '.netrc'
)

$script:ModulePackageFiles = @(
    'ArchiveLens.psd1',
    'ArchiveLens.psm1',
    'ArchiveToText.ps1',
    'ArchiveToText.cmd',
    'README.md',
    'LICENSE.txt'
)

$script:ModulePackageDirectories = @(
    'Public',
    'Private'
)

#endregion

#region Deterministic Module Loader

foreach ($folderName in @('Private', 'Public'))
{
    $folderPath = Join-Path -Path $script:ModuleRoot -ChildPath $folderName
    if (-not (Test-Path -LiteralPath $folderPath -PathType Container))
    {
        throw [System.IO.DirectoryNotFoundException]::new("Required ArchiveLens module folder not found: '$folderPath'.")
    }

    $scriptFiles = @(
    Get-ChildItem -LiteralPath $folderPath -Filter '*.ps1' -File -ErrorAction Stop |
            Sort-Object -Property Name -Culture 'en-US'
    )

    foreach ($scriptFile in $scriptFiles)
    {
        . $scriptFile.FullName
    }
}

#endregion

Set-Alias -Name ArchiveToText -Value Convert-ArchiveToText

Export-ModuleMember -Function @(
    'Convert-ArchiveToText',
    'Find-SevenZipExecutable',
    'Uninstall-ArchiveLens'
) -Alias @(
    'ArchiveToText'
)