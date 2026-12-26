# ArchiveLens

**ArchiveLens** (`Convert-ArchiveToText` / `ArchiveToText`) is a security-conscious Windows command-line utility and
PowerShell module that inspects local `.zip`, `.rar`, `.7z`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, and `.zst` archives
(including compound `.tar.gz`, `.tar.bz2`, `.tar.xz`, and `.tar.zst` bundles, as well as password-protected `.zip`,
`.rar`, and `.7z` archives), **local folders/directories**, **and** public or private **GitHub, GitLab (`gitlab.com`),
and Hamgit (`hamgit.ir`) repository URLs**, consolidating their file inventory, diagnostics, optional LLM token
estimates, `.archivelensignore` / `.gitignore` exclusions, and readable text contents into a single, deterministic UTF-8
`.txt` or structured `.json` report.

## Purpose & Use Cases

Modern Large Language Models (LLMs), automated CI/CD checks, and code analysis workflows frequently need to inspect an
entire software repository, local workspace folder, configuration bundle, or documentation archive at once. Uploading raw
archives or manually copying repository files is slow and error-prone.

ArchiveLens solves this by producing a **self-contained inspection report** (human/LLM-readable text or machine-readable
JSON) that immediately shows:

- Which archive, local directory, or remote Git repository/branch was processed, whether it was encrypted, when it ran, and whether any errors occurred.
- Approximate per-file, content, and full-report LLM token budgets (when `-EstimateTokens` is enabled).
- A complete, deterministically sorted inventory of every file inside the source.
- Explicit reasons for every skipped binary file, excluded path (`.git`, sensitive files, `.archivelensignore` / `.gitignore` rules), or failed decode.
- The exact relative path and text contents of every readable file.

---

## Key Features

- **Cross-Shell Usability:** Use `Convert-ArchiveToText` (or alias `ArchiveToText`) in **PowerShell 7** and **Windows
  PowerShell 5.1**, or `ArchiveToText` directly in **Windows CMD**.
- **Direct Local Folder / Directory Inspection:** Pass any local directory path (including `.`) directly to `-ArchivePath`
  (alias `-Path`) with zero temporary extraction. Iteratively enforces `-MaxEntryCount` and `-MaxTotalSizeMB` during
  traversal, never follows directory symlinks/junctions, prunes `.git/` by default (pass `-IncludeGit` to include), and
  prevents self-ingestion of the target output or staging report.
- **Direct GitHub, GitLab & Hamgit (`hamgit.ir`) Repository URL Support (Public & Private):** Pass any repository URL
  from `github.com`, `gitlab.com`, or `hamgit.ir`—including `.git` suffixes, nested GitLab/Hamgit subgroups
  (`group/subgroup/project`), branch/tag trees (`/tree/<ref>` and `/-/tree/<ref>`, including slash-containing branches
  like `feat/oauth-flow`), or scheme-less shorthand (`github.com/owner/repo`, `gitlab.com/group/project`,
  `hamgit.ir/group/project`)—directly to `-ArchivePath` / `-Path` with zero `git clone` or 7-Zip dependency. Includes
  strict SSRF/HTTPS validation, PS 5.1 `HTTP 308` redirect & TLS 1.2 handling, streaming byte-limit enforcement, unified
  4-tier authentication (`-GitToken` / `-Token`, provider environment variables, automatic `gh` / host-scoped `glab` CLI
  discovery, and masked interactive PAT fallback), automatic zipball wrapper-folder stripping (opt out via
  `-KeepRepoRootFolder`), and guaranteed temporary download cleanup.
- **Graceful Encrypted Archive Support (`.zip`, `.rar`, `.7z`):** Safely decrypts ZipCrypto, WinZip AES-128/192/256,
  content-encrypted, and header-encrypted archives using `-Password` (`[SecureString]`), `-PasswordPlaintext` (`-Pass`),
  `$env:ARCHIVELENS_PASSWORD`, or masked 3-attempt interactive prompts—with zero-extraction metadata listing in fast
  `-ListOnly` when headers are unencrypted, strict credential hygiene, and automatic temporary-file cleanup on failure.
