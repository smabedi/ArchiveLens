# Changelog

All notable changes to **ArchiveLens** will be documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [0.10.0] - 2026-12-26

### Added
- **Direct Local Folder / Directory Inspection (`Private/DirectoryScanner.ps1`):** Pass any local directory path (including `.`) directly to `-ArchivePath` (new alias `-Path`) with zero temporary extraction. Features iterative stack-based traversal enforcing `-MaxEntryCount` and `-MaxTotalSizeMB` incrementally, directory symlink/junction non-traversal and file reparse-point skipping, default `.git/` directory pruning (bypassable via `-IncludeGit`), self-ingestion exclusion of active output/staging files, sibling default report naming (`<FolderName>.txt`/`.json` with safe drive-root fallback), `ArchiveFormat: DIRECTORY`, `Input Directory` Text Section A header, and full interoperability with `.archivelensignore`, `-UseGitIgnore`, `-ListOnly`, `-DeepScan`, `-EstimateTokens`, `-AsJson`, and `-Stdout`.
- **Direct GitLab (`gitlab.com`) & Hamgit (`hamgit.ir`) Repository URL Support (`Private/GitLabClient.ps1`):** Pass public or private GitLab and Hamgit URLs (`https://gitlab.com/group/[subgroup/]project[.git]`, `.../-/tree/<ref>` including slash-containing branch names, `https://hamgit.ir/group/[subgroup/]project`, or scheme-less `gitlab.com/...` / `hamgit.ir/...` shorthand) directly to `-ArchivePath` / `-Path`. Includes strict HTTPS/host allowlisting, embedded-credential rejection, additive TLS 1.2 + PS 5.1 `HTTP 308` redirect handling, streaming `-MaxTotalSizeMB` caps, 4-tier authentication (unified parameters, `HAMGIT_TOKEN`/`GITLAB_TOKEN`/`GL_TOKEN`, host-scoped `glab config get token --host <host>`, and masked interactive PAT fallback), automatic zipball wrapper stripping (`-KeepRepoRootFolder` opt-out), and distinct JSON `schemaVersion` `"1.3.0"` `source.provider` values (`"github"`, `"gitlab"`, `"hamgit"`), Text Section A `Source Provider`, and `-PassThru` `SourceProvider`.
- **Unified Remote Git & Input Parameter UX:** Generalized remote token parameters to `-GitToken` (`[SecureString]`; aliases `-GitHubToken`, `-GitLabToken`) and `-GitTokenPlaintext` (aliases `-Token`, `-GHToken`, `-GLToken`, `-GitHubTokenPlaintext`, `-GitLabTokenPlaintext`), and added `[Alias('Path')]` to `-ArchivePath` across both `Convert-ArchiveToText` and `ArchiveToText.ps1`.

