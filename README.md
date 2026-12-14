# Purgeth It

> ...he purgeth it, that it may bring forth more fruit. — John 15:2 (KJV)

An open-source, local-first utility for evidence-based file cleanup, storage management, and workflow artifact lifecycle management.

## v0.1.0: inventory and discovery

Windows PowerShell 5.1, no external dependencies or administrative privileges. This version inventories selected folders, classifies likely workflow artifacts, summarizes logical sizes, and detects matching SHA-256 hashes. It never deletes, moves, quarantines, or executes scanned files. Reports are written to a separate directory. No telemetry or AI API is used.

### Quick start

From the repository directory in Windows PowerShell 5.1:

```powershell
.\tests\Run-Tests.ps1
$result = .\PurgethIt.ps1
Invoke-Item -LiteralPath (Join-Path $result.ReportPath 'report.html')
```

The default root is `$HOME\Downloads`. If your Downloads folder is redirected, specify the actual local path explicitly:

```powershell
$result = .\PurgethIt.ps1 -Root 'C:\Users\YourName\Downloads'
```

Use `-NoHash` for a metadata-only scan; it does not detect exact duplicates. For multiple independent local roots, use `-Root @('C:\path\one','C:\path\two')`. No drive-root, whole-user-profile, network, removable, reparse or known protected root is supported. Prefer narrow, explicitly chosen roots; only Downloads is the default. Stop other tools that are actively generating or changing the files being scanned.

### Personal rules

Copy `config\local.example.json` to `.purgethit\config.json` after creating `.purgethit`, or supply `-ConfigPath` explicitly. The local configuration and reports are ignored by Git. `roots` and `-Root` select scan roots (command line wins). `excludedPaths` accepts absolute local fixed-drive paths. `excludedDirectoryNames` is case-insensitive; `excludedFilePatterns` and `classificationRules` use case-insensitive regular expressions with timeouts. Local exclusions extend, never replace, built-in exclusions. Local classification rules precede defaults; IDs must be unique. A matching name in a relative path is sufficient to classify the file, so categories are suggestions only. Exclude all confidential and client-specific locations yourself before scanning. Do not rely on built-in names/extensions to detect sensitive material.

### Outputs

Each scan creates a unique folder under `.purgethit\reports` by default. `-ReportDirectory` may select another dedicated local folder outside all scan roots. `report.html` is a standalone overview; `inventory.json` contains complete observed records; `files.csv`, `categories.csv`, `folders.csv`, `duplicates.csv` and `skipped.csv` provide tabular views. Only runs containing `COMPLETE.txt` should be treated as finished. Keep reports local, since they contain full paths and filenames, including skipped paths. CSV formula-like strings are prefixed with an apostrophe; JSON contains original values. Reports are not automatically purged in this release.

### What evidence means

- Files with a shared nonzero logical size are hashed using SHA-256; equal lengths alone are insufficient. Hashing is read-only and reads candidate file contents locally. Empty files are not hashed because they offer no nominal byte savings.
- A duplicate group is a set of matching observed hashes, not a deletion recommendation. No retained copy is designated. Names, versions, age and category never establish disposability.
- Logical byte totals are not allocated disk usage. Nominal duplicate bytes assume one copy is retained and do not account for hard links, sparse files, compression, or filesystem overhead.
- The scan is not an atomic snapshot. Attribute/metadata checks and shared-read file handles reduce accidental races but do not defeat malicious concurrent filesystem changes. Long paths, inaccessible files, offline/cloud placeholders, links and unsupported storage may be skipped or refused. Exclusion of cloud files is conservative but not a guarantee for every sync provider. Do not scan synced or sensitive locations unless you understand their behavior.
- Reports count observed eligible files only; skipped directories may hide many files. Failed hashes are not duplicate evidence. No Git/ZIP content verification, reproducibility determination, filesystem identity or cleanup authorization is implemented yet.

### Tests

`tests\Run-Tests.ps1` creates only GUID-named synthetic test data under `tests`, checks results, and removes only its own fixture after passing. Use `-KeepFixture` to retain it. A failed test leaves its fixture for diagnosis. No real data is needed. The scanner itself has no deletion operation.

### Development

See `PROJECT_HANDOFF.md` and `docs\roadmap.md`. MIT license. The first release is read-only. Recoverable cleanup and the safety hierarchy are planned for v0.2.0.
