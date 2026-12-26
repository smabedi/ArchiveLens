# Contributing to ArchiveLens

Thank you for your interest in contributing to **ArchiveLens**!

## Development Prerequisites

- Windows 10 or Windows 11
- Windows PowerShell 5.1 and PowerShell 7.4+
- [Pester v5.5+](https://pester.dev/) for running automated tests
- [7-Zip](https://www.7-zip.org/) (`7z.exe` v24.07+ recommended for native `.zst` support; required for testing `.rar`, `.7z`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, and `.zst` extraction)

## Project Layout

ArchiveLens uses the standard zero-build PowerShell modular layout:

```text
ArchiveLens/
├── ArchiveLens.psd1          # Module manifest (single source of truth for ModuleVersion and exports)
├── ArchiveLens.psm1          # Thin loader: runtime setup, $script: constants, deterministic dot-sourcing, exports
├── ArchiveToText.ps1         # CLI script wrapper invoked by ArchiveToText.cmd
├── ArchiveToText.cmd         # Windows CMD launcher (prefers pwsh.exe, falls back to powershell.exe)
├── Install.ps1               # Standalone per-user installer/uninstaller (works without importing ArchiveLens)
├── Public/                   # Exported cmdlets (one public function per file)
│   ├── Convert-ArchiveToText.ps1
│   ├── Find-SevenZipExecutable.ps1
│   └── Uninstall-ArchiveLens.ps1
├── Private/                  # Internal domain-grouped helpers (never exported)
│   ├── ArchiveFormats.ps1
│   ├── CredentialHelpers.ps1
│   ├── DirectoryScanner.ps1
│   ├── FileClassification.ps1
│   ├── GitHubClient.ps1
│   ├── GitLabClient.ps1
│   ├── IgnoreEngine.ps1
│   ├── LifecycleHelpers.ps1
│   ├── PathHelpers.ps1
│   ├── ReportWriters.ps1
│   ├── SevenZipExtraction.ps1
│   ├── TokenEstimator.ps1
│   └── ZipExtraction.ps1
└── Tests/
    └── ArchiveLens.Tests.ps1 # Pester v5 automated test suite
```

- Place **new user-facing cmdlets** in `Public/<Verb>-<Noun>.ps1` and declare them in both `ArchiveLens.psd1` (`FunctionsToExport`) and `ArchiveLens.psm1` (`Export-ModuleMember`).
- Place **internal helpers** in the appropriate domain file under `Private/`. Do not rely on `$PSScriptRoot` inside `Public/` or `Private/` files to locate the module root—use `$script:ModuleRoot` instead.
- Keep `Install.ps1` standalone so it can install or uninstall ArchiveLens without importing the module first.

## Testing Guidelines

1. Never write tests that depend on personal files outside `$env:TEMP`.
2. Ensure all tests pass in **both** Windows PowerShell 5.1 (`powershell.exe`) and PowerShell 7 (`pwsh.exe`):
   ```powershell
   Invoke-Pester -Path .\Tests\ArchiveLens.Tests.ps1 -Output Detailed
   ```
3. Maintain all `.ps1`, `.psm1`, and `.psd1` files (including nested files under `Public/` and `Private/`) with `UTF-8 with BOM` encoding (as configured in `.editorconfig`) so Windows PowerShell 5.1 parses non-ASCII string literals accurately.

## Pull Request Checklist

- [ ] New features or archive behaviors include corresponding Pester v5 tests in `Tests/ArchiveLens.Tests.ps1`.
- [ ] `ArchiveLens.psd1` and `CHANGELOG.md` are updated when adding user-facing changes.
- [ ] Temporary directories created during extraction or testing are deterministically cleaned up in `finally` / `AfterEach` blocks.