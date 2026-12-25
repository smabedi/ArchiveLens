# ArchiveLens

**ArchiveLens** (`Convert-ArchiveToText` / `ArchiveToText`) is a security-conscious Windows command-line utility and
PowerShell module that inspects local `.zip`, `.rar`, `.7z`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, and `.zst` archives
(including compound `.tar.gz`, `.tar.bz2`, `.tar.xz`, and `.tar.zst` bundles, as well as password-protected `.zip`,
`.rar`, and `.7z` archives) **and** public or private **GitHub repository URLs**, consolidating their file inventory,
diagnostics, optional LLM token estimates, `.archivelensignore` / `.gitignore` exclusions, and readable text contents
into a single, deterministic UTF-8 `.txt` or structured `.json` report.

## Purpose & Use Cases

Modern Large Language Models (LLMs), automated CI/CD checks, and code analysis workflows frequently need to inspect an
entire software repository, configuration bundle, or documentation archive at once. Uploading raw archives or manually
copying repository files is slow and error-prone.

ArchiveLens solves this by producing a **self-contained inspection report** (human/LLM-readable text or machine-readable
JSON) that immediately shows:

- Which archive or GitHub repository/branch was processed, whether it was encrypted, when it ran, and whether any errors occurred.
- Approximate per-file, content, and full-report LLM token budgets (when `-EstimateTokens` is enabled).
- A complete, deterministically sorted inventory of every file inside the archive or repository.
- Explicit reasons for every skipped binary file, excluded path (`.git`, sensitive files, `.archivelensignore` / `.gitignore` rules), or failed decode.
- The exact relative path and text contents of every readable file.

---

## Key Features

- **Cross-Shell Usability:** Use `Convert-ArchiveToText` (or alias `ArchiveToText`) in **PowerShell 7** and **Windows
  PowerShell 5.1**, or `ArchiveToText` directly in **Windows CMD**.
- **Direct GitHub Repository URL Support (Public & Private):** Pass any GitHub repository URL (`https://github.com/owner/repo`,
  `.../repo.git`, `.../tree/<branch-or-tag>` including slash-containing branch names like `/tree/feat/oauth-flow`, or
  scheme-less `github.com/owner/repo`) directly to `-ArchivePath`—no `git clone` or 7-Zip required. Includes strict
  SSRF/HTTPS validation, streaming byte-limit enforcement, 4-tier authentication (parameters, `GITHUB_TOKEN`/`GH_TOKEN`,
  automatic `gh` CLI discovery, and masked interactive PAT fallback), automatic `owner-repo-<commit>/` root-folder
  stripping (opt out via `-KeepRepoRootFolder`), and guaranteed temporary download cleanup.
- **Graceful Encrypted Archive Support (`.zip`, `.rar`, `.7z`):** Safely decrypts ZipCrypto, WinZip AES-128/192/256,
  content-encrypted, and header-encrypted archives using `-Password` (`[SecureString]`), `-PasswordPlaintext` (`-Pass`),
  `$env:ARCHIVELENS_PASSWORD`, or masked 3-attempt interactive prompts—with zero-extraction metadata listing in fast
  `-ListOnly` when headers are unencrypted, strict credential hygiene, and automatic temporary-file cleanup on failure.
- **Composable `.archivelensignore` & `-UseGitIgnore` Exclusion Engine:** Automatically discovers archive-embedded
  `.archivelensignore` rules, optionally honors `.gitignore` files via `-UseGitIgnore`, and lets you stack one or more
  ordered external ignore files via `-IgnoreFile` (including `.` shorthand for the current working directory's
  `.archivelensignore`) using `.gitignore`-compliant syntax (`**`, `!`, trailing `/`, anchored paths, character classes)
  with a ReDoS-proof linear-time matcher and authoritative `-ExcludeSensitive` OPSEC enforcement.
- **Token & Context Budget Estimator (`-EstimateTokens` / `-TokenizerModel`):** Quickly budget LLM context window usage
  per file, across total extracted content, and for the entire generated report using fast, deterministic heuristic
  calibration profiles (`heuristic`, `cl100k_base`, `o200k_base`, `claude`) tailored for source code and multilingual
  scripts (Persian/Arabic, CJK, Cyrillic, emoji).
- **Structured JSON Output (`-AsJson`) & Universal Stdout Piping (`-Stdout`):** Emit deterministic, RFC 8259 compliant
  UTF-8 (no BOM) JSON (`schemaVersion: "1.2.0"` for local archives; `"1.3.0"` with `"source"` metadata for GitHub
  repositories) or text reports either to disk or directly to `stdout` for seamless integration with `ConvertFrom-Json`,
  `jq`, `Set-Clipboard`, Python, and CI/CD pipelines.
