---
id: branch-or-worktree-age-alone-never-makes-it-safe-t
title: "Branch or worktree age alone never makes it safe to delete"
status: accepted
date: 2026-11-29
source: operator
origin: "brainstorm: Add a skill that safely cleans up finished worktrees and branches"
tags: git,cleanup,safety
supersedes:
superseded_by:
accepted: 2026-11-30
---

## Context
Squash merges hide merge status from git ancestry checks, so inactivity is a tempting stand-in for "done". Old branches can still hold the only copy of unpushed or abandoned-but-wanted work.
## Decision
Deleting a branch, worktree or remote branch needs positive evidence that its work is recoverable or already shipped: no unique commits, a merged PR with a matching head, net change already on the default branch, or a PR ref still held by GitHub. A pipeline stage of DONE only backs up one of these. Age or inactivity may rank or flag items, but never classifies them as safe on its own.
## Consequences
A plan that auto-deletes, or marks as safe, branches or worktrees because they are older than N days without one of those signals contradicts this record.
