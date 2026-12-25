@{
    RootModule = 'ArchiveLens.psm1'
    ModuleVersion = '0.9.0'
    GUID = '8f9c2d4a-6b1e-4f3a-9c5d-7e2a1b4c8d90'
    Author = 'ArchiveLens Contributors'
    CompanyName = 'Open Source'
    Copyright = '(c) 2026 ArchiveLens Contributors. Licensed under MIT.'
    Description = 'Extracts local archives (ZIP, RAR, 7Z, TAR, GZ, TGZ, BZ2, XZ, ZST — including password-protected ZIP, RAR, and 7Z archives) and GitHub repository URLs (public and private) safely and consolidates readable text files, file inventory, optional LLM token estimates, .archivelensignore/.gitignore filtering, and diagnostics into a single self-contained UTF-8 text or structured JSON report for LLM, CI/CD, and human inspection.'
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
            Tags = @('Archive', 'GitHub', 'Git', 'URL', 'ZIP', 'RAR', '7Z', 'TAR', 'GZ', 'TGZ', 'BZ2', 'XZ', 'ZST', 'Zstandard', 'Encrypted', 'Password', 'AES', 'ZipCrypto', 'LLM', 'Tokens', 'Tokenizer', 'GitIgnore', 'Ignore', 'Text', 'JSON', 'Automation', 'CI', 'Flatten', 'Repository', 'UTF8', 'Unicode')
            LicenseUri = 'https://opensource.org/licenses/MIT'
            ProjectUri = 'https://github.com/smabedi/ArchiveLens'
            ReleaseNotes = 'Release 0.9.0 adds direct GitHub repository URL support (public and private repos, .git suffixes, /tree/<ref> including slash-containing branches, and scheme-less github.com/owner/repo shorthand) via Private/GitHubClient.ps1 with strict SSRF/HTTPS validation, TLS 1.2 streaming download caps, 4-tier authentication (-GitHubToken, -GitHubTokenPlaintext/-GHToken, GITHUB_TOKEN/GH_TOKEN, GitHub CLI gh auth token, and interactive PAT fallback), automatic owner-repo-<commit>/ wrapper stripping (with -KeepRepoRootFolder), guaranteed temporary ZIP cleanup, and GitHub source metadata across Text, JSON (schemaVersion 1.3.0), and -PassThru outputs. Also upgrades -IgnoreFile to an ordered multi-file parameter with explicit ''.'' shorthand for the current directory .archivelensignore while removing implicit host-directory .archivelensignore auto-discovery for full determinism across local archives and GitHub URLs.'
        }
    }
}