- **Fast Dry-Run Inventory (`-ListOnly` / `-DeepScan`):** Inspect archive or repository contents without embedding full
  file text, with optional byte-level classification via `-DeepScan`, in-memory `.zip` ignore rule evaluation, and fast
  size-based or decoded token budgeting via `-EstimateTokens`.
- **Comprehensive Archive & Stream Support:**
    - `.zip` & GitHub zipballs: Native `.NET` streaming inspection (`System.IO.Compression`) for unencrypted ZIPs, with
      deterministic Central Directory encryption detection routing encrypted `.zip` archives seamlessly through **7-Zip (`7z.exe`)**.
    - `.rar`, `.7z`, `.tar`: Automated **7-Zip (`7z.exe`)** container inspection and extraction.
    - `.gz`, `.tgz`, `.bz2`, `.xz`, `.zst`: Automated single-stream decompression **and** automatic two-stage TAR extraction
      for `.tar.gz`, `.tar.bz2`, `.tar.xz`, `.tar.zst`, and `.tgz` archives.
- **Unicode & Multilingual Accuracy:** Strict BOM and byte-stream validation supporting UTF-8 (with/without BOM), UTF-16
  LE/BE, UTF-32 LE/BE, and configurable legacy fallback code pages—preserving Persian (فارسی), Arabic (العربية),
  Chinese, Cyrillic, and source code symbols without silent replacement corruption.
- **Multi-Layered Binary Detection:** Combines known binary extension filtering, magic header byte signatures (`MZ`,
  `ELF`, `PNG`, `PDF`, `SQLite`, `PK`, `Rar!`, `7z`, `XZ`, `ZST`, `BZh`, `GZIP`, `ustar`), NUL-byte scanning, and
  post-decode control-character plausibility checks.