- **Composable `.archivelensignore` & `-UseGitIgnore` Exclusion Engine:** Automatically discovers source-embedded
  `.archivelensignore` rules, optionally honors `.gitignore` files via `-UseGitIgnore`, and lets you stack one or more
  ordered external ignore files via `-IgnoreFiles` (including `.` shorthand for the current working directory's
  `.archivelensignore`) using `.gitignore`-compliant syntax (`**`, `!`, trailing `/`, anchored paths, character classes)
  with a ReDoS-proof linear-time matcher and authoritative `-ExcludeSensitive` OPSEC enforcement.
- **Token & Context Budget Estimator (`-EstimateTokens` / `-TokenizerModel`):** Quickly budget LLM context window usage
  per file, across total extracted content, and for the entire generated report using fast, deterministic heuristic
  calibration profiles (`heuristic`, `cl100k_base`, `o200k_base`, `claude`) tailored for source code and multilingual
  scripts (Persian/Arabic, CJK, Cyrillic, emoji).
- **Structured JSON Output (`-AsJson`) & Universal Stdout Piping (`-Stdout`):** Emit deterministic, RFC 8259 compliant
  UTF-8 (no BOM) JSON (`schemaVersion: "1.2.0"` for local archives/folders; `"1.3.0"` with `"source"` metadata and
  distinct `"provider"` values `"github"`, `"gitlab"`, or `"hamgit"` for remote repositories) or text reports either to
  disk or directly to `stdout` for seamless integration with `ConvertFrom-Json`, `jq`, `Set-Clipboard`, Python, and CI/CD
  pipelines.
- **Fast Dry-Run Inventory (`-ListOnly` / `-DeepScan`):** Inspect archive, folder, or repository contents without
  embedding full file text, with optional byte-level classification via `-DeepScan`, zero-extraction ignore rule
  evaluation for `.zip` archives and local folders, and fast size-based or decoded token budgeting via `-EstimateTokens`.
- **Comprehensive Archive & Stream Support:**
    - `.zip` & remote Git zipballs: Native `.NET` streaming inspection (`System.IO.Compression`) for unencrypted ZIPs,
      with deterministic Central Directory encryption detection routing encrypted `.zip` archives seamlessly through
      **7-Zip (`7z.exe`)**.
    - `.rar`, `.7z`, `.tar`: Automated **7-Zip (`7z.exe`)** container inspection and extraction.
    - `.gz`, `.tgz`, `.bz2`, `.xz`, `.zst`: Automated single-stream decompression **and** automatic two-stage TAR extraction
      for `.tar.gz`, `.tar.bz2`, `.tar.xz`, `.tar.zst`, and `.tgz` archives.
- **Unicode & Multilingual Accuracy:** Strict BOM and byte-stream validation supporting UTF-8 (with/without BOM), UTF-16
  LE/BE, UTF-32 LE/BE, and configurable legacy fallback code pages—preserving Persian (فارسی), Arabic (العربية),
  Chinese, Cyrillic, and source code symbols without silent replacement corruption.
- **Multi-Layered Binary Detection:** Combines known binary extension filtering, tightened magic header byte signatures
  (`MZ`, `ELF`, `PNG`, `PDF`, `SQLite`, `PK`, `Rar!`, `7z`, `XZ`, `ZST`, `BZh`, `GZIP`, `ustar`), NUL-byte scanning, and
  post-decode control-character plausibility checks.
