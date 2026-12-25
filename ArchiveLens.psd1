@{
    RootModule = 'ArchiveLens.psm1'
    ModuleVersion = '0.6.0'
    GUID = '8f9c2d4a-6b1e-4f3a-9c5d-7e2a1b4c8d90'
    Author = 'ArchiveLens Contributors'
    CompanyName = 'Open Source'
    Copyright = '(c) 2026 ArchiveLens Contributors. Licensed under MIT.'
    Description = 'Extracts ZIP, RAR, 7Z, TAR, GZ, TGZ, BZ2, XZ, and ZST archives safely and consolidates readable text files, file inventory, optional LLM token estimates, and diagnostics into a single self-contained UTF-8 text or structured JSON report for LLM, CI/CD, and human inspection.'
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
            Tags = @('Archive', 'ZIP', 'RAR', '7Z', 'TAR', 'GZ', 'TGZ', 'BZ2', 'XZ', 'ZST', 'Zstandard', 'LLM', 'Tokens', 'Tokenizer', 'Text', 'JSON', 'Automation', 'CI', 'Flatten', 'Repository', 'UTF8', 'Unicode')
            LicenseUri = 'https://opensource.org/licenses/MIT'
            ProjectUri = 'https://github.com/smabedi/ArchiveLens'
            ReleaseNotes = 'Release 0.6.0 adds the Token & Context Budget Estimator (-EstimateTokens and -TokenizerModel) with lazy-compiled multilingual/code heuristic calibration profiles across Text, JSON (schemaVersion 1.1.0), -ListOnly, -DeepScan, -Stdout, and -PassThru modes.'
        }
    }
}