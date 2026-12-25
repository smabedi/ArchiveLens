# ArchiveLens

**ArchiveLens** (`Convert-ArchiveToText` / `ArchiveToText`) is a security-conscious Windows command-line utility and
PowerShell module that inspects `.zip`, `.rar`, `.7z`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, and `.zst` archives
(including
compound `.tar.gz`, `.tar.bz2`, `.tar.xz`, and `.tar.zst` bundles) and consolidates their file inventory, diagnostics,
optional LLM token estimates, and readable text contents into a single, deterministic UTF-8 `.txt` or structured `.json`
report.

## Purpose & Use Cases

Modern Large Language Models (LLMs), automated CI/CD checks, and code analysis workflows frequently need to inspect an
entire software repository, configuration bundle, or documentation archive at once. Uploading raw archives is often
unsupported or opaque.

ArchiveLens solves this by producing a **self-contained inspection report** (human/LLM-readable text or machine-readable
JSON) that immediately shows:

- Which archive was processed, when, and whether any errors occurred.
- Approximate per-file, content, and full-report LLM token budgets (when `-EstimateTokens` is enabled).
- A complete, deterministically sorted inventory of every file inside the archive.
- Explicit reasons for every skipped binary file, excluded path (`.git`, sensitive files), or failed decode.
- The exact relative path and text contents of every readable file.

---

## Key Features

- **Cross-Shell Usability:** Use `Convert-ArchiveToText` (or alias `ArchiveToText`) in **PowerShell 7** and **Windows
  PowerShell 5.1**, or `ArchiveToText` directly in **Windows CMD**.
- **Token & Context Budget Estimator (`-EstimateTokens` / `-TokenizerModel`):** Quickly budget LLM context window usage
  per file, across total extracted content, and for the entire generated report using fast, deterministic heuristic
  calibration profiles (`heuristic`, `cl100k_base`, `o200k_base`, `claude`) tailored for source code and multilingual
  scripts (Persian/Arabic, CJK, Cyrillic, emoji).
- **Structured JSON Output (`-AsJson`) & Universal Stdout Piping (`-Stdout`):** Emit deterministic, RFC 8259 compliant
  UTF-8 (no BOM) JSON or text reports either to disk or directly to `stdout` for seamless integration with
  `ConvertFrom-Json`, `jq`, `Set-Clipboard`, Python, and CI/CD pipelines.
- **Fast Dry-Run Inventory (`-ListOnly` / `-DeepScan`):** Inspect archive contents without embedding full file text,
  with optional byte-level classification via `-DeepScan` and fast size-based or decoded token budgeting via
  `-EstimateTokens`.
- **Comprehensive Archive & Stream Support:**
    - `.zip`: Native `.NET` streaming inspection (`System.IO.Compression`).
    - `.rar`, `.7z`, `.tar`: Automated **7-Zip (`7z.exe`)** container inspection and extraction.
    - `.gz`, `.tgz`, `.bz2`, `.xz`, `.zst`: Automated single-stream decompression **and** automatic two-stage TAR
      extraction
      for `.tar.gz`, `.tar.bz2`, `.tar.xz`, `.tar.zst`, and `.tgz` archives.
- **Unicode & Multilingual Accuracy:** Strict BOM and byte-stream validation supporting UTF-8 (with/without BOM), UTF-16
  LE/BE, UTF-32 LE/BE, and configurable legacy fallback code pages—preserving Persian (فارسی), Arabic (العربية),
  Chinese, Cyrillic, and source code symbols without silent replacement corruption.
- **Multi-Layered Binary Detection:** Combines known binary extension filtering, magic header byte signatures (`MZ`,
  `ELF`, `PNG`, `PDF`, `SQLite`, `PK`, `Rar!`, `7z`, `XZ`, `ZST`, `BZh`, `GZIP`, `ustar`), NUL-byte scanning, and
  post-decode control-character plausibility checks.
