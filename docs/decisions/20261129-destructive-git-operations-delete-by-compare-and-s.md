---
id: destructive-git-operations-delete-by-compare-and-s
title: "Destructive git operations delete by compare-and-swap against the scanned sha"
status: accepted
date: 2026-11-29
source: plan
origin: "#105 plan"
tags: git,safety,cleanup
supersedes:
superseded_by:
accepted: 2026-11-30
---

## Context
#105 (branch-sweep) deletes branches, worktrees and remote branches after an operator confirms a scan. Between the scan and the delete, someone can push to the remote or commit locally, and a plain `git branch -D` or `git push --delete` would then destroy work the operator never saw.
## Decision
Any hivesmith skill that deletes a git ref after classifying it deletes by compare-and-swap against the sha it classified: `git update-ref -d <ref> <sha>` locally and `git push --force-with-lease=<ref>:<sha> origin :<ref>` remotely, re-validating state immediately before acting. A delete whose ref moved is refused and reported, never retried with force.
## Consequences
A plan that deletes a ref by name only (`git branch -D`, `git push origin --delete`) after an earlier classification step, or that forces a delete past a failed lease, contradicts this record.
