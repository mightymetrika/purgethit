# Purgeth It

> ...he purgeth it, that it may bring forth more fruit. — John 15:2 (KJV)

An open-source, local-first utility for evidence-based file cleanup, storage management and workflow artifact lifecycle management.

## v0.2.0

Windows PowerShell 5.1 and Windows Forms; no administrator privileges, database, telemetry or external API required. The main dashboard recommends a recoverable batch of redundant downloads and other narrowly eligible items. It never requires separate installer or ZIP comparison workflows.

### Getting started

Keep the repository in a stable local directory. From that directory, in Windows PowerShell 5.1:

```powershell
.\Install-Shortcut.ps1
```

Double-click **Purgeth It** on your desktop. The shortcut points to this checkout and opens the main cleanup dashboard with cleanup enabled. It does not scan or move anything on launch. If you move the checkout, recreate the shortcut; an existing different shortcut is never silently overwritten. Alternatively:

```powershell
powershell.exe -NoProfile -STA -File .\Dashboard.ps1 -EnableCleanup
```

For read-only dashboard preview, omit `-EnableCleanup`. `-OpenHistory` is an optional launch argument, not the normal startup behavior. Use a trusted, verified checkout; do not change global execution policy to run the application.

1. Click **Scan Downloads**. The default Recommended view shows preselected actionable files and folders, count and logical size. Other risk levels and Details are optional.
2. Uncheck anything you wish to retain. Click **Clean up selected** and approve the batch. Fresh verification can refuse changed or unsupported items. Approved items are moved to local quarantine, not permanently deleted.
3. **Cleanup history** shows recoverable items and prior outcomes. Highlight an item to restore it without overwriting existing files. Check eligible files and use **Reclaim space** only if you want irreversible removal; confirm separately. This bypasses the Windows Recycle Bin. Older installers are unchecked by default for permanent removal; folders are restore-only.

Cleanup and restoration are limited to the ordinary local `$HOME\Downloads` directory. The report-only command below supports other narrow fixed-drive roots. Do not use cleanup for redirected or synced Downloads, or while other applications are actively changing the source or quarantine. Exclude confidential and client-specific locations yourself. Built-in patterns are not a comprehensive detector of important or sensitive material.

### How recommendations work

Age, numbered download names, matching hashes, version/date siblings, possible public availability, scoped preferences and ZIP comparisons inform five risk levels. A low risk label does not itself authorize removal. The recommended batch is limited to executable rules: eligible older verified numbered copies (including PDF and standalone HTML), scoped opt-in duplicate families, recognized older installers with a newer retained installer, and older, supported implementation folders matching a retained ZIP. Newer versions are not content replacements for older installers. ZIP content matching is not proof of metadata equivalence. Advisory rows, protected paths, sensitive or unsupported items, and audit/research data contexts remain outside automatic recommendations according to the implemented checks. Review if you have dependencies the tool cannot detect.

Quarantine is stored under `.purgethit\quarantine` on the same drive. It organizes Downloads but does not free disk space. Permanent removal rechecks eligible quarantined files and retained originals, records the result, and cannot be undone. Folder quarantine preserves a recoverable tree; permanent directory removal is intentionally not supported. Logical sizes are not physical allocation. Keep the repository and quarantine intact while recovery is needed. Do not manually edit the recovery records or payloads.

### Read-only inventory and preferences

```powershell
$result = .\PurgethIt.ps1
Invoke-Item -LiteralPath (Join-Path $result.ReportPath 'report.html')
# Alternative narrow local root, inventory only:
$result = .\PurgethIt.ps1 -Root 'C:\path\to\folder'
```

Use `-NoHash` for metadata only or `-Root @('C:\path\one','C:\path\two')` for independent roots. `-ReportDirectory` can specify a dedicated output location outside scan roots. Local exclusions in `.purgethit\config.json` (see `config/local.example.json`) extend built-in exclusions; local classification rules precede defaults. The dashboard Preferences dialog saves optional scoped duplicate rules locally; it is not required for normal recommendations.

### Report retention and privacy

Each scan produces a private HTML/JSON/CSV inventory. Normal cleanup-enabled dashboard scans register their generated reports and keep the five most recent registered runs, plus runs less than 24 hours old. Older registered reports may be permanently removed automatically only when their expected files and recorded hashes still match. Reports with changed, additional or missing files are retained or flagged if an operation is interrupted. Save a report elsewhere before it expires if you need it. Preview and read-only CLI reports, legacy reports, failed-test fixtures, preferences, quarantine and history are not enrolled in this policy. No cleanup of arbitrary directories is performed by report housekeeping.

Reports and local preferences/recovery records are Git-ignored and may contain confidential filenames and paths. Never publish them. Inventory is read-only evidence, not a backup or proof of disposability. Local paths and metadata can change concurrently; checks reduce accidental races but do not defeat malicious concurrent changes. Unsupported storage, links, inaccessible files and cloud placeholders may be skipped. Logical sizes and counts describe observed items, not every file on the computer.

### Development and tests

Run the synthetic `tests\Run-*.ps1` suites and `Dashboard.ps1 -SelfTest` in Windows PowerShell 5.1; `Install-Shortcut.ps1 -SelfTest` verifies shortcut behavior without creating a real desktop shortcut. Tests use guarded synthetic fixtures and retain failures for diagnosis. See `docs/release-v02.md` for the release scope and acceptance status. Earlier development notes are historical, not the current operating instructions.

MIT license.
