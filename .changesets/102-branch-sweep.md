---
issue: 105
pr: 106
type: added
bump: minor
---
- **`/branch-sweep` — clean up finished worktrees and branches, even after squash merges.**
  - **What it covers.** Every worktree, local branch, remote branch, stale tracking ref and stash entry in the current repo is sorted into safe, ambiguous or keep. The evidence holds up after a squash merge:
    - a merged PR whose head is the exact tip;
    - for local branches, a net change already patch-equivalent in the default branch;
    - a closed PR whose commits GitHub still holds.
  - **Confirmation.**
    - One confirmation removes the safe set.
    - Anything that would lose work needs its own approval: uncommitted changes, non-regenerable ignored files, commits held nowhere else, or a prunable detached worktree entry.
  - **Origin has a stricter bar.**
    - A remote branch is only safe with a merged or closed PR whose head is its exact tip.
    - Any branch a PR ever targeted as base (e.g. `develop`, `release-*`) needs explicit approval.
  - **Never offered:** worktrees with a live process, locked worktrees, open-PR branches and bot branches.
  - **Safety.**
    - Every delete is a compare-and-swap against the scanned sha, and there is no blanket `git worktree prune`.
    - Stash entries are only reported.
    - Without GitHub it falls back to offline checks and deletes nothing on origin.
  - **Configuration.** A repo can add regenerable ignored dirs under `[branch-sweep] regenerable` in `.hivesmith/config.toml`. The file is read from the default branch.