- **Hardened Extraction Security:** Blocks Zip-Slip path traversal (`..\`), symbolic link/reparse escapes, SSRF redirects,
  and resource exhaustion (configurable entry count, per-file size, and cumulative download/uncompressed size caps).
- **Atomic Output Protection:** Never overwrites existing reports unless `-Force` is supplied, and writes to a staging
  file first so fatal download or extraction errors never leave behind a corrupt or misleading report.

---

## Supported Platforms & Dependencies

- **Operating System:** Windows 10 / Windows 11 / Windows Server 2016+
- **Shells:** Windows PowerShell 5.1, PowerShell 7+, and Windows Command Prompt (`cmd.exe`)
- **Dependencies:**
    - Unencrypted `.zip` archives and **GitHub repository URLs**: Zero external dependencies (uses built-in `.NET`
      `System.IO.Compression` and TLS 1.2 `HttpWebRequest`). Optional: [GitHub CLI (`gh`)](https://cli.github.com/)
      for automatic private-repo authentication.
    - Encrypted `.zip` (ZipCrypto / AES) and `.rar`, `.7z`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, `.zst` archives:
      Requires **[7-Zip](https://www.7-zip.org/)** (`7z.exe`, v24.07+ recommended for native `.zst` support) installed in
      a standard directory (`C:\Program Files\7-Zip`), registered in the Windows Registry, on your `PATH`, or supplied
      via `-SevenZipPath`.

---

## Installation

ArchiveLens installs per-user with **side-by-side semantic versioning** and **does not require Administrator privileges**.

Clone or download this repository and open **PowerShell** in the project folder:

```powershell
# Default install: installs 0.9.0 into Modules\ArchiveLens\0.9.0\ alongside any other versions
.\Install.ps1 -AddToPath

# Install 0.9.0 and remove any older version folders (< 0.9.0)
.\Install.ps1 -RemoveOlderVersions -AddToPath

# Clean install: install 0.9.0 and delete all other version folders
.\Install.ps1 -CleanInstall -AddToPath
```

This script:
1. Copies the `ArchiveLens` module to versioned subdirectories under your user PowerShell module directories for both **PowerShell 7** (`Documents\PowerShell\Modules\ArchiveLens\0.9.0`) and **Windows PowerShell 5.1** (`Documents\WindowsPowerShell\Modules\ArchiveLens\0.9.0`).
2. Installs the command-line wrapper (`ArchiveToText.cmd` and runtime scripts) to `%LOCALAPPDATA%\Programs\ArchiveLens\bin`.
3. Adds `%LOCALAPPDATA%\Programs\ArchiveLens\bin` to your user `PATH` (when `-AddToPath` is specified).

### Uninstallation

Once installed, you do **not** need to keep the downloaded release folder to uninstall or manage versions. You can run the built-in `Uninstall-ArchiveLens` cmdlet from any PowerShell window (or use `.\Install.ps1 -Uninstall` from the repository folder).

All version parameters accept strings with or without a leading `v`/`V` prefix (e.g., `0.8.0` or `v0.8.0`):

```powershell
# Default uninstall: removes all installed versions, the CLI wrapper, and the User PATH entry
Uninstall-ArchiveLens

# Remove only a specific version
Uninstall-ArchiveLens -TargetVersion v0.1.0

# Remove versions strictly older than 0.9.0
Uninstall-ArchiveLens -RemoveOlderThan 0.9.0

# Remove versions older than or equal to 0.8.0
Uninstall-ArchiveLens -RemoveOlderThanOrEqualTo v0.8.0
```

*(Note: All flags above are also supported on `.\Install.ps1 -Uninstall`.)*

If a targeted uninstallation leaves zero versions of `ArchiveLens` on the system, `Uninstall-ArchiveLens` (and `Install.ps1 -Uninstall`) automatically cleans up the shared CLI launcher and User `PATH` entry.

---

## Usage Examples

### PowerShell (5.1 & 7+)

```powershell
# Inspect a public GitHub repository (defaults to .\owner-repo.txt in current directory)
Convert-ArchiveToText "[https://github.com/smabedi/ArchiveLens](https://github.com/smabedi/ArchiveLens)" -UseGitIgnore -EstimateTokens

# Inspect a specific branch (including slash-containing names) using scheme-less shorthand
Convert-ArchiveToText "[github.com/owner/repo/tree/feat/oauth-flow](https://github.com/owner/repo/tree/feat/oauth-flow)" -Stdout | Set-Clipboard

# Stack multiple ordered ignore files ('.' loads .archivelensignore from the current working directory; later files win)
Convert-ArchiveToText "[https://github.com/owner/repo](https://github.com/owner/repo)" -IgnoreFile "C:\Rules\base.ignore", ".", "overrides.ignore" -Force

# Inspect a private GitHub repository automatically via GitHub CLI (gh auth login) or $env:GITHUB_TOKEN
Convert-ArchiveToText "[https://github.com/org/private-repo](https://github.com/org/private-repo)" -AsJson -Stdout | ConvertFrom-Json

# Inspect a private GitHub repository using a SecureString PAT
$pat = Read-Host -AsSecureString "GitHub PAT"
Convert-ArchiveToText "[https://github.com/org/private-repo](https://github.com/org/private-repo)" -GitHubToken $pat -Force

# Preserve GitHub's auto-generated owner-repo-<commit>/ top-level folder
Convert-ArchiveToText "[https://github.com/owner/repo](https://github.com/owner/repo)" -KeepRepoRootFolder -ListOnly

# Basic local archive text report (outputs C:\Projects\MyRepo.txt; auto-applies archive .archivelensignore)
Convert-ArchiveToText "C:\Projects\MyRepo.zip"

# Decrypt an encrypted .zip, .7z, or .rar interactively (masked prompt, up to 3 attempts)
Convert-ArchiveToText "C:\Backups\Encrypted.zip"

# Decrypt using a SecureString (recommended for interactive PowerShell scripts)
$pw = Read-Host -AsSecureString "Archive password"
Convert-ArchiveToText "C:\Backups\Encrypted.7z" -Password $pw -Force

# Headless CI/CD decryption via environment variable (no password in shell history)
$env:ARCHIVELENS_PASSWORD = $secretFromVault
try {
    Convert-ArchiveToText "C:\Backups\Encrypted.zip" -AsJson -Stdout -NoInteractive | ConvertFrom-Json
} finally {
    Remove-Item Env:\ARCHIVELENS_PASSWORD -ErrorAction SilentlyContinue
}

# Fast dry-run inventory of a content-encrypted ZIP/7Z without needing the password
Convert-ArchiveToText "C:\Backups\Encrypted.zip" -ListOnly

# Estimate LLM tokens using the default heuristic profile or a calibrated model profile
Convert-ArchiveToText "C:\Projects\MyRepo.zip" -EstimateTokens -TokenizerModel o200k_base -Force

# Pipe pure JSON with token metrics directly to PowerShell automation
$data = Convert-ArchiveToText "C:\Projects\MyRepo.zip" -AsJson -Stdout -EstimateTokens -TokenizerModel cl100k_base | ConvertFrom-Json
$data.summary | Select-Object tokenizerModel, estimatedContentTokens, estimatedTotalTokens
```

### Windows Command Prompt (`cmd.exe`) & Pipelines

```cmd
REM Display built-in CLI help or version
ArchiveToText /?
ArchiveToText --version

REM Inspect a public GitHub repository (outputs .\smabedi-ArchiveLens.txt)
ArchiveToText "[https://github.com/smabedi/ArchiveLens](https://github.com/smabedi/ArchiveLens)" -UseGitIgnore -EstimateTokens

REM Stack multiple ordered ignore files (comma-separated, matching -ExcludePattern; '.' = CWD .archivelensignore)
ArchiveToText "[https://github.com/smabedi/ArchiveLens](https://github.com/smabedi/ArchiveLens)" -IgnoreFile "C:\Rules\base.ignore,.,extra.ignore" -Force

REM Inspect a private GitHub repository via environment variable (safer than passing tokens on the command line)
set "GITHUB_TOKEN=github_pat_..."
ArchiveToText "[github.com/org/private-repo/tree/main](https://github.com/org/private-repo/tree/main)" -NoInteractive -AsJson -Stdout | jq ".source"
set "GITHUB_TOKEN="

REM Convenience plaintext token flag (alias -GHToken) for quick local automation
ArchiveToText "[https://github.com/org/private-repo](https://github.com/org/private-repo)" -GHToken "ghp_..." -Force

REM Safer headless CMD decryption via environment variable
set "ARCHIVELENS_PASSWORD=MySecretPassword"
ArchiveToText "C:\Backups\Encrypted.7z" -NoInteractive -Force
set "ARCHIVELENS_PASSWORD="

ArchiveToText "C:\Projects\MyRepo.zip" -ExcludePattern "*.min.js,dist/*" -Force
ArchiveToText "C:\Projects\MyRepo.zip" -Stdout | clip
ArchiveToText "C:\Projects\MyRepo.zip" -AsJson -Stdout -EstimateTokens | jq ".summary"
```

---

## GitHub Repository URLs & PAT OPSEC Guidance

ArchiveLens accepts GitHub repository URLs directly in `-ArchivePath` and downloads the repository archive via the official GitHub REST API zipball endpoint (`https://api.github.com/repos/<owner>/<repo>/zipball[/<ref>]`).

### Supported URL Formats & Wrapper-Folder Behavior

- `https://github.com/owner/repo`
- `https://github.com/owner/repo.git`
- `https://github.com/owner/repo/tree/<branch-or-tag>` *(supports slash-containing branches such as `/tree/feat/oauth-flow`)*
- `github.com/owner/repo` *(scheme-less shorthand)*
- **Default Output Path:** When `-OutputPath` is omitted (and not in `-Stdout` mode), reports default to `<owner>-<repo>.txt` (or `.json` with `-AsJson`) in your **current working directory**.
- **Wrapper-Folder Stripping:** GitHub zipballs wrap all files in an auto-generated `owner-repo-<commit>/` directory. ArchiveLens strips that single wrapper folder by default so relative paths, root `.archivelensignore`, `.gitignore`, and `-ExcludePattern` rules work cleanly from repository root. Pass `-KeepRepoRootFolder` to preserve it.

### 4-Tier Authentication Cascade

When downloading from GitHub, ArchiveLens resolves authentication in strict order:

1. **Tier 1 (Explicit Parameter):** `-GitHubToken` (`[SecureString]`) -> `-GitHubTokenPlaintext` (alias `-GHToken`). If an explicitly supplied token returns `401`/`404`, ArchiveLens fails fast with exit code `1`.
2. **Tier 2 (Environment):** `$env:GITHUB_TOKEN` -> `$env:GH_TOKEN`.
3. **Tier 3 (GitHub CLI):** Silently checks if `gh` is installed and authenticated via `gh auth token` (zero errors if `gh` is absent or logged out).
4. **Tier 4 (Interactive Fallback):** If an unauthenticated or ambient-token request returns `404` (GitHub's mask for private repos) or `401` and the session is interactive (`-NoInteractive` is not set, `stdin` is attached, and `stdout` is not redirected in `-Stdout` mode), ArchiveLens prompts once via masked `Read-Host -AsSecureString` and retries.

### PAT OPSEC & Download Security

- **Minimal Token Scope:** Prefer a **fine-grained Personal Access Token** scoped only to target repositories with **`Contents: Read-only`** permission (or authenticate once via `gh auth login` so tokens stay managed by GitHub CLI).
- **Avoid Shell History Leaks:** Prefer `gh auth login`, `$env:GITHUB_TOKEN` / `$env:GH_TOKEN`, or `-GitHubToken` (`[SecureString]`) over `-GitHubTokenPlaintext` (`-GHToken`) so tokens are never recorded in `PSReadLine` history or CI logs.
- **SSRF & Token-Leak Prevention:** Only `https://github.com` (and `www.github.com`) URLs are accepted; embedded URL credentials (`user:pass@github.com`) and non-HTTPS schemes are rejected. `Authorization: Bearer` headers are sent **strictly** to `api.github.com` and are **never forwarded** across redirects to `codeload.github.com` or other hosts.
- **Streaming Cap & Guaranteed Cleanup:** Downloads enforce `-MaxTotalSizeMB` while streaming to `$env:TEMP\ArchiveLens_GitHub_<GUID>.zip` and unconditionally delete the temporary ZIP in `finally` on both success and failure.

---

## Encrypted Archives & OPSEC Guidance

ArchiveLens supports password-protected `.zip` (ZipCrypto and WinZip AES-128/192/256), `.rar`, and `.7z` archives (both content-encrypted and header-encrypted such as `7z -mhe=on` or `rar -hp`).

### Credential Precedence & Behavior

When an archive requires decryption, ArchiveLens resolves credentials in strict order:

1. **`-Password`** (`[System.Security.SecureString]`) — highest precedence; caller-owned instances are never disposed.
2. **`-PasswordPlaintext`** (alias **`-Pass`**) — immediately converted to a `SecureString` internally and disposed in `finally`.
3. **`$env:ARCHIVELENS_PASSWORD`** — environment variable fallback for headless CI/CD pipelines.
4. **Interactive Prompt** (`Read-Host -AsSecureString`) — up to **3 attempts**, triggered only when no password was pre-supplied, `-NoInteractive` is not set, `stdin` is attached to a console, and `stdout` is not redirected in `-Stdout` mode.

- **Fail-Fast on Explicit Credentials:** If a password is supplied via `-Password`, `-PasswordPlaintext`, or `ARCHIVELENS_PASSWORD` and fails authentication, ArchiveLens aborts immediately with exit code `1` and deletes all temporary extraction and staging files in `finally` (never hanging CI pipelines on interactive prompts).
- **Zero-Extraction `-ListOnly`:** For content-encrypted archives whose headers are unencrypted (standard encrypted `.zip` / `.7z`), fast `-ListOnly` inspects metadata without requiring a password and reports `Encrypted (Metadata only; not decrypted)` in Text Section A (`"isEncrypted": true` in JSON). Header-encrypted archives, `-ListOnly -DeepScan`, and full extraction require decryption.
- **Zero Password Leakage:** Passwords and tokens are never written to Text Sections A–E, JSON reports, staging files, verbose/warning streams, or exception messages. Marshaled `BSTR` pointers are explicitly wiped via `Marshal.ZeroFreeBSTR` in `finally`.

### PowerShell vs. Windows CMD OPSEC Notes

- **PowerShell:** Prefer interactive prompting, `-Password` (`[SecureString]`), or `$env:ARCHIVELENS_PASSWORD` over `-PasswordPlaintext` so secrets are never recorded in `PSReadLine` command history.
- **Windows CMD (`cmd.exe`):** Prefer interactive prompting or `set "ARCHIVELENS_PASSWORD=..."` (cleared afterward via `set "ARCHIVELENS_PASSWORD="`). Passing complex passwords via `-Pass` in `cmd.exe` can be altered by CMD metacharacters (`%`, `^`, `&`, `|`, `!`).
- **Windows `7z.exe` Process-List Limitation:** Because Windows `7z.exe` does not reliably accept passwords over redirected `stdin` without risking deadlocks or stream corruption, ArchiveLens passes `-p<password>` directly via `CreateProcessW` **only when an archive is actually encrypted and requires decryption** (unencrypted archives always run with `-p-` even if `ARCHIVELENS_PASSWORD` is set). On multi-user Windows systems or endpoints with process-creation auditing (Task Manager, `Win32_Process`, or Sysmon Event ID 1), the `-p` argument is briefly visible to privileged observers for the duration of the `7z.exe` child process.

---

## Ignore Files (`.archivelensignore`, `-IgnoreFile` & `-UseGitIgnore`)

ArchiveLens supports automatic archive-embedded and explicit external exclusion rules modeled after standard `.gitignore` syntax, with zero ambient host-directory side effects.

### Discovery & Precedence (Low to High)

Rules are evaluated in strict order using **last-match-wins** semantics, so later layers (and `!` negation rules within them) override earlier layers:

1. **Archive `.gitignore`** *(only when `-UseGitIgnore` is specified)*: Root and nested `.gitignore` files inside the archive or repository (evaluated shallowest-to-deepest; any `.gitignore` inside `.git/` is ignored).
2. **Archive Root `.archivelensignore`** *(skipped when `-NoIgnoreFile` is specified)*: `.archivelensignore` at the archive/repository root—or inside the single top-level wrapper folder when preserved.
3. **Explicit `-IgnoreFile` Entries** *(when specified; always applied last even with `-NoIgnoreFile`)*: One or more ignore files evaluated strictly in **left-to-right order**, so later files override earlier ones (including `!` negations).
    - Accepts absolute paths (`C:\Rules\base.ignore`), relative paths (`..\shared.ignore`), or file names in the current working directory (`local.ignore`).
    - Pass **`.`** to explicitly load `.archivelensignore` from the current working directory (e.g., `-IgnoreFile base.ignore, ., override.ignore`, or in CMD `-IgnoreFile "base.ignore,.,override.ignore"`).
    - Only files are accepted (`.` is the sole CWD shorthand); passing any other directory path fails fast with an error.

Because `.archivelensignore` and `-IgnoreFile` layers always run after `.gitignore`, **`.archivelensignore` and `-IgnoreFile` rules take priority whenever rules contradict** (for example, `!dist/` or `!important.log` overrides `dist/` or `*.log` from `.gitignore`).

### Supported `.gitignore` Syntax

- **Comments & Blank Lines:** Blank lines and lines starting with `#` are ignored (escape a literal leading `#` with `\#`).
- **Trailing Spaces:** Unescaped trailing spaces are stripped (`\ ` preserves a literal trailing space).
- **Negation (`!`):** Re-includes a previously excluded file or directory (escape a literal leading `!` with `\!`). Matches `.gitignore` directory pruning semantics: if a parent directory is excluded and not re-included with `!dir/`, children inside it remain excluded.
- **Directory-Only Trailing `/`:** `build/` matches directories named `build` and everything inside them, without excluding a root file named `build`.
- **Anchoring:** Patterns starting with `/` or containing an internal `/` (e.g., `/dist`, `src/temp`) match relative to the ignore file's base directory. Patterns without `/` (e.g., `*.log`, `dist`) match at any depth.
- **Wildcards & Character Classes:** `**` matches zero or more path segments (`**/temp/**`, `logs/**/*.log`, `a/**/b`); `*` and `?` match within a single segment without crossing `/`; `[a-z]` and `[!a-z]` character classes are supported safely without regex backtracking.
- **Case Sensitivity:** Case-insensitive by default on Windows; pass `-CaseSensitiveIgnore` for POSIX-style case-sensitive matching.

### Security, OPSEC & Fast `-ListOnly` Behavior

- **Authoritative Security Exclusions:** Default `.git/` exclusion (unless `-IncludeGit`), `-ExcludeSensitive`, and explicit CLI `-ExcludePattern` are evaluated **before** any ignore file. An untrusted archive's `!` negation rule (such as `!.env` or `!.git/config`) can **never** un-exclude sensitive or `.git` files.
- **Untrusted Input Guard:** Ignore files are capped at `1 MB` and strictly validated as readable text. Oversized or binary archive-embedded ignore files emit a warning and are skipped safely; any missing, directory-targeted, oversized, or binary explicit `-IgnoreFile` fails fast with an error.
- **Self-Inclusion:** `.archivelensignore` (and `.gitignore`) files inside an archive remain in inventory and are included as text unless excluded by a rule.
- **Fast `-ListOnly` Mode:** Explicit `-IgnoreFile` entries always apply. For unencrypted `.zip` archives and GitHub zipballs, archive-embedded ignore files are read directly from the open `ZipArchive` stream in memory without disk extraction. For 7-Zip formats (and encrypted `.zip` archives routed through 7-Zip), fast `-ListOnly` remains zero-extraction and emits a warning if archive-embedded ignore files are detected—pass `-DeepScan` to evaluate them.

---

## Parameters

| Parameter                   | Type           | Default                          | Description                                                                                                                                                                 |
|:----------------------------|:---------------|:---------------------------------|:----------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `-ArchivePath`              | `string`       | *(Prompted)*                     | Local archive path (`.zip`, `.rar`, `.7z`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, `.zst`) or GitHub repository URL (`https://github.com/owner/repo[/tree/ref]`).             |
| `-OutputPath`               | `string`       | `<BaseName>` or `<owner>-<repo>` | Destination path (`.txt` or `.json`). Ending with `.json` auto-enables JSON mode. Accepts `-` or `$null` as a `-Stdout` alias.                                              |
| `-AsJson`                   | `switch`       | `$false`                         | Emits structured UTF-8 (no BOM) JSON (`schemaVersion` `"1.2.0"` local / `"1.3.0"` GitHub) instead of the text report. Defaults output extension to `.json`.                 |
| `-Stdout`                   | `switch`       | `$false`                         | Streams the report (text, JSON, or `-ListOnly`) directly to `stdout` without writing a file to disk.                                                                        |
| `-SevenZipPath`             | `string`       | Auto-detected                    | Explicit path to `7z.exe` for non-ZIP formats and encrypted `.zip` archives.                                                                                                |
| `-Password`                 | `SecureString` | *(None)*                         | Secure password for encrypted `.zip`, `.rar`, and `.7z` archives (highest precedence; overrides `-PasswordPlaintext` and `ARCHIVELENS_PASSWORD`).                           |
| `-PasswordPlaintext`        | `string`       | *(None)*                         | Plaintext password convenience parameter (alias: `-Pass`) for headless scripts and CMD. Prefer `-Password` or `ARCHIVELENS_PASSWORD` where possible.                        |
| `-GitHubToken`              | `SecureString` | *(None)*                         | Secure GitHub PAT for private repositories or higher API rate limits (Tier 1 precedence).                                                                                   |
| `-GitHubTokenPlaintext`     | `string`       | *(None)*                         | Plaintext GitHub PAT convenience parameter (alias: `-GHToken`) for headless scripts and CMD. Prefer `-GitHubToken`, `GITHUB_TOKEN`, `GH_TOKEN`, or `gh`.                    |
| `-KeepRepoRootFolder`       | `switch`       | `$false`                         | Preserves GitHub's auto-generated `owner-repo-<commit>/` wrapper folder instead of stripping it by default.                                                                 |
| `-IncludeGit`               | `switch`       | `$false`                         | Includes files inside `.git/` directories (excluded by default).                                                                                                            |
| `-ExcludeSensitive`         | `switch`       | `$false`                         | Excludes common credential files (`.env*`, `*.pem`, `*.key`, `id_rsa*`, `*.pfx`, `*.kdbx`, etc.). Authoritative over ignore files.                                          |
| `-ExcludePattern`           | `string[]`     | `@()`                            | Wildcard patterns (e.g., `'*.min.js'`, `'node_modules/*'`) to exclude.                                                                                                      |
| `-IgnoreFile`               | `string[]`     | `@()`                            | One or more ordered `.gitignore`-syntax ignore file paths (last-match-wins). Pass `'.'` for `<CWD>\.archivelensignore`. Fails fast on missing, directory, or invalid paths. |
| `-UseGitIgnore`             | `switch`       | `$false`                         | Opt-in switch to also honor `.gitignore` files inside the archive or repository (overridden by `.archivelensignore` and `-IgnoreFile`).                                     |
| `-NoIgnoreFile`             | `switch`       | `$false`                         | Audit escape hatch disabling automatic discovery of archive-embedded `.archivelensignore` files.                                                                            |
| `-CaseSensitiveIgnore`      | `switch`       | `$false`                         | Enables case-sensitive matching for ignore rules (case-insensitive by default).                                                                                             |
| `-MaxFileSizeMB`            | `int`          | `10`                             | Maximum size (MB) for an individual file to be decoded as text (`1`–`500`).                                                                                                 |
| `-MaxTotalSizeMB`           | `int`          | `250`                            | Maximum cumulative download and uncompressed archive size (MB) allowed (`1`–`10000`).                                                                                       |
| `-MaxEntryCount`            | `int`          | `10000`                          | Maximum archive entries allowed before aborting extraction (`1`–`500000`).                                                                                                  |
| `-FallbackEncodingCodePage` | `int`          | `1252`                           | Fallback code page when strict UTF-8 fails (e.g., `1256` for Persian/Arabic; `0` to disable).                                                                               |
| `-ListOnly`                 | `switch`       | `$false`                         | Scans archive without extracting file contents (prints Sections A, B, C, E to console or `-Stdout` in text mode, or emits JSON without `"files"` to stdout).                |
| `-DeepScan`                 | `switch`       | `$false`                         | Modifies `-ListOnly` to perform a temporary extraction for precise, byte-level file classification (and decoded token estimation with `-EstimateTokens`).                   |
| `-SaveReport`               | `switch`       | `$false`                         | When used with `-ListOnly`, writes the inventory report (text or JSON) to `-OutputPath`.                                                                                    |
| `-EstimateTokens`           | `switch`       | `$false`                         | Adds approximate per-file, content, and full-report LLM token estimates to Text/JSON reports and `-PassThru` objects.                                                       |
| `-TokenizerModel`           | `string`       | `heuristic`                      | Calibration profile for `-EstimateTokens`: `heuristic`, `cl100k_base`, `o200k_base`, or `claude`. Fast heuristic profiles, not exact BPE vocabularies.                      |
| `-NoInteractive`            | `switch`       | `$false`                         | Disables interactive `Read-Host` prompts (missing `-ArchivePath`, encrypted archive passwords, and GitHub PAT fallback).                                                    |
| `-PassThru`                 | `switch`       | `$false`                         | Emits a `PSCustomObject` with run counts, GitHub source metadata, encryption flags, timestamps, output format, optional token metrics, status, and exit code.               |
| `-Force`                    | `switch`       | `$false`                         | Overwrites `-OutputPath` if the file already exists.                                                                                                                        |

> **Note on Token Estimates:** `-TokenizerModel` selects fast, deterministic **heuristic calibration profiles**—not
> exact BPE vocabularies (`tiktoken` / SentencePiece). Estimates account for ASCII prose vs. code punctuation/identifier
> density and higher token densities in non-Latin scripts (Persian/Arabic, CJK, Cyrillic, emoji). When `-EstimateTokens`
> is combined with fast `-ListOnly` (without `-DeepScan`), per-file counts are approximated from `SizeBytes` without
> extracting to disk; add `-DeepScan` for decoded content estimates without embedding file bodies.

---

## Report Structure & Exit Codes

### Text Report Format (Default)

Every generated text report is encoded in **UTF-8 (no BOM)** with normalized LF (`\n`) line endings and contains five sections:
1. **Section A — Report Header and Summary:** Archive metadata (or `Source Repository`, `Source URL`, and optional `Git Ref` for GitHub URLs), optional `Encryption` status line, UTC timestamps, file counts, total bytes scanned, and overall status. When `-EstimateTokens` is active, also includes `Tokenizer Profile`, `Estimated Tokens (Content)`, and `Estimated Tokens (Report)`.
2. **Section B — Complete File Inventory:** Deterministically sorted table of every file (`[Text]`, `[Skipped]`, `[Excluded]`, or `[Failed]`), byte size, optional `Tokens` column (`~<N>` for text files, `-` for non-text when `-EstimateTokens` is active), detected encoding, and classification reason.
3. **Section C — Skipped, Excluded, and Failed Files:** Focused diagnostic list of all non-included files.
4. **Section D — Readable File Contents:** Verbatim text contents enclosed between `BEGIN FILE: <path>` and `END FILE: <path>` delimiters (showing `Metadata: Size= <X> bytes | Tokens= ~<Y> | Encoding= <Z>` when `-EstimateTokens` is active).
5. **Section E — Final Status:** Verification footer and summary counts.

### Structured JSON Format (`-AsJson`)

When `-AsJson` is specified or `-OutputPath` ends with `.json`, ArchiveLens emits deterministic, indented **UTF-8 (no BOM)** JSON (`schemaVersion` `"1.2.0"` for local archives; `"1.3.0"` with a `"source"` metadata object for GitHub repositories):

```json
{
  "schemaVersion": "1.3.0",
  "product": "ArchiveLens",
  "version": "0.9.0",
  "archivePath": "[https://github.com/owner/repo/tree/main](https://github.com/owner/repo/tree/main)",
  "archiveFormat": "ZIP",
  "isEncrypted": false,
  "source": {
    "provider": "github",
    "repository": "owner/repo",
    "url": "[https://github.com/owner/repo/tree/main](https://github.com/owner/repo/tree/main)",
    "ref": "main"
  },
  "startTimeUtc": "2026-12-25T20:45:00.000Z",
  "endTimeUtc": "2026-12-25T20:45:01.250Z",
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

When `-ListOnly` is combined with `-AsJson` (or a `.json` target), the `"files"` array is omitted so only metadata, `summary`, and `inventory` are emitted.

### Exit Codes

| Exit Code | Meaning                                                                                                                                            |
|:----------|:---------------------------------------------------------------------------------------------------------------------------------------------------|
| `0`       | **Success:** Archive or repository extracted and all candidate text files decoded cleanly.                                                         |
| `1`       | **Fatal Error:** Missing archive, GitHub HTTP/auth/rate-limit error, incorrect password, unsupported format, safety limit, Zip-Slip, or I/O error. |
| `2`       | **Partial Success:** Report generated, but one or more files failed text decoding (`FailedCount > 0`).                                             |

---

## License

Licensed under the [MIT License](LICENSE.txt).