- **Hardened Extraction Security:** Blocks Zip-Slip path traversal (`..\`), symbolic link/reparse escapes, and resource
  exhaustion (configurable entry count, per-file size, and cumulative uncompressed size caps verified both pre- and
  post-extraction).
- **Atomic Output Protection:** Never overwrites existing reports unless `-Force` is supplied, and writes to a staging
  file first so fatal extraction errors never leave behind a corrupt or misleading report.

---

## Supported Platforms & Dependencies

- **Operating System:** Windows 10 / Windows 11 / Windows Server 2016+
- **Shells:** Windows PowerShell 5.1, PowerShell 7+, and Windows Command Prompt (`cmd.exe`)
- **Dependencies:**
    - `.zip` archives: Zero external dependencies (uses built-in `.NET` `System.IO.Compression`).
    - `.rar`, `.7z`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, `.zst` archives: Requires **[7-Zip](https://www.7-zip.org/)**
      (`7z.exe`, v24.07+ recommended for native `.zst` support) installed in a standard directory
      (`C:\Program Files\7-Zip`),
      registered in the Windows Registry, on your `PATH`, or supplied via `-SevenZipPath`.

---

## Installation

ArchiveLens installs per-user with **side-by-side semantic versioning** and **does not require Administrator
privileges**.

Clone or download this repository and open **PowerShell** in the project folder:

```powershell
# Default install: installs 0.6.0 into Modules\ArchiveLens\0.6.0\ alongside any other versions
.\Install.ps1 -AddToPath

# Install 0.6.0 and remove any older version folders (< 0.6.0)
.\Install.ps1 -RemoveOlderVersions -AddToPath

# Clean install: install 0.6.0 and delete all other version folders
.\Install.ps1 -CleanInstall -AddToPath
```

This script:

1. Copies the `ArchiveLens` module to versioned subdirectories under your user PowerShell module directories for both
   **PowerShell 7** (`Documents\PowerShell\Modules\ArchiveLens\0.6.0`) and **Windows PowerShell 5.1**
   (`Documents\WindowsPowerShell\Modules\ArchiveLens\0.6.0`).
2. Installs the command-line wrapper (`ArchiveToText.cmd` and runtime scripts) to
   `%LOCALAPPDATA%\Programs\ArchiveLens\bin`.
3. Adds `%LOCALAPPDATA%\Programs\ArchiveLens\bin` to your user `PATH` (when `-AddToPath` is specified).

### Uninstallation

Once installed, you do **not** need to keep the downloaded release folder to uninstall or manage versions. You can run
the built-in `Uninstall-ArchiveLens` cmdlet from any PowerShell window (or use `.\Install.ps1 -Uninstall` from the
repository folder).

All version parameters accept strings with or without a leading `v`/`V` prefix (e.g., `0.5.1` or `v0.5.1`):

```powershell
# Default uninstall: removes all installed versions, the CLI wrapper, and the User PATH entry
Uninstall-ArchiveLens

# Remove only a specific version
Uninstall-ArchiveLens -TargetVersion v0.1.0

# Remove versions strictly older than 0.6.0
Uninstall-ArchiveLens -RemoveOlderThan 0.6.0

# Remove versions older than or equal to 0.5.1
Uninstall-ArchiveLens -RemoveOlderThanOrEqualTo v0.5.1
```

*(Note: All flags above are also supported on `.\Install.ps1 -Uninstall`.)*

If a targeted uninstallation leaves zero versions of `ArchiveLens` on the system, `Uninstall-ArchiveLens` (and
`Install.ps1 -Uninstall`) automatically cleans up the shared CLI launcher and User `PATH` entry.

---

## Usage Examples

### PowerShell (5.1 & 7+)

```powershell
# Basic text report (outputs C:\Projects\MyRepo.txt)
Convert-ArchiveToText "C:\Projects\MyRepo.zip"

# Estimate LLM tokens using the default heuristic profile or a calibrated model profile
Convert-ArchiveToText "C:\Projects\MyRepo.zip" -EstimateTokens
Convert-ArchiveToText "C:\Projects\MyRepo.zip" -EstimateTokens -TokenizerModel o200k_base -Force

# Fast dry-run context budget check without extracting files to disk (size-based approximation)
Convert-ArchiveToText "C:\Projects\MyRepo.zip" -ListOnly -EstimateTokens

# Accurate dry-run token count via temporary extraction without dumping file contents
Convert-ArchiveToText "C:\Projects\MyRepo.zip" -ListOnly -DeepScan -EstimateTokens -TokenizerModel claude

# Stream a full text report straight to stdout / clipboard (no file created)
Convert-ArchiveToText "C:\Projects\MyRepo.zip" -Stdout | Set-Clipboard

# Stream a dry-run text inventory to stdout for filtering
Convert-ArchiveToText "C:\Projects\MyRepo.zip" -ListOnly -Stdout | Select-String '\[Skipped'

# Extract a compound .tar.gz archive (outputs C:\Releases\Source.txt)
Convert-ArchiveToText "C:\Releases\Source.tar.gz"

# Generate structured JSON report (outputs C:\Projects\MyRepo.json)
Convert-ArchiveToText "C:\Projects\MyRepo.zip" -AsJson

# Auto-detect JSON mode from .json extension, exclude secrets, and overwrite
Convert-ArchiveToText "C:\Backups\App.7z" -OutputPath "C:\Reports\AppReport.json" -ExcludeSensitive -Force

# Pipe pure JSON with token metrics directly to PowerShell automation (schemaVersion 1.1.0)
$data = Convert-ArchiveToText "C:\Projects\MyRepo.zip" -AsJson -Stdout -EstimateTokens -TokenizerModel cl100k_base | ConvertFrom-Json
$data.summary | Select-Object tokenizerModel, estimatedContentTokens, estimatedTotalTokens
$data.inventory | Sort-Object estimatedTokens -Descending | Select-Object -First 5 relativePath, estimatedTokens

# Fast dry-run JSON inventory to stdout (omits "files" array, writes nothing to disk)
$inv = Convert-ArchiveToText "C:\Projects\MyRepo.zip" -ListOnly -AsJson | ConvertFrom-Json
$inv.summary

# Save a deep-scanned JSON inventory (omits "files") to disk
Convert-ArchiveToText "C:\Projects\MyRepo.zip" -ListOnly -DeepScan -AsJson -SaveReport -Force

# Exclude specific glob patterns and return a summary object for scripting
$result = Convert-ArchiveToText "C:\Projects\Web.tar.zst" -ExcludePattern '*.min.js', 'dist/*' -EstimateTokens -PassThru
```

### Windows Command Prompt (`cmd.exe`) & Pipelines

```cmd
ArchiveToText "C:\Projects\MyRepo.zip"
ArchiveToText "C:\Projects\MyRepo.zip" -EstimateTokens -TokenizerModel o200k_base
ArchiveToText "C:\Releases\Source.tar.xz" "C:\Reports\SourceReport.txt" -ExcludeSensitive -Force

REM Stream full text report to clipboard without creating a file
ArchiveToText "C:\Projects\MyRepo.zip" -Stdout | clip

REM Generate JSON file (outputs C:\Projects\MyRepo.json)
ArchiveToText "C:\Projects\MyRepo.zip" -AsJson

REM Pipe pure UTF-8 JSON to jq in CI/CD or automation scripts
ArchiveToText "C:\Projects\MyRepo.zip" -AsJson -Stdout -EstimateTokens | jq ".summary"
ArchiveToText "C:\Projects\MyRepo.zip" -ListOnly -AsJson | jq ".inventory[] | select(.status == \"Skipped\")"
```

---

## Parameters

| Parameter                   | Type       | Default                     | Description                                                                                                                                                  |
|:----------------------------|:-----------|:----------------------------|:-------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `-ArchivePath`              | `string`   | *(Prompted)*                | Path to input archive (`.zip`, `.rar`, `.7z`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, `.zst`).                                                                 |
| `-OutputPath`               | `string`   | `<BaseName>.txt` or `.json` | Destination path (strips `.tar.*` suffixes automatically). Ending with `.json` auto-enables JSON mode. Accepts `-` or `$null` as a `-Stdout` alias.          |
| `-AsJson`                   | `switch`   | `$false`                    | Emits structured UTF-8 (no BOM) JSON instead of the text report. Defaults output extension to `.json`.                                                       |
| `-Stdout`                   | `switch`   | `$false`                    | Streams the report (text, JSON, or `-ListOnly`) directly to `stdout` without writing a file to disk.                                                         |
| `-SevenZipPath`             | `string`   | Auto-detected               | Explicit path to `7z.exe` for non-ZIP formats.                                                                                                               |
| `-IncludeGit`               | `switch`   | `$false`                    | Includes files inside `.git/` directories (excluded by default).                                                                                             |
| `-ExcludeSensitive`         | `switch`   | `$false`                    | Excludes common credential files (`.env*`, `*.pem`, `*.key`, `id_rsa*`, `*.pfx`, `*.kdbx`, etc.).                                                            |
| `-ExcludePattern`           | `string[]` | `@()`                       | Wildcard patterns (e.g., `'*.min.js'`, `'node_modules/*'`) to exclude.                                                                                       |
| `-MaxFileSizeMB`            | `int`      | `10`                        | Maximum size (MB) for an individual file to be decoded as text (`1`–`500`).                                                                                  |
| `-MaxTotalSizeMB`           | `int`      | `250`                       | Maximum cumulative uncompressed archive size (MB) allowed (`1`–`10000`).                                                                                     |
| `-MaxEntryCount`            | `int`      | `10000`                     | Maximum archive entries allowed before aborting extraction (`1`–`500000`).                                                                                   |
| `-FallbackEncodingCodePage` | `int`      | `1252`                      | Fallback code page when strict UTF-8 fails (e.g., `1256` for Persian/Arabic; `0` to disable).                                                                |
| `-ListOnly`                 | `switch`   | `$false`                    | Scans archive without extracting file contents (prints Sections A, B, C, E to console or `-Stdout` in text mode, or emits JSON without `"files"` to stdout). |
| `-DeepScan`                 | `switch`   | `$false`                    | Modifies `-ListOnly` to perform a temporary extraction for precise, byte-level file classification (and decoded token estimation with `-EstimateTokens`).    |
| `-SaveReport`               | `switch`   | `$false`                    | When used with `-ListOnly`, writes the inventory report (text or JSON) to `-OutputPath`.                                                                     |
| `-EstimateTokens`           | `switch`   | `$false`                    | Adds approximate per-file, content, and full-report LLM token estimates to Text/JSON reports and `-PassThru` objects.                                        |
| `-TokenizerModel`           | `string`   | `heuristic`                 | Calibration profile for `-EstimateTokens`: `heuristic`, `cl100k_base`, `o200k_base`, or `claude`. Fast heuristic profiles, not exact BPE vocabularies.       |
| `-NoInteractive`            | `switch`   | `$false`                    | Disables interactive `Read-Host` prompts when `-ArchivePath` is omitted.                                                                                     |
| `-PassThru`                 | `switch`   | `$false`                    | Emits a `PSCustomObject` with run counts, timestamps, output format, optional token metrics, status, and exit code.                                          |
| `-Force`                    | `switch`   | `$false`                    | Overwrites `-OutputPath` if the file already exists.                                                                                                         |

> **Note on Token Estimates:** `-TokenizerModel` selects fast, deterministic **heuristic calibration profiles**—not
> exact BPE vocabularies (`tiktoken` / SentencePiece). Estimates account for ASCII prose vs. code punctuation/identifier
> density and higher token densities in non-Latin scripts (Persian/Arabic, CJK, Cyrillic, emoji). When `-EstimateTokens`
> is combined with fast `-ListOnly` (without `-DeepScan`), per-file counts are approximated from `SizeBytes` without
> extracting to disk; add `-DeepScan` for decoded content estimates without embedding file bodies.

---

## Report Structure & Exit Codes

### Text Report Format (Default)

Every generated text report is encoded in **UTF-8 (no BOM)** with normalized LF (`\n`) line endings and contains five
sections:

1. **Section A — Report Header and Summary:** Archive metadata, UTC timestamps, file counts, total bytes scanned, and
   overall status. When `-EstimateTokens` is active, also includes `Tokenizer Profile`, `Estimated Tokens (Content)`,
   and `Estimated Tokens (Report)`.
2. **Section B — Complete File Inventory:** Deterministically sorted table of every file (`[Text]`, `[Skipped]`,
   `[Excluded]`, or `[Failed]`), byte size, optional `Tokens` column (`~<N>` for text files, `-` for non-text when
   `-EstimateTokens` is active), detected encoding, and classification reason.
3. **Section C — Skipped, Excluded, and Failed Files:** Focused diagnostic list of all non-included files.
4. **Section D — Readable File Contents:** Verbatim text contents enclosed between `BEGIN FILE: <path>` and
   `END FILE: <path>` delimiters (showing `Metadata: Size= <X> bytes | Tokens= ~<Y> | Encoding= <Z>` when
   `-EstimateTokens` is active).
5. **Section E — Final Status:** Verification footer and summary counts.

### Structured JSON Format (`-AsJson`)

When `-AsJson` is specified or `-OutputPath` ends with `.json`, ArchiveLens emits deterministic, indented **UTF-8 (no
BOM)** JSON conforming to `schemaVersion` `"1.0.0"` by default, or `"1.1.0"` when `-EstimateTokens` is enabled (adding
`summary.tokenizerModel`, `summary.tokenEstimationMethod`, `summary.estimatedContentTokens`,
`summary.estimatedTotalTokens`, `inventory[].estimatedTokens`, and `files[].estimatedTokens`):

```json
{
  "schemaVersion": "1.1.0",
  "product": "ArchiveLens",
  "version": "0.6.0",
  "archivePath": "C:\\path\\archive.zip",
  "archiveFormat": "ZIP",
  "startTimeUtc": "2026-12-25T09:00:00.000Z",
  "endTimeUtc": "2026-12-25T09:00:01.250Z",
  "summary": {
    "totalDiscovered": 10,
    "included": 8,
    "skipped": 1,
    "excluded": 1,
    "failed": 0,
    "totalBytesScanned": 1048576,
    "overallStatus": "COMPLETED SUCCESSFULLY",
    "exitCode": 0,
    "tokenizerModel": "o200k_base",
    "tokenEstimationMethod": "content",
    "estimatedContentTokens": 18420,
    "estimatedTotalTokens": 19105
  },
  "inventory": [
    {
      "relativePath": "src/index.js",
      "sizeBytes": 1024,
      "status": "Text",
      "encoding": "UTF-8",
      "reason": "Included",
      "estimatedTokens": 285
    }
  ],
  "files": [
    {
      "relativePath": "src/index.js",
      "encoding": "UTF-8",
      "sizeBytes": 1024,
      "estimatedTokens": 285,
      "content": "console.log('hello');\n"
    }
  ]
}
```

When `-EstimateTokens` is omitted, `schemaVersion` remains `"1.0.0"` and none of the token properties are emitted. When
`-ListOnly` is combined with `-AsJson` (or a `.json` target), the `"files"` array is omitted so only metadata,
`summary`, and `inventory` are emitted.

### Exit Codes

| Exit Code | Meaning                                                                                                      |
|:----------|:-------------------------------------------------------------------------------------------------------------|
| `0`       | **Success:** Archive extracted and all candidate text files decoded cleanly.                                 |
| `1`       | **Fatal Error:** Missing archive, unsupported format, safety limit exceeded, Zip-Slip attempt, or I/O error. |
| `2`       | **Partial Success:** Report generated, but one or more files failed text decoding (`FailedCount > 0`).       |

---

## License

Licensed under the [MIT License](LICENSE.txt).