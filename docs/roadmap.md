# Roadmap

The objective is a general-purpose local utility that establishes evidence of why files may no longer be needed and prevents future clutter while protecting valuable work.

| Milestone | Scope |
| --- | --- |
| 0.1 | Read-only inventory, exact hash groups, workflow naming heuristics, logical sizes and local reports. |
| 0.2 | Recoverable cleanup, five safety levels, native Windows Forms dashboard, safest-files batch action, revalidation, quarantine, restore, manifests and local history. |
| 0.3 | Personalization with explicit scoped preferences, recorded decisions, installer retention and deterministic rule-based reclassification. |
| 0.4 | Git and ZIP evidence, project awareness, preserved acceptance evidence, research workflow support and artifact lifecycle management. |
| 0.5 | General computer maintenance, broader storage analysis, supported Windows maintenance, development caches and optional recurring read-only scans. |
| 0.6 | Optional AI-assisted classification and rule suggestions, without deletion authority or default external data disclosure. |

## v0.2 acceptance boundary

The main interface should make routine low-risk cleanup a single batch action rather than require individual review. The existing scanner and HTML reports remain available. Separate artifact categories from safety levels: very low risk, low risk, moderate risk, high risk, and protected. Unknown items default to review/retain. Protected items cannot be promoted by user preferences. Only positively verified and narrowly scoped redundant files may enter the initial safest-files batch. Prefer exact numbered download siblings at the explicitly approved Downloads root, with a designated unnumbered retained copy; matching bytes alone do not establish functional redundancy. Exclude sensitive data, unique work, active downloads, linked/unsupported files, audit-bundle contents and ambiguous contexts from the initial automatic rule. The default action is recoverable quarantine, not permanent deletion.

Revalidate source, retained copy, scope, file identity and protections at execution; refuse stale or ambiguous evidence. Never remove a retained copy in the same plan. Use durable manifests and local event history, collision-safe restore, and failure recovery. Do not overwrite existing files. Test successes and refusals using synthetic fixtures before any real cleanup. A same-volume quarantine organizes files but does not itself reclaim disk space. No permanent purge in v0.2 unless separately designed and authorized.

Use Git-ignored local JSON for preferences and CSV or JSON Lines for decision/event records; no database or external service is required. Start with fixed conservative rules and a versioned preference structure; preference-driven promotion is a later milestone and cannot weaken mandatory safeguards. No background cleanup by default. Keep local paths, scan reports and private research information out of Git. System directories, credentials, raw research data, client records, databases and Git metadata remain protected. Never assume that ignored or untracked files are disposable.