- **Hardened Security:** Blocks Zip-Slip path traversal (`..\`), multi-entry spoofed-header zip bombs, symbolic
  link/reparse escapes, SSRF redirects, and resource exhaustion (configurable entry count, per-file size, and cumulative
  size caps).
- **Atomic Output Protection:** Never overwrites existing reports unless `-Force` is supplied, and writes to a staging
  file first so fatal download or extraction errors never leave behind a corrupt or misleading report.

---

## Supported Platforms & Dependencies

- **Operating System:** Windows 10 / Windows 11 / Windows Server 2016+
- **Shells:** Windows PowerShell 5.1, PowerShell 7+, and Windows Command Prompt (`cmd.exe`)
- **Dependencies:**
    - Local folders/directories, unencrypted `.zip` archives, and **GitHub / GitLab / Hamgit repository URLs**: Zero
      external dependencies (uses built-in `.NET` `System.IO.Compression` and TLS 1.2 `HttpWebRequest`). Optional:
      [GitHub CLI (`gh`)](https://cli.github.com/) or [GitLab CLI (`glab`)](https://gitlab.com/gitlab-org/cli) for
      automatic private-repo authentication.
    - Encrypted `.zip` (ZipCrypto / AES) and `.rar`, `.7z`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, `.zst` archives:
      Requires **[7-Zip](https://www.7-zip.org/)** (`7z.exe`, v24.07+ recommended for native `.zst` support) installed in
      a standard directory (`C:\Program Files\7-Zip`), registered in the Windows Registry, on your `PATH`, or supplied
      via `-SevenZipPath`.

---

## Installation

ArchiveLens installs per-user with **side-by-side semantic versioning** and **does not require Administrator privileges**.

Clone or download this repository and open **PowerShell** in the project folder:

```powershell
# Default install: installs 0.10.0 into Modules\ArchiveLens\0.10.0\ alongside any other versions
.\Install.ps1 -AddToPath

# Install 0.10.0 and remove any older version folders (< 0.10.0)
.\Install.ps1 -RemoveOlderVersions -AddToPath

# Clean install: install 0.10.0 and delete all other version folders
.\Install.ps1 -CleanInstall -AddToPath
```

This script:
1. Copies the `ArchiveLens` module to versioned subdirectories under your user PowerShell module directories for both **PowerShell 7** (`Documents\PowerShell\Modules\ArchiveLens\0.10.0`) and **Windows PowerShell 5.1** (`Documents\WindowsPowerShell\Modules\ArchiveLens\0.10.0`).
2. Installs the command-line wrapper (`ArchiveToText.cmd` and runtime scripts) to `%LOCALAPPDATA%\Programs\ArchiveLens\bin` (keeping it synchronized with the highest installed version when installing side-by-side).
3. Adds `%LOCALAPPDATA%\Programs\ArchiveLens\bin` to your user `PATH` (when `-AddToPath` is specified).

### Uninstallation

Once installed, you do **not** need to keep the downloaded release folder to uninstall or manage versions. You can run the built-in `Uninstall-ArchiveLens` cmdlet from any PowerShell window (or use `.\Install.ps1 -Uninstall` from the repository folder).

All version parameters accept strings with or without a leading `v`/`V` prefix (e.g., `0.9.0` or `v0.9.0`):

```powershell
# Default uninstall: removes all installed versions, the CLI wrapper, and the User PATH entry
Uninstall-ArchiveLens

# Remove only a specific version
Uninstall-ArchiveLens -TargetVersion v0.1.0

# Remove versions strictly older than 0.10.0
Uninstall-ArchiveLens -RemoveOlderThan 0.10.0

# Remove versions older than or equal to 0.9.0
Uninstall-ArchiveLens -RemoveOlderThanOrEqualTo v0.9.0
```

*(Note: All flags above are also supported on `.\Install.ps1 -Uninstall`.)*

If a targeted uninstallation leaves zero versions of `ArchiveLens` on the system, `Uninstall-ArchiveLens` (and `Install.ps1 -Uninstall`) automatically cleans up the shared CLI launcher and User `PATH` entry.

---

## Usage Examples

### PowerShell (5.1 & 7+)

```powershell
# Inspect a local project folder directly (defaults to sibling C:\Projects\MyRepo.txt; prunes .git/ automatically)
Convert-ArchiveToText -Path "C:\Projects\MyRepo" -UseGitIgnore -EstimateTokens

# Copy the current working directory straight to the clipboard as an LLM-ready report
Convert-ArchiveToText . -UseGitIgnore -ExcludeSensitive -Stdout | Set-Clipboard

# Inspect a public GitHub repository (defaults to .\smabedi-ArchiveLens.txt in current directory)
Convert-ArchiveToText "https://github.com/smabedi/ArchiveLens" -UseGitIgnore -EstimateTokens

# Inspect a GitLab repository with nested subgroups and a slash-containing branch
Convert-ArchiveToText "https://gitlab.com/group/subgroup/service/-/tree/feat/oauth-flow" -AsJson -Stdout | ConvertFrom-Json

# Inspect a Hamgit (hamgit.ir) repository using scheme-less shorthand and a SecureString PAT
$pat = Read-Host -AsSecureString "Hamgit PAT"
Convert-ArchiveToText "hamgit.ir/team/backend" -GitToken $pat -UseGitIgnore -EstimateTokens

# Stack multiple ordered ignore files ('.' loads .archivelensignore from the current working directory; later files win)
Convert-ArchiveToText "https://github.com/owner/repo" -IgnoreFiles "C:\Rules\base.ignore", ".", "overrides.ignore" -Force

# Preserve auto-generated remote zipball wrapper folder
Convert-ArchiveToText "https://gitlab.com/group/project" -KeepRepoRootFolder -ListOnly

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

# Pipe pure JSON with token metrics directly to PowerShell automation
$data = Convert-ArchiveToText "C:\Projects\MyRepo.zip" -AsJson -Stdout -EstimateTokens -TokenizerModel cl100k_base | ConvertFrom-Json
$data.summary | Select-Object tokenizerModel, estimatedContentTokens, estimatedTotalTokens
```

### Windows Command Prompt (`cmd.exe`) & Pipelines

```cmd
REM Display built-in CLI help or version
ArchiveToText /?
ArchiveToText --version

REM Inspect a local project folder directly (outputs C:\Projects\MyRepo.txt)
ArchiveToText "C:\Projects\MyRepo" -UseGitIgnore -EstimateTokens

REM Inspect a public GitHub repository (outputs .\smabedi-ArchiveLens.txt)
ArchiveToText "https://github.com/smabedi/ArchiveLens" -UseGitIgnore -EstimateTokens

REM Inspect a GitLab or Hamgit repository via environment variable (safer than passing tokens on the command line)
set "HAMGIT_TOKEN=glpat-..."
ArchiveToText "hamgit.ir/group/project/-/tree/main" -NoInteractive -AsJson -Stdout | jq ".source"
set "HAMGIT_TOKEN="

REM Convenience unified plaintext token flag (-Token; aliases -GHToken, -GLToken)
ArchiveToText "https://gitlab.com/org/private-repo" -Token "glpat-..." -Force

REM Stack multiple ordered ignore files (comma-separated, matching -ExcludePattern; '.' = CWD .archivelensignore)
ArchiveToText "https://github.com/smabedi/ArchiveLens" -IgnoreFiles "C:\Rules\base.ignore,.,extra.ignore" -Force

REM Safer headless CMD decryption via environment variable
set "ARCHIVELENS_PASSWORD=MySecretPassword"
ArchiveToText "C:\Backups\Encrypted.7z" -NoInteractive -Force
set "ARCHIVELENS_PASSWORD="

ArchiveToText "C:\Projects\MyRepo.zip" -ExcludePattern "*.min.js,dist/*" -Force
ArchiveToText "C:\Projects\MyRepo.zip" -Stdout | clip
ArchiveToText "C:\Projects\MyRepo.zip" -AsJson -Stdout -EstimateTokens | jq ".summary"
```

---

## Remote Git Repository URLs (GitHub, GitLab & Hamgit) & PAT OPSEC

ArchiveLens accepts remote repository URLs from **GitHub** (`github.com`), **GitLab** (`gitlab.com`), and **Hamgit**
(`hamgit.ir`) directly in `-ArchivePath` / `-Path` and downloads their official REST API zipball archive without
requiring `git clone`.

### Supported URL Formats & Wrapper-Folder Behavior

- **GitHub:** `https://github.com/owner/repo[.git]`, `https://github.com/owner/repo/tree/<ref>`, `github.com/owner/repo`
- **GitLab:** `https://gitlab.com/group/[subgroup/]project[.git]`, `https://gitlab.com/group/[subgroup/]project/-/tree/<ref>`, `gitlab.com/group/project`
- **Hamgit:** `https://hamgit.ir/group/[subgroup/]project[.git]`, `https://hamgit.ir/group/[subgroup/]project/-/tree/<ref>`, `hamgit.ir/group/project`
- **Default Output Path:** When `-OutputPath` is omitted (and not in `-Stdout` mode), reports default to
  `<owner-or-namespace>-<repo>.txt` (or `.json` with `-AsJson`) in your **current working directory** (flattening nested
  subgroups with hyphens, e.g. `group-subgroup-project.txt`).
- **Wrapper-Folder Stripping:** Remote zipballs wrap all files in an auto-generated root directory (`owner-repo-<sha>/`
  or `project-<ref>-<sha>/`). ArchiveLens strips that single wrapper folder by default so relative paths, root
  `.archivelensignore`, `.gitignore`, and `-ExcludePattern` rules work cleanly from repository root. Pass
  `-KeepRepoRootFolder` to preserve it.

### 4-Tier Authentication Cascade

When downloading from a remote Git host, ArchiveLens resolves authentication in strict order:

1. **Tier 1 (Explicit Parameter):** `-GitToken` (`[SecureString]`; aliases `-GitHubToken`, `-GitLabToken`) -> `-GitTokenPlaintext` (aliases `-Token`, `-GHToken`, `-GLToken`, `-GitHubTokenPlaintext`, `-GitLabTokenPlaintext`). If an explicitly supplied token returns `401`/`404`, ArchiveLens fails fast with exit code `1`.
2. **Tier 2 (Environment):**
    - **GitHub:** `$env:GITHUB_TOKEN` -> `$env:GH_TOKEN`
    - **GitLab:** `$env:GITLAB_TOKEN` -> `$env:GL_TOKEN`
    - **Hamgit:** `$env:HAMGIT_TOKEN` -> `$env:GITLAB_TOKEN` -> `$env:GL_TOKEN`
3. **Tier 3 (CLI Auto-Discovery):** Silently queries `gh auth token` (for GitHub) or host-scoped `glab config get token --host <host>` (for GitLab and Hamgit—ensuring a `gitlab.com` token is never sent to `hamgit.ir` or vice versa).
4. **Tier 4 (Interactive Fallback):** If an unauthenticated or ambient-token request returns `404` or `401` and the session is interactive (`-NoInteractive` is not set, `stdin` is attached, and `stdout` is not redirected in `-Stdout` mode), ArchiveLens prompts once via masked `Read-Host -AsSecureString` and retries.

### PAT OPSEC & Download Security

- **Minimal Token Scope:** Prefer fine-grained read-only tokens (`Contents: Read-only` on GitHub; `read_repository` or `read_api` on GitLab/Hamgit) or manage tokens via `gh auth login` / `glab auth login`.
- **Avoid Shell History Leaks:** Prefer CLI login, environment variables, or `-GitToken` (`[SecureString]`) over `-GitTokenPlaintext` (`-Token`) so tokens are never recorded in `PSReadLine` history or CI logs.
- **SSRF & Token-Leak Prevention:** Only HTTPS URLs on `github.com`, `gitlab.com`, and `hamgit.ir` are accepted; embedded URL credentials (`user:pass@host`) and non-HTTPS schemes are rejected. `Authorization: Bearer` headers are sent **strictly** to the originating API host (`api.github.com`, `gitlab.com`, or `hamgit.ir`) and are **never forwarded** across cross-host redirects.
- **Streaming Cap & Guaranteed Cleanup:** Downloads enforce `-MaxTotalSizeMB` while streaming to `$env:TEMP` and unconditionally delete the temporary ZIP in `finally` on both success and failure.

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

## Ignore Files (`.archivelensignore`, `-IgnoreFiles` & `-UseGitIgnore`)

ArchiveLens supports automatic source-embedded and explicit external exclusion rules modeled after standard `.gitignore` syntax, with zero ambient host-directory side effects.

### Discovery & Precedence (Low to High)

Rules are evaluated in strict order using **last-match-wins** semantics, so later layers (and `!` negation rules within them) override earlier layers:

1. **Source `.gitignore`** *(only when `-UseGitIgnore` is specified)*: Root and nested `.gitignore` files inside the archive, local folder, or repository (evaluated shallowest-to-deepest; any `.gitignore` inside `.git/` is ignored).
2. **Source Root `.archivelensignore`** *(skipped when `-NoRootIgnore` is specified)*: `.archivelensignore` at the source root—or inside the single top-level wrapper folder for archives/zipballs when preserved.
3. **Explicit `-IgnoreFiles` Entries** *(when specified; always applied last even with `-NoRootIgnore`)*: One or more ignore files evaluated strictly in **left-to-right order**, so later files override earlier ones (including `!` negations).
    - Accepts absolute paths (`C:\Rules\base.ignore`), relative paths (`..\shared.ignore`), or file names in the current working directory (`local.ignore`).
    - Pass **`.`** to explicitly load `.archivelensignore` from the current working directory (e.g., `-IgnoreFiles base.ignore, ., override.ignore`, or in CMD `-IgnoreFiles "base.ignore,.,override.ignore"`).
    - Only files are accepted (`.` is the sole CWD shorthand); passing any other directory path fails fast with an error.

Because `.archivelensignore` and `-IgnoreFiles` layers always run after `.gitignore`, **`.archivelensignore` and `-IgnoreFiles` rules take priority whenever rules contradict** (for example, `!dist/` or `!important.log` overrides `dist/` or `*.log` from `.gitignore`).

### Supported `.gitignore` Syntax

- **Comments & Blank Lines:** Blank lines and lines starting with `#` are ignored (escape a literal leading `#` with `\#`).
- **Trailing Spaces:** Unescaped trailing spaces are stripped (`\ ` preserves a literal trailing space).
- **Negation (`!`):** Re-includes a previously excluded file or directory (escape a literal leading `!` with `\!`). Matches `.gitignore` directory pruning semantics: if a parent directory is excluded and not re-included with `!dir/`, children inside it remain excluded.
- **Directory-Only Trailing `/`:** `build/` matches directories named `build` and everything inside them, without excluding a root file named `build`.
- **Anchoring:** Patterns starting with `/` or containing an internal `/` (e.g., `/dist`, `src/temp`) match relative to the ignore file's base directory. Patterns without `/` (e.g., `*.log`, `dist`) match at any depth.
- **Wildcards & Character Classes:** `**` matches zero or more path segments (`**/temp/**`, `logs/**/*.log`, `a/**/b`); `*` and `?` match within a single segment without crossing `/`; `[a-z]` and `[!a-z]` character classes are supported safely without regex backtracking.
- **Case Sensitivity:** Case-insensitive by default on Windows; pass `-CaseSensitiveIgnore` for POSIX-style case-sensitive matching.

### Security, OPSEC & Fast `-ListOnly` Behavior

- **Authoritative Security Exclusions:** Default `.git/` exclusion/pruning (unless `-IncludeGit`), `-ExcludeSensitive`, and explicit CLI `-ExcludePattern` are evaluated **before** any ignore file. An untrusted source's `!` negation rule (such as `!.env` or `!.git/config`) can **never** un-exclude sensitive or `.git` files.
- **Untrusted Input Guard:** Ignore files are capped at `1 MB` and strictly validated as readable text. Oversized or binary source-embedded ignore files emit a warning and are skipped safely; any missing, directory-targeted, oversized, or binary explicit `-IgnoreFiles` entry fails fast with an error.
- **Self-Inclusion:** `.archivelensignore` (and `.gitignore`) files inside a source remain in inventory and are included as text unless excluded by a rule.
- **Fast `-List

---

## Parameters

| Parameter                   | Type           | Default                               | Description                                                                                                                                                                         |
|:----------------------------|:---------------|:--------------------------------------|:------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `-ArchivePath`              | `string`       | *(Prompted)*                          | Local archive path (`.zip`, `.rar`, `.7z`, `.tar`, `.gz`, `.tgz`, `.bz2`, `.xz`, `.zst`), local folder path, or GitHub/GitLab/Hamgit URL (alias: `-Path`).                          |
| `-OutputPath`               | `string`       | `<BaseName>`, `<Folder>`, or `<Repo>` | Destination path (`.txt` or `.json`). Ending with `.json` auto-enables JSON mode. Accepts `-` or `$null` as a `-Stdout` alias.                                                      |
| `-AsJson`                   | `switch`       | `$false`                              | Emits structured UTF-8 (no BOM) JSON (`schemaVersion` `"1.2.0"` local / `"1.3.0"` remote Git) instead of the text report. Defaults output extension to `.json`.                     |
| `-Stdout`                   | `switch`       | `$false`                              | Streams the report (text, JSON, or `-ListOnly`) directly to `stdout` without writing a file to disk.                                                                                |
| `-SevenZipPath`             | `string`       | Auto-detected                         | Explicit path to `7z.exe` for non-ZIP formats and encrypted `.zip` archives.                                                                                                        |
| `-Password`                 | `SecureString` | *(None)*                              | Secure password for encrypted `.zip`, `.rar`, and `.7z` archives (highest precedence; overrides `-PasswordPlaintext` and `ARCHIVELENS_PASSWORD`).                                   |
| `-PasswordPlaintext`        | `string`       | *(None)*                              | Plaintext password convenience parameter (alias: `-Pass`) for headless scripts and CMD. Prefer `-Password` or `ARCHIVELENS_PASSWORD` where possible.                                |
| `-GitToken`                 | `SecureString` | *(None)*                              | Secure Personal Access Token for private GitHub, GitLab, or Hamgit repositories (aliases: `-GitHubToken`, `-GitLabToken`; Tier 1 precedence).                                       |
| `-GitTokenPlaintext`        | `string`       | *(None)*                              | Plaintext PAT convenience parameter (aliases: `-Token`, `-GHToken`, `-GLToken`, `-GitHubTokenPlaintext`, `-GitLabTokenPlaintext`). Prefer `-GitToken`, env vars, or `gh`/`glab`.    |
| `-KeepRepoRootFolder`       | `switch`       | `$false`                              | Preserves the auto-generated top-level wrapper folder in remote Git zipballs instead of stripping it by default.                                                                    |
| `-IncludeGit`               | `switch`       | `$false`                              | Includes files inside `.git/` directories (excluded/pruned by default).                                                                                                             |
| `-ExcludeSensitive`         | `switch`       | `$false`                              | Excludes common credential files (`.env*`, `*.pem`, `*.key`, `id_rsa*`, `*.pfx`, `*.kdbx`, etc.). Authoritative over ignore files.                                                  |
| `-ExcludePattern`           | `string[]`     | `@()`                                 | Wildcard patterns (e.g., `'*.min.js'`, `'node_modules/*'`, `'dist\*'`) to exclude.                                                                                                  |
| `-IgnoreFiles`              | `string[]`     | `@()`                                 | One or more ordered `.gitignore`-syntax ignore file paths (last-match-wins). Pass `'.'` for `<CWD>\.archivelensignore`. Fails fast on missing, directory, or invalid paths.         |
| `-UseGitIgnore`             | `switch`       | `$false`                              \vert{} Opt-in switch to also honor `.gitignore` files inside the archive, folder, or repository (overridden by `.archivelensignore` and `-IgnoreFiles`).                                   \vert{} \vert{} `-NoRootIgnore`             \vert{} `switch`       \vert{} `$false`                              | Audit escape hatch disabling automatic discovery of source-root `.archivelensignore` files only (does not disable `-UseGitIgnore` or explicit `-IgnoreFiles`).                      |
| `-CaseSensitiveIgnore`      | `switch`       | `$false`                              | Enables case-sensitive matching for ignore rules (case-insensitive by default).                                                                                                     |
| `-MaxFileSizeMB`            | `int`          | `10`                                  | Maximum size (MB) for an individual file to be decoded as text (`1`–`500`).                                                                                                         |
| `-MaxTotalSizeMB`           | `int`          | `250`                                 | Maximum cumulative download, uncompressed archive, or folder size (MB) allowed (`1`–`10000`).                                                                                       |
| `-MaxEntryCount`            | `int`          | `10000`                               | Maximum entries allowed before aborting extraction or directory scan (`1`–`500000`).                                                                                                |
| `-FallbackEncodingCodePage` | `int`          | `1252`                                | Fallback code page when strict UTF-8 fails (e.g., `1256` for Persian/Arabic; `0` to disable).                                                                                       |
| `-ListOnly`                 | `switch`       | `$false`                              | Scans source without extracting file contents (prints Sections A, B, C, E to console or `-Stdout` in text mode, or emits JSON without `"files"` to stdout).                         |
| `-DeepScan`                 | `switch`       | `$false`                              | Modifies `-ListOnly` to perform precise, byte-level file classification (and decoded token estimation with `-EstimateTokens`).                                                      |
| `-SaveReport`               | `switch`       | `$false`                              | When used with `-ListOnly`, writes the inventory report (text or JSON) to `-OutputPath`.                                                                                            |
| `-EstimateTokens`           | `switch`       | `$false`                              | Adds approximate per-file, content, and full-report LLM token estimates to Text/JSON reports and `-PassThru` objects.                                                               |
| `-TokenizerModel`           | `string`       | `heuristic`                           | Calibration profile for `-EstimateTokens`: `heuristic`, `cl100k_base`, `o200k_base`, or `claude`. Fast heuristic profiles, not exact BPE vocabularies.                              |
| `-NoInteractive`            | `switch`       | `$false`                              | Disables interactive `Read-Host` prompts (missing path, encrypted archive passwords, and remote Git PAT fallback).                                                                  |
| `-PassThru`                 | `switch`       | `$false`                              | Emits a `PSCustomObject` with run counts, remote source metadata (`SourceProvider`, `SourceRepository`, `SourceUrl`, `SourceRef`), encryption flags, format, tokens, and exit code. |
| `-Force`                    | `switch`       | `$false`                              | Overwrites `-OutputPath` if the file already exists.                                                                                                                                |

> **Note on Token Estimates:** `-TokenizerModel` selects fast, deterministic **heuristic calibration profiles**—not
> exact BPE vocabularies (`tiktoken` / SentencePiece). Estimates account for ASCII prose vs. code punctuation/identifier
> density and higher token densities in non-Latin scripts (Persian/Arabic, CJK, Cyrillic, emoji). When `-EstimateTokens`
> is combined with fast `-ListOnly` (without `-DeepScan`), per-file counts are approximated from `SizeBytes` without
> reading file bodies; add `-DeepScan` for decoded content estimates without embedding file bodies.

---

## Report Structure & Exit Codes

### Text Report Format (Default)

Every generated text report is encoded in **UTF-8 (no BOM)** with normalized LF (`\n`) line endings and contains five sections:
1. **Section A — Report Header and Summary:** Source metadata (`Input Archive` for local archives, `Input Directory` for local folders, or `Source Provider`, `Source Repository`, `Source URL`, and optional `Git Ref` for GitHub/GitLab/Hamgit URLs), optional `Encryption` status line, UTC timestamps, file counts, total bytes scanned, and overall status. When `-EstimateTokens` is active, also includes `Tokenizer Profile`, `Estimated Tokens (Content)`, and `Estimated Tokens (Report)`.
2. **Section B — Complete File Inventory:** Deterministically sorted table of every file (`[Text]`, `[Skipped]`, `[Excluded]`, or `[Failed]`), byte size, optional `Tokens` column (`~<N>` for text files, `-` for non-text when `-EstimateTokens` is active), detected encoding, and classification reason.
3. **Section C — Skipped, Excluded, and Failed Files:** Focused diagnostic list of all non-included files.
4. **Section D — Readable File Contents:** Verbatim text contents enclosed between `BEGIN FILE: <path>` and `END FILE: <path>` delimiters (showing `Metadata: Size= <X> bytes | Tokens= ~<Y> | Encoding= <Z>` when `-EstimateTokens` is active).
5. **Section E — Final Status:** Verification footer and summary counts.

### Structured JSON Format (`-AsJson`)

When `-AsJson` is specified or `-OutputPath` ends with `.json`, ArchiveLens emits deterministic, indented **UTF-8 (no BOM)** JSON (`schemaVersion` `"1.2.0"` for local archives/directories; `"1.3.0"` with a `"source"` metadata object for GitHub, GitLab, and Hamgit repositories):

```json
{
  "schemaVersion": "1.3.0",
  "product": "ArchiveLens",
  "version": "0.10.0",
  "archivePath": "https://hamgit.ir/group/subgroup/service/-/tree/main",
  "archiveFormat": "ZIP",
  "isEncrypted": false,
  "source": {
    "provider": "hamgit",
    "repository": "group/subgroup/service",
    "url": "https://hamgit.ir/group/subgroup/service/-/tree/main",
    "ref": "main"
  },
  "startTimeUtc": "2026-12-26T08:30:00.000Z",
  "endTimeUtc": "2026-12-26T08:30:01.250Z",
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

| Exit Code | Meaning                                                                                                                                                     |
|:----------|:------------------------------------------------------------------------------------------------------------------------------------------------------------|
| `0`       | **Success:** Archive, folder, or repository scanned and all candidate text files decoded cleanly.                                                           |
| `1`       | **Fatal Error:** Missing path, remote Git HTTP/auth/rate-limit error, incorrect password, unsupported format, safety limit, Zip-Slip, or I/O error.         |
| `2`       | **Partial Success:** Report generated, but one or more files failed text decoding (`FailedCount > 0`).                                                      |

---

## License

Licensed under the [MIT License](LICENSE.txt).