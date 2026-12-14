# Purgeth It - project handoff

## 2026-12-14 - v0.1.0 local acceptance and release checkpoint

Project: mightymetrika/purgethit, MIT, inspired by John 15:2 (KJV). Windows PowerShell 5.1 first; local-first, evidence-based cleanup, general storage management and workflow artifact lifecycle management.

Initial candidate archive SHA-256: a048b564a1725a8da5d90dcda2a09b11da0ce743ef4e99dfe52d526aaa08f41d. User-reported Windows PowerShell 5.1 acceptance: all four source files parsed, 20/20 synthetic assertions passed, real Downloads scan completed with no hash failures, local HTML report opened. No scanned files were moved or deleted. Detailed real scan results and paths remain private and are not included here.

Publication preparation: the repository-export naming heuristic is generalized to avoid embedding a private account name. It remains a classification only, not evidence of disposability. Two synthetic regression assertions exercise the generalized rule; closeout script requires all 22 assertions and source parsing to pass before committing and publishing. No scanner or reporting engine changes. This commit is intended as the v0.1.0 release baseline; remote publication is verified separately by the closeout script, not asserted by this document.

Current scope: read-only fixed-local-drive scanner with explicit roots, conservative exclusions, bounded regex classification, same-size SHA-256 hashing, metadata rechecks, JSON/CSV/HTML reports and synthetic tests. No actual disk reclaim estimate, Git/ZIP verification, automated cleanup, quarantine, or AI yet. Local configuration and reports remain Git-ignored. Naming exclusions are not comprehensive protection for sensitive material.

Next: v0.2.0 recoverable cleanup and safety hierarchy, as defined in docs/roadmap.md. Functional native Windows Forms dashboard, safest-files batch action, deterministic eligibility and revalidation, managed quarantine, restoration and local history. Preserve existing read-only behavior. No database; use local versioned JSON preferences and local records. Do not weaken protection based on repeated user approvals. Begin on a separate development branch after v0.1.0 publication is verified. No changes to other projects.
