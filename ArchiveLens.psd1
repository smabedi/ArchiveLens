@{
    RootModule = 'ArchiveLens.psm1'
    ModuleVersion = '0.10.0'
    GUID = '29e29b8d-eeb8-4819-a679-b4e31d1e577a'
    Author = 'ArchiveLens Contributors'
    CompanyName = 'Open Source'
    Copyright = '(c) 2026 ArchiveLens Contributors. Licensed under MIT.'
    Description = 'Inspects local archives (ZIP, RAR, 7Z, TAR, GZ, TGZ, BZ2, XZ, ZST — including password-protected ZIP, RAR, and 7Z archives), local folders/directories, and public or private GitHub, GitLab, and Hamgit (hamgit.ir) repository URLs safely, consolidating readable text files, file inventory, optional LLM token estimates, .archivelensignore/.gitignore filtering, and diagnostics into a single self-contained UTF-8 text or structured JSON report for LLM, CI/CD, and human inspection.'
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
            Tags = @('Archive', 'Folder', 'Directory', 'GitHub', 'GitLab', 'Hamgit', 'Git', 'URL', 'ZIP', 'RAR', '7Z', 'TAR', 'GZ', 'TGZ', 'BZ2', 'XZ', 'ZST', 'Zstandard', 'Encrypted', 'Password', 'AES', 'ZipCrypto', 'LLM', 'Tokens', 'Tokenizer', 'GitIgnore', 'Ignore', 'Text', 'JSON', 'Automation', 'CI', 'Flatten', 'Repository', 'UTF8', 'Unicode')
            LicenseUri = 'https://opensource.org/licenses/MIT'
            ProjectUri = 'https://github.com/smabedi/ArchiveLens'
            ReleaseNotes = 'Release 0.10.0 adds direct local folder/directory inspection (with safe iterative traversal, symlink/junction protection, default .git directory pruning, self-ingestion guards, and zero temp extraction), adds direct GitLab (gitlab.com) and Hamgit (hamgit.ir) repository URL support (including nested subgroups, /-/tree/<ref> branches, host-scoped glab CLI auth, and distinct source.provider metadata), unifies remote token parameters under -GitToken / -GitTokenPlaintext (-Token) with provider aliases and adds -Path alias to -ArchivePath, renames -IgnoreFile to -IgnoreFiles and -NoIgnoreFile to -NoRootIgnore for clarity, updates the module GUID to a fresh random UUID, and includes security hardening fixes (multi-entry ZIP decompression cap enforcement, Windows PowerShell 5.1 HTTP 308 redirect handling, 7-Zip encryption error precision, collision-proof token placeholders, Windows backslash -ExcludePattern normalization, tightened BZip2/TAR magic checks, and CI/installer improvements).'
        }
    }
}