# v0.2.0 release acceptance and scope (2026-12-15)

The published v0.1.0 baseline remains `6f32b86f5e13d5f0b98909260639cae4e64b1b61`. Local development has the cumulative v0.2.0 implementations applied; publication is not implied by this checkpoint.

## Accepted before final housekeeping

Windows PowerShell 5.1: 177 passing assertions (147 engine and 30 dashboard). Real acceptance: 26 files quarantined, one restored, 22 verified duplicate payloads permanently removed (102.41 MiB logical size), no reported failures. Three older installers remain recoverable. Mixed batch moved one duplicate and three verified implementation folders into quarantine; one folder restored, two remain recoverable. No physical free-space measurement was performed. No private file paths or report contents are included.

The recommended view replaces category-specific actions. Automatic archive comparison contributes folder evidence. Age, versions, date siblings, numbered copies and possible public provenance contribute advisory ranking. Only bounded executable rules can authorize cleanup with batch approval. Folder deletion is intentionally unsupported; the folder recovery contract does not establish ZIP equivalence for all filesystem metadata.

## Final implementation

Set report and dashboard versions to 0.2.0. Add an optional desktop shortcut that launches the normal main dashboard, not history, with recoverable cleanup enabled. No global execution-policy changes, automatic scan, admin elevation or automatic cleanup of Downloads. Existing unrelated shortcuts are not overwritten.

Normal cleanup-enabled dashboard scans register the current completed report with a versioned marker containing SHA-256 digests of all eight generated outputs. Keep the newest five registered runs and any registered run younger than 24 hours. Only older complete, unchanged registered runs in the exact managed report root qualify for permanent housekeeping. The current report is always retained. No recursion; unexpected content, links, unsupported attributes and additional streams refuse housekeeping. Interrupted runs remain visible on disk and are not silently retried as complete reports. CLI, preview and preexisting unregistered reports are deliberately excluded; export/copy reports elsewhere before expiration. No quarantine, journal or preference pruning. This is internal report retention, not a new cleanup category or user-facing button.

Final release-readiness validation passed all 192 Windows PowerShell 5.1 assertions (177 previous, 12 report housekeeping, 3 shortcut). The installed desktop shortcut opened the normal v0.2.0 dashboard. Publication preparation generalizes private-owner-specific logic, adds two synthetic regression assertions for generic export and local exclusion protections, and reruns the full 194-assertion suite before commit and push. Earlier notes are historical; local documentation discrepancies are preserved privately, not published. Publication status is verified from GitHub rather than assumed here.

Future work after v0.2.0: expand actionable candidates using evidence from actual use, improve scan performance when justified, and consider safe storage reclamation for folders. No need to expand release scope to all possible computer cleanup tasks.
