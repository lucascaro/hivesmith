---
id: skills-never-drop-git-stash-entries
title: "Skills never drop git stash entries"
status: accepted
date: 2026-11-29
source: operator
origin: "brainstorm: Add a skill that safely cleans up finished worktrees and branches"
tags: git,stash,safety
supersedes:
superseded_by:
accepted: 2026-11-30
---

## Context
The git stash stack is shared by every worktree of a repo and by concurrent agent sessions. An entry that looks stale may belong to a session running right now. This came up while scoping the worktree/branch cleanup skill (#105).
## Decision
No hivesmith skill drops, pops or clears stash entries it did not create in the same run. Cleanup and hygiene skills may report stash entries (age, source branch) but never remove them.
## Consequences
A plan that runs `git stash drop`, `git stash clear` or `git stash pop` on entries it did not create itself, including "stale" cleanup, contradicts this record.
