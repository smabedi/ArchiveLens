@{
    RootModule = 'ArchiveLens.psm1'
    ModuleVersion = '0.8.0'
    GUID = '8f9c2d4a-6b1e-4f3a-9c5d-7e2a1b4c8d90'
    Author = 'ArchiveLens Contributors'
    CompanyName = 'Open Source'
    Copyright = '(c) 2026 ArchiveLens Contributors. Licensed under MIT.'
    Description = 'Extracts ZIP, RAR, 7Z, TAR, GZ, TGZ, BZ2, XZ, and ZST archives (including password-protected ZIP, RAR, and 7Z archives) safely and consolidates readable text files, file inventory, optional LLM token estimates, .archivelensignore/.gitignore filtering, and diagnostics into a single self-contained UTF-8 text or structured JSON report for LLM, CI/CD, and human inspection.'
    PowerShellVersion = '5.1'

    FunctionsToExport = @(
        'Convert-ArchiveToText',
        'Find-SevenZipExecutable',
        'Uninstall-ArchiveLens'
    )
    CmdletsToExport = @()
    VariablesToExport = @()
    AliasesToExport = @(
        'ArchiveToText'
    )

    PrivateData = @{
        PSData = @{
            Tags = @('Archive', 'ZIP', 'RAR', '7Z', 'TAR', 'GZ', 'TGZ', 'BZ2', 'XZ', 'ZST', 'Zstandard', 'Encrypted', 'Password', 'AES', 'ZipCrypto', 'LLM', 'Tokens', 'Tokenizer', 'GitIgnore', 'Ignore', 'Text', 'JSON', 'Automation', 'CI', 'Flatten', 'Repository', 'UTF8', 'Unicode')
            LicenseUri = 'https://opensource.org/licenses/MIT'
            ProjectUri = 'https://github.com/smabedi/ArchiveLens'
            ReleaseNotes = 'Release 0.8.0 adds graceful password handling for encrypted .zip (ZipCrypto & AES), .rar, and .7z (content- and header-encrypted) archives via -Password (SecureString), -PasswordPlaintext (-Pass), ARCHIVELENS_PASSWORD, and masked 3-attempt interactive fallback prompts, backed by reusable OPSEC credential primitives (Private/CredentialHelpers.ps1), deterministic ZIP Central Directory encryption detection with seamless 7-Zip routing, zero-extraction metadata listing for content-encrypted archives, and JSON schemaVersion 1.2.0 with root isEncrypted metadata.'
        }
    }
}