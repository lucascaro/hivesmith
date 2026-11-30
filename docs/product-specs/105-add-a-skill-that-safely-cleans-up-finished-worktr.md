---
issue: 105
title: Add a skill that safely cleans up finished worktrees and branches
type: enhancement
complexity: M
priority: P2
pr: 106
shipped: 2026-11-30
stage: DONE
---

# Add a skill that safely cleans up finished worktrees and branches

- **Exec plan:** [docs/exec-plans/completed/105-add-a-skill-that-safely-cleans-up-finished-worktr.md](../exec-plans/completed/105-add-a-skill-that-safely-cleans-up-finished-worktr.md) (or completed/)

## Problem

An operator who runs many features in parallel (Hive sessions, Claude Code worktrees, pipeline branches) piles up worktrees, local branches and remote branches faster than they get removed. This repo alone has 12 worktrees, 82 local branches, and 19 remote branches against 1 open PR. That wastes disk, slows git and tooling, and makes it hard to see what is actually in flight. Cleaning up by hand is risky because almost everything is squash-merged, so git's own "merged" checks report finished branches as unmerged, and the operator cannot tell done work from abandoned or in-progress work without checking each one.

## Desired behavior

- In any repo, the operator runs one skill. It sorts every worktree, local branch, remote branch, stale remote-tracking ref and stash entry in that repo into **safe**, **ambiguous** or **keep**, and records why for each.
- **Safe** means done, with no work that cannot be recovered. That covers:
  - a branch with no commits beyond the default branch;
  - a merged PR whose head matches the branch tip;
  - a branch whose net change is already in the default branch;
  - a PR closed without merging whose commits GitHub still holds (the PR number is reported as the way back).
- **On origin the bar is higher**, because a branch name can matter on its own (`develop`, `staging`, `release-*`). A remote branch is safe only when a merged or closed same-repo PR has its exact tip as head. Any other would-be-safe remote branch is ambiguous (`no-pr-evidence`). A branch that any PR ever targeted as its base is ambiguous (`integration-branch`), whatever its content.
- A spec at `DONE` or a plan in `completed/` only backs up one of the signals above. It is never enough on its own.
- **Ambiguous** means it looks done, but removing it would lose something. That covers:
  - unpushed commits or uncommitted changes;
  - ignored files outside the regenerable list (extendable per repo, read from the default branch);
  - a closed PR GitHub no longer holds;
  - reverted (net-zero) work;
  - a detached or prunable worktree entry whose commits nothing else holds;
  - the origin cases above.

  Each ambiguous item lists what would be lost.
- **Keep** covers the default branch, the current worktree, any worktree with a live session or process in it, branches with an open PR, the base branch of an open PR, bot branches, remote branches whose sha isn't available locally, and unmerged work. Fork PRs never count as evidence.
- The report is short. Safe items appear as counts grouped by reason, with detail on request. Ambiguous and keep-for-a-reason items appear one by one.
- One confirmation removes the whole safe set. Each ambiguous item needs its own explicit OK. Keep items are never offered.
- Removing a worktree also removes its local branch when that branch is safe. Remote branches are deleted on GitHub. Stale remote-tracking refs and prunable worktree entries are classified like any other item and removed one by one, only when confirmed. There is never a blanket prune. Repo garbage collection runs after the deletions, with its own worktree pruning disabled.
- Stash entries are listed with their age and source branch, and are never dropped.
- Without GitHub (offline or no `gh` auth), the skill still runs on the offline signals. Pushed branches whose PR state is unknown become ambiguous, remote branches are not classified, nothing is deleted on origin, and the report says GitHub was unavailable.

## Success criteria

- **No work lost.** After a run, every commit that was on a removed branch or worktree either is still reachable from the default branch, from origin, or from a GitHub PR ref, or has its change already patch-equivalent in the default branch (`git cherry` reports it as applied). The only exceptions are ambiguous items the operator explicitly approved one by one.
- **No live session touched.** A worktree with a live agent or Hive session (or another open process) in it is never removed and shows as keep with that reason.
- **Default branch and current worktree untouched.** Neither is ever offered for removal.
- **Squash merges recognised.** A branch whose PR was squash-merged and whose tip matches the PR head lands in safe, even though `git branch --merged` does not list it.
- **Idempotent.** Running again straight after a confirmed cleanup puts nothing in safe.
- **Short report.** With N safe items, the safe section is one line per reason with counts, not N lines.
- **Offline fallback works.** With `gh` unauthenticated or no network, the run finishes, deletes no remote branch, and the report states that GitHub was unavailable.
- **Stashes untouched.** No stash entry is dropped in any run.

## Non-goals

- **Cleanup at the source.** `feature-loop`, `merge-gate` and `pr-queue` won't be changed to remove their own worktree or branch after merging. This skill only cleans up what has already piled up.
- **Disk outside git.** Shared caches, graphify caches, `~/.hivesmith` telemetry and build directories outside worktrees are out; they get their own brainstorm later.
- **Other repos.** One run covers only the repo it runs in.
- **Unattended runs.** Nothing runs on a schedule and nothing is deleted without the operator confirming.
- **Dropping stashes.** Stash entries are reported, never removed.
- **Bot and fork branches.** Remote branches that belong to bots, to forks, or to open PRs are never deleted.
- **Age alone.** Being old or inactive is never, on its own, a reason to call something safe.

## Notes

- Open: how the skill detects a "live session" in a worktree (Hive, Claude Code, other harnesses). That's an implementation question for research, but it affects the no-live-session success criterion.
- Adjacent: spec 098 (coordinator task board) also tracks in-flight streams; not a duplicate.
- Squash-merge detection signals considered: merged PR with matching head, net change already in the default branch, branch with no commits beyond the default branch, closed PR whose commits GitHub still holds at `refs/pull/N/head`, pipeline stage DONE. Commit ancestry checks (`git branch --merged`, `git cherry`) don't detect squash merges.
- Prior lessons from the brain (another project): a failed `git worktree add -b` still creates the branch, which is one source of orphan branches with no worktree. Cleanup state keyed by a resource has to cover every deletion site.
