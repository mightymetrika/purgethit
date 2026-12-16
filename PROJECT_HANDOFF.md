# Purgeth It - v0.2.0 release handoff

Release date: 2026-12-15. Public repository: mightymetrika/purgethit. Prior published baseline: `6f32b86f5e13d5f0b98909260639cae4e64b1b61`.

The v0.2.0 candidate passed 192 Windows PowerShell 5.1 assertions before publication preparation. Real acceptance verified batch quarantine, individual file restoration, permanent removal of 22 duplicate payloads (102.41 MiB logical size), mixed file/folder quarantine and directory restoration. Normal desktop shortcut startup was verified. No physical disk-space measurement was performed. See `docs/release-v02.md` for scope and limitations.

Publication preparation generalizes owner-specific checks, keeps personal exclusions local, reconciles historical documentation and reruns all synthetic tests (194 expected assertions). Publication is gated by exact source verification, public GitHub identity, explicit source allowlist, fast-forward branch synchronization and release/tag verification. No local inventory, preferences, exclusion rules, quarantine records or real filenames belong in Git. Original local historical documents are preserved outside the tracked source set.

The feature scope is frozen for v0.2.0. Next: use the utility regularly and prioritize evidence-driven improvements to actionable candidates, performance and safe folder storage reclamation. No separate category-specific cleanup workflows. Maintain the distinction between advisory risk and executable recommendations. Never weaken protection for convenience.