### Changed & Fixed
- **Breaking (Pre-1.0) Ignore Parameter Renames:** Renamed `-IgnoreFile` to `-IgnoreFiles` (reflecting ordered multi-file support, including diagnostic labels `-IgnoreFiles: <file>`) and renamed `-NoIgnoreFile` to `-NoRootIgnore` to clarify that it suppresses only auto-discovered source-root `.archivelensignore` files without disabling `-UseGitIgnore` or explicit `-IgnoreFiles`.
- **Fresh Module GUID:** Updated `ArchiveLens.psd1` module GUID to a newly generated random UUID (`29e29b8d-eeb8-4819-a679-b4e31d1e577a`).
- **Multi-Entry ZIP Decompression Cap Hardening (`Private/ZipExtraction.ps1`):** Tracked actual decompressed bytes written across all entries inside `Expand-ZipArchiveSafely` and synced cumulative totals after each entry so crafted archives with spoofed `Length = 0` Central Directory headers cannot bypass `-MaxTotalSizeMB` across multiple files; also safely skips literal `.` ZIP entries during both extraction and `-ListOnly`.
- **7-Zip Encryption Error & Listing Accuracy (`Private/SevenZipExtraction.ps1`):** Removed the overly broad bare `|Encrypted` regex alternative in `Test-SevenZipEncryptionErrorText` so non-encryption errors on unencrypted archives whose paths contain `"Encrypted"` are never misclassified as password errors, and preserved non-directory entries in fast `-ListOnly` when `7z l -slt` omits `Size =`.
- **Windows PowerShell 5.1 `HTTP 308` Redirect Support (`Private/GitHubClient.ps1` & `Private/GitLabClient.ps1`):** Handled throwing `3xx` responses (including `308 Permanent Redirect` on renamed/transferred repositories under .NET Framework 4.x) while keeping strict host allowlisting and API-host-only `Authorization` header scoping, and corrected redirect verbose logging when hops remain on the primary API host.
- **Credential Scrubbing (`Private/CredentialHelpers.ps1`):** Extended `Remove-ArchiveLensSensitiveText` to scrub `PRIVATE-TOKEN` / `JOB-TOKEN` headers, `private_token` query parameters, and GitLab/Hamgit token formats (`glpat-*`, `gloas-*`, `glrt-*`, etc.).
- **Collision-Proof Token Placeholder Replacement (`Private/ReportWriters.ps1`):** Isolated Section A rendering from Sections B and C in `Write-ArchiveLensTextReport` so filenames containing the internal placeholder string are never altered, and replaced JSON `estimatedTotalTokens` via an unquoted sentinel integer regex so earlier JSON string fields cannot hijack substitution.
- **Filter & Binary Signature Fixes (`Private/FileClassification.ps1`):** Normalized Windows backslashes (`\`) to `/` in `-ExcludePattern` matching, and tightened `Test-MagicBinarySignature` for BZip2 (`BZh[1-9]` + block/empty-stream magic) and POSIX/GNU TAR (`>= 512` bytes with `ustar\0`/`ustar ` and NUL-padded header fields) to avoid false positives on plain text.
- **Installer, Lifecycle, Ignore Engine, CLI Help & CI:** Kept `Install.ps1` shared CLI launcher (`%LOCALAPPDATA%\Programs\ArchiveLens\bin`) pinned to the highest installed version during side-by-side installs, tightened active-session `$env:PATH` add/remove handling in `Install.ps1` and `Private/LifecycleHelpers.ps1`, removed unused `-ResolvedArchivePath` from `New-ArchiveLensIgnoreRuleSet` and added `-DisableSingleRootWrapperDiscovery` for local directories, completed all missing `.PARAMETER` help blocks in `ArchiveToText.ps1`, fixed broken Markdown link syntax in `README.md` code examples, added a release tag-vs-manifest version guard in `.github/workflows/ci.yml`, and updated the Windows PowerShell 5.1 CI job to explicitly exercise the `ArchiveToText.cmd` PS 5.1 fallback branch.

## [0.9.0] - 2026-12-25

### Added
- Direct GitHub repository URL support in `-ArchivePath`, accepting public and private repositories via `https://github.com/owner/repo`, `https://github.com/owner/repo.git`, `https://github.com/owner/repo/tree/<ref>` (including branch names containing slashes such as `/tree/feat/oauth-flow`), and scheme-less `github.com/owner/repo` shorthand.
- Dedicated `Private/GitHubClient.ps1` transport and authentication helper featuring strict HTTPS/host allowlisting (SSRF prevention), embedded-credential rejection (`user:pass@github.com`), additive TLS 1.2 enablement for Windows PowerShell 5.1, controlled redirect handling that never forwards `Authorization` headers to `codeload.github.com` or untrusted hosts, and streaming byte-limit enforcement tied to `-MaxTotalSizeMB`.
- 4-tier GitHub authentication cascade: (1) `-GitHubToken` (`[SecureString]`) / `-GitHubTokenPlaintext` (alias `-GHToken`), (2) `$env:GITHUB_TOKEN` / `$env:GH_TOKEN`, (3) silent GitHub CLI auto-discovery (`gh auth token`), and (4) single-retry interactive `Read-Host -AsSecureString` PAT prompt on HTTP `401`/`404` when interactive.
- Automatic stripping of GitHub's auto-generated `owner-repo-<commit>/` wrapper folder by default so relative paths and root `.archivelensignore` / `.gitignore` rules evaluate cleanly from repository root, with `[switch]$KeepRepoRootFolder` to preserve it on demand.
- Smart current-working-directory default output naming (`<owner>-<repo>.txt` or `.json`) when `-OutputPath` is omitted for GitHub URLs, plus guaranteed cleanup of temporary `ArchiveLens_GitHub_<GUID>.zip` downloads in `finally`.
- GitHub source metadata across all outputs: Text Section A emits `Source Repository`, `Source URL`, and optional `Git Ref` without pointing `Input Archive` at a deleted temp file; JSON output emits `schemaVersion` `"1.3.0"` with a structured `"source"` object (`provider`, `repository`, `url`, `ref`) while keeping local archive JSON at `"1.2.0"` unchanged; `-PassThru` adds `SourceRepository`, `SourceUrl`, and `SourceRef`.
- Actionable HTTP and network error translation for `401` (invalid/expired token), `403` (rate limit with UTC reset timestamp, secondary rate limits, or missing PAT permissions), `404` (missing repo/ref or private repo), and timeouts/network failures.

### Changed & Fixed
- Upgraded `-IgnoreFile` to an ordered multi-file parameter with explicit `.` shorthand for the current working directory's `.archivelensignore` while removing implicit host-directory `.archivelensignore` auto-discovery for full determinism across local archives and GitHub repository URLs.
- Generalized `Resolve-ArchiveLensSecret` in `Private/CredentialHelpers.ps1` for ordered multi-environment-variable resolution and expanded `Remove-ArchiveLensSensitiveText` to scrub `Authorization` headers, GitHub PAT formats (`gh*_*`, `github_pat_*`), embedded URL credentials, and signed query tokens.
- Hardened Section 2 interactive `-ArchivePath` prompting in `Public/Convert-ArchiveToText.ps1` to use `Test-ArchiveLensInteractiveAllowed`.

## [0.8.0] - 2026-12-25

### Added
- Graceful password handling for encrypted `.zip` (ZipCrypto and WinZip AES-128/192/256), `.rar`, and `.7z` archives (both content-encrypted and header-encrypted) via `-Password` (`[SecureString]`), `-PasswordPlaintext` (alias `-Pass`), the `ARCHIVELENS_PASSWORD` environment variable, and masked interactive `Read-Host -AsSecureString` prompts (up to 3 attempts when interactive I/O is available and `-NoInteractive` is not set).
- Reusable internal credential and OPSEC module (`Private/CredentialHelpers.ps1`) enforcing strict precedence (`-Password` -> `-PasswordPlaintext` -> `ARCHIVELENS_PASSWORD` -> interactive prompt), immediate `SecureString` conversion, `Marshal.ZeroFreeBSTR` cleanup in `finally` blocks, caller-owned `SecureString` preservation, and sensitive output scrubbing.
- Deterministic ZIP encryption detection (`Test-ZipArchiveEncrypted` in `Private/ZipExtraction.ps1`) inspecting ZIP and ZIP64 Central Directory bit flags (`0x0001` / `0x0040`) and WinZip AES compression method `99`, seamlessly routing encrypted `.zip` archives through `7z.exe` with an actionable installation error when 7-Zip is unavailable.
- Zero-extraction fast `-ListOnly` metadata inspection for content-encrypted archives with unencrypted headers (reporting `Encrypted (Metadata only; not decrypted)` without prompting for a password), while decrypting seamlessly for header-encrypted archives, `-ListOnly -DeepScan`, and full extraction.
- Encryption reporting across all outputs: Text Section A emits `Encryption         : Encrypted (Decrypted successfully)` (or `Encrypted (Metadata only; not decrypted)` in fast `-ListOnly`) when encrypted (leaving unencrypted reports backward-compatible), JSON output bumps `schemaVersion` to `"1.2.0"` with root `"isEncrypted": true/false` (never the password), and `-PassThru` adds `IsEncrypted` and `WasDecrypted` properties.

### Changed & Fixed
- Replaced PowerShell call-operator invocation of `7z.exe` in `Private/SevenZipExtraction.ps1` with direct `System.Diagnostics.Process` execution featuring Win32 `CommandLineToArgvW` argument quoting (fixing Windows PowerShell 5.1 quote/backslash password hazards), `-sccUTF-8` console output, closed redirected `stdin` (deadlock-proof), unencrypted-first `-p-` probing, and automatic temporary directory cleanup between interactive retry attempts.
- Hardened interactive prompt gating (`Test-ArchiveLensInteractiveAllowed`) to prevent stdout pollution when `-Stdout` or `-AsJson` is piped to external processes (`[Console]::IsOutputRedirected`).
- Fixed duplicate `$archiveFormat` assignment and ensured `-SevenZipFastListOnly` ignore-file warnings trigger accurately when encrypted `.zip` archives route through 7-Zip.

## [0.7.0] - 2026-12-25

### Added
- `.gitignore`-compliant exclusion engine (`Private/IgnoreEngine.ps1`) supporting automatic `.archivelensignore` discovery, opt-in archive `.gitignore` evaluation (`-UseGitIgnore`), explicit custom ignore files (`-IgnoreFile`), an audit escape hatch (`-NoIgnoreFile`), and optional POSIX case-sensitive matching (`-CaseSensitiveIgnore`, case-insensitive by default on Windows).
- Full `.gitignore` pattern semantics: comments (`#` and escaped `\#`), unescaped trailing space stripping (`\ ` preserved), negation (`!` with directory-pruning semantics), directory-only trailing `/`, root/internal `/` anchoring, multi-segment `**` (`**/temp/**`, `logs/**/*.log`, `a/**/b`), single-segment `*` / `?`, and character classes `[a-z]` / `[!a-z]`, executed via a lazy-compiled linear-time C# 5.0 matcher (with pure PowerShell fallback) immune to regex ReDoS backtracking.
- Strict layered precedence (last-match-wins) that always prioritizes `.archivelensignore` over `.gitignore`: (1) archive `.gitignore` files when `-UseGitIgnore` is set (shallowest to deepest, excluding `.git/`), (2) archive root or single-root-wrapper `.archivelensignore`, (3) host directory `.archivelensignore`, and (4) explicit `-IgnoreFile`.
- Authoritative OPSEC enforcement: default `.git` exclusion (unless `-IncludeGit`), `-ExcludeSensitive`, and explicit CLI `-ExcludePattern` execute before the ignore engine so untrusted `!` negation rules (such as `!.env`) can never un-exclude protected files.
- Untrusted input guards capping ignore files at `1 MB` and validating strict text decoding (rejecting binary/NUL payloads; auto-discovered invalid ignore files warn and skip safely, while invalid explicit `-IgnoreFile` fails fast with `InvalidDataException` or `FileNotFoundException`).
- Zero-extraction in-memory `.archivelensignore` and `.gitignore` stream reading for `.zip` archives during fast `-ListOnly`, plus actionable warnings when archive-embedded ignore files are encountered in 7-Zip formats during fast `-ListOnly` without `-DeepScan`.

- First-class Windows CMD CLI enhancements in `ArchiveToText.ps1`: built-in `-Help` (`/?`, `-?`, `-h`, `--help`) and `-Version` (`--version`) flags, plus comma-separated `-ExcludePattern` expansion (e.g., `-ExcludePattern "*.min.js,dist/*"`) for multi-pattern exclusions from `cmd.exe`.

### Changed & Fixed
- Hardened `ArchiveToText.cmd` against current-directory binary hijacking (`setlocal EnableExtensions`, `NoDefaultCurrentDirectoryInExePath=1`, strictly `%PATH%`-based `pwsh.exe` resolution via `%%~$PATH:I`, and explicit `%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe` fallback).
- Normalized leading `./` segments consistently across fast `-ListOnly` (`Private/ZipExtraction.ps1` and `Private/SevenZipExtraction.ps1`) via `ConvertTo-ArchiveRelativePath` (`Private/PathHelpers.ps1`) so fast dry-runs and extracted scans match identically.
- Ordered `-ExcludeSensitive` ahead of `-ExcludePattern` and ignore rules in `Get-FileMetadataExclusion` for strict security-first evaluation.

## [0.6.0] - 2026-12-25

### Added
- Token & Context Budget Estimator (`-EstimateTokens`) with calibrated heuristic profiles via `-TokenizerModel` (`heuristic`, `cl100k_base`, `o200k_base`, `claude`) to evaluate per-file, total content, and full-report LLM token consumption.
- High-performance estimation engine in `Private/TokenEstimator.ps1` using a lazy, once-per-session C# 5.0-compatible static helper (zero startup cost when `-EstimateTokens` is not used, zero external dependencies, and automatic pure `.NET` UTF-8 fallback if dynamic compilation is restricted) calibrated for ASCII prose/code syntax and multilingual scripts (Persian/Arabic, CJK, Cyrillic, Latin-Extended, and emoji/surrogate pairs).
- Zero-duplicate-I/O integration computing per-file token counts directly from in-memory decoded text during Pass 2 (or Pass 1 during `-ListOnly -DeepScan`) while preserving O(1) memory disk streaming for large reports.
- Extended Text report output when `-EstimateTokens` is active: adds `Tokenizer Profile`, `Estimated Tokens (Content)`, and `Estimated Tokens (Report)` to Section A, a `Tokens` column (`~<N>` / `-`) to Section B, and `Tokens= ~<Y>` to Section D file metadata headers (leaving default runs without `-EstimateTokens` byte-for-byte unchanged).
- Extended JSON report output (`schemaVersion: "1.1.0"` when `-EstimateTokens` is active; `"1.0.0"` unchanged by default) adding `summary.tokenizerModel`, `summary.tokenEstimationMethod`, `summary.estimatedContentTokens`, `summary.estimatedTotalTokens`, `inventory[].estimatedTokens`, and `files[].estimatedTokens`.
- Seamless `-ListOnly` composition: `-ListOnly -DeepScan -EstimateTokens` computes decoded content estimates without embedding contents, while fast `-ListOnly -EstimateTokens` approximates tokens from `SizeBytes` without disk extraction and labels estimates as size-based.
- Added `TokenizerModel`, `EstimatedContentTokens`, and `EstimatedTotalTokens` properties to `-PassThru` summary objects (`$null` when `-EstimateTokens` is omitted) and a `Token Estimate:` banner line in non-`-Stdout` CLI runs (`ArchiveToText.ps1`).
- Emits a warning (routed to `stderr` in `-Stdout` CLI mode) when `-TokenizerModel` is explicitly supplied without `-EstimateTokens`.

## [0.5.1] - 2026-12-25

### Changed & Fixed
- Refactored the monolithic `ArchiveLens.psm1` into the standard PowerShell modular layout (`Public/` one-cmdlet-per-file + domain-grouped `Private/` helpers + thin deterministic `ArchiveLens.psm1` loader) with zero behavioral regressions.
- Made `ArchiveLens.psd1` the single source of truth for `$script:ModuleVersion` at module load time and removed the unused private `Expand-RarArchiveSafely` wrapper.
- Updated `Install.ps1` and `Private/LifecycleHelpers.ps1` to install and synchronize `Public/` and `Private/` directories alongside root files, with full backward compatibility when coexisting with or rolling back to legacy flat releases (`0.1.0`–`0.5.0`).
- Fixed a destination-cleanup bug (`Remove-Item -LiteralPath "$dir\*"`) in both `Install.ps1` and CLI synchronization so upgrades and downgrades cleanly remove stale files and subdirectories instead of leaving leftover `Public/` or `Private/` folders in `bin\`.
- Updated `.github/workflows/ci.yml` release packaging to include `Public/` and `Private/` directories and verify nested script entries inside the generated GitHub Release `.zip`.
- Buffered `7z l -slt` entry parsing in `Invoke-SevenZipSinglePass` so `.7z` directory entries (where `Attributes = D` appears after `Size = 0`) are no longer miscounted as empty text files during fast `-ListOnly` scans.
- Hardened TAR pre-inspection symlink detection in `Invoke-SevenZipSinglePass` to match 7-Zip's `Symbolic Link =` (with space) and POSIX `Mode = l...` fields before extraction.
- Documented the modular `Public/` + `Private/` repository layout and contribution placement rules in `CONTRIBUTING.md`, and updated the recommended minimum 7-Zip version for native `.zst` support to `v24.07+`.

## [0.5.0] - 2026-12-24

### Added
- Structured JSON Output (`-AsJson`) for automated pipelines, external tools, and CI/CD inspection, formatted with deterministic key ordering, UTF-8 (no BOM) encoding, LF line endings, and RFC 8259 compliant escaping (`schemaVersion: "1.0.0"`).
- Universal stdout streaming switch (`-Stdout`) across full text reports, `-ListOnly` text inventories, and JSON reports—working identically in Windows PowerShell 5.1, PowerShell 7+, and Windows CMD without disk writes or summary banner pollution (with `-OutputPath -` and `-OutputPath $null` retained as compatibility aliases).
- Automatic JSON mode detection whenever `-OutputPath` ends with `.json` (even if `-AsJson` is omitted).
- Smart default `.json` output naming (`<BaseName>.json`, stripping compound `.tar.*` suffixes) when `-AsJson` is supplied without `-OutputPath`.
- Seamless `-ListOnly -AsJson` composition: omits the `"files"` array and streams JSON metadata, summary, and inventory directly to stdout by default, or writes atomically to disk when combined with `-SaveReport`.
- Added `OutputFormat` (`Text` or `JSON`) property to `-PassThru` summary objects.

### Changed & Fixed
- Extracted shared metadata exclusion rules (`Get-FileMetadataExclusion`), Pass 2 file verification (`Read-VerifiedEntryContent`), JSON serialization (`ConvertTo-ArchiveLensJsonReport`), and text report rendering (`Write-ArchiveLensTextReport`) into dedicated private helpers to eliminate code duplication between full extraction and `-ListOnly` modes.
- Removed a stray trailing backtick in `ArchiveToText.ps1` and displayed `(Console Only - Not Saved)` when `-ListOnly` runs without `-SaveReport`.
- Avoided creating an unused temporary extraction directory when `-ListOnly` runs without `-DeepScan` on compressed stream formats.

## [0.4.0] - 2026-11-26

### Added
- Fast Inventory / Dry-Run Mode (`-ListOnly`). Scans and inspects archives directly to console output without extracting file contents into the final report.
- Deep Classification Modifier (`-DeepScan`). When combined with `-ListOnly`, temporarily extracts the archive to run strict byte-level magic signature and encoding checks without dumping text contents into the final output.
- Parameter `-SaveReport` to complement `-ListOnly`, enabling disk file generation of the structural report without full content embedding.
- Internal optimization: ZIP entries are inspected purely via `[System.IO.Compression.ZipArchive]::OpenRead()` and 7-Zip processing utilizes `l -slt` strictly for pre-pass metadata checks.
    - *Note on Footprint:* For direct containers (`.zip`, `.rar`, `.7z`, `.tar`), a standard `-ListOnly` avoids the file system entirely. Compound streams (like `.tar.gz`) still require a temporary outer-layer extraction to safely inspect the inner `.tar` payload.
    - *Note on Classification:* Because standard dry-runs avoid disk extraction, files are marked as `Unverified` and classified using surface-level extension heuristics. Use `-ListOnly -DeepScan` to guarantee exact UTF encoding and disguised binary detection.

## [0.3.0] - 2026-10-22

### Added

- Built-in `Uninstall-ArchiveLens` cmdlet exported by the module, enabling full or version-targeted uninstallation
  directly from any PowerShell session without needing the original release `Install.ps1` script.
- Side-by-side semantic versioned installation layout (`Modules\ArchiveLens\<Version>\` without a `v` folder prefix).
- Installation version management switches in `Install.ps1`:
    - `-CleanInstall`: Installs the current version and removes all other version folders.
    - `-RemoveOlderVersions`: Installs the current version and removes only version folders strictly older than the
      current version.
- Granular uninstallation filters in both `Uninstall-ArchiveLens` and `Install.ps1 -Uninstall`:
    - `-TargetVersion <String>`: Removes only the matching version folder.
    - `-RemoveOlderThan <String>`: Removes version folders strictly less than the target version.
    - `-RemoveOlderThanOrEqualTo <String>`: Removes version folders less than or equal to the target version.
- Automatic version string sanitization (strips leading `v`/`V` prefixes and compares versions accurately via
  `[System.Version]`).
- Automatic cleanup of the shared CLI launcher (`%LOCALAPPDATA%\Programs\ArchiveLens\bin`) and User `PATH` entry when
  targeted uninstallation removes the last remaining version on the system, or automatic synchronization of the CLI
  launcher to the highest remaining version when other versions remain.

## [0.2.0] - 2026-10-22

### Added

- Support for seven additional archive and compressed stream formats via 7-Zip (`7z.exe`): `.7z`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, and `.zst`.
- Automatic two-stage extraction and pre-inspection for compound TAR archives (`.tar.gz`, `.tgz`, `.tar.bz2`, `.tar.xz`, `.tar.zst`, as well as any `.gz`/`.bz2`/`.xz`/`.zst` stream whose inner payload carries a POSIX `ustar` header).
- Smart default output path resolution (`Get-ArchiveDefaultOutputPath`) that strips full compound `.tar.*` suffixes (e.g., `Project.tar.gz` -> `Project.txt`).
- Post-extraction disk size and entry count verification in `Invoke-SevenZipSinglePass` to guard against compressed stream formats that omit uncompressed length metadata in headers.
- Magic binary signatures in `Test-MagicBinarySignature` for 7-Zip (`7z`), XZ (`FD 37 7A 58 5A 00`), Zstandard (`28 B5 2F FD`), BZip2 (`BZh`), and POSIX TAR (`ustar`).

## [0.1.0] - 2026-10-20

### Added

- Initial public release of **ArchiveLens** (`Convert-ArchiveToText` / `ArchiveToText`).
- Safe `.zip` extraction using `System.IO.Compression.ZipFile` with pre-extraction Zip-Slip path traversal validation,
  entry count limits (`-MaxEntryCount`), and cumulative uncompressed byte caps (`-MaxTotalSizeMB`).
- `.rar` archive support via 7-Zip (`7z.exe`) with automatic discovery (`Find-SevenZipExecutable`) and pre-extraction
  `7z l -slt` header inspection.
- Multi-stage text and binary classification engine supporting UTF-8 (with and without BOM), UTF-16 LE/BE, UTF-32 LE/BE,
  magic byte header signatures, NUL-byte rejection, control-character plausibility checks, and configurable legacy
  fallback code pages (`-FallbackEncodingCodePage`).
- Deterministic 5-section self-contained report format (Summary, Full Inventory, Skipped/Excluded/Failed List, Readable
  Contents, and Final Status).
- Atomic staging file report generation and overwrite protection (`-Force`).
- Optional `-ExcludeSensitive` and `-ExcludePattern` filtering.
- Per-user installer (`Install.ps1`), Windows CMD wrapper (`ArchiveToText.cmd`), Pester v5 automated test suite
  (`Tests/ArchiveLens.Tests.ps1`), and GitHub Actions CI workflow (`.github/workflows/ci.yml`).