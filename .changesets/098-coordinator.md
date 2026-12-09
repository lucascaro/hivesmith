---
type: added
bump: minor
pr: TBD
---
- **Add `/coordinator`, a session that drives several features at once.** It dispatches one worker per feature, and each worker runs `/feature-loop --park` in its own worktree. A worker never waits on a prompt: at every operator stop it commits a `## Pending decision` to its feature branch and ends. The coordinator batches those decisions for you, then dispatches the worker again with your answer.
  - `hs-coordinator` (new, in `~/.hivesmith/bin`) owns the state. It reconciles every stream from git and `gh`, changes nothing when `gh` is offline, caps concurrent workers (`[coordinator] max_in_flight`, default 2), refuses to run two plans that touch the same files, detects stalled workers, and writes a local Markdown board under the git common dir.
  - Autonomy still comes only from `hs-decision authorize`. The coordinator itself merges, releases and deletes nothing.
  - On Claude Code, `hs-coordinator hook install` adds an optional user-level hook. It warns when the coordinator session edits a file and records a `self_edit` metric; it never blocks. On compaction or resume, it reprints the reconciled state.
  - New `--park` / `--non-interactive` modes in `/feature-loop`, `/review-loop`, `/autofix` and `/merge-gate`, and a new `coordinator` event in `hs-metric`.
