---
issue: 105
pr: 106
type: added
bump: minor
---
- **`/branch-sweep` — clean up finished worktrees and branches, even after squash merges.** It sorts every worktree, local branch, remote branch, stale tracking ref and stash entry in the current repo into safe, ambiguous or keep, using evidence that holds up after a squash merge: a merged PR whose head matches the tip, a net change already patch-equivalent in the default branch, or a closed PR whose commits GitHub still holds. One confirmation removes the safe set; anything that would lose work (uncommitted changes, non-regenerable ignored files, commits held nowhere else) needs its own approval. Worktrees with a live process, locked worktrees, open PRs and bot branches are never offered. Every delete is a compare-and-swap against the scanned sha, stash entries are only reported, and without GitHub it falls back to offline checks and deletes nothing on origin. A repo can add regenerable ignored dirs under `[branch-sweep] regenerable` in `.hivesmith/config.toml`.
