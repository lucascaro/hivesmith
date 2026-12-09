---
id: deleting-a-branch-on-origin-requires-a-pr-whose-he
title: "Deleting a branch on origin requires a PR whose head is its exact tip"
status: accepted
date: 2026-11-30
source: gate
origin: "#105 gate"
tags: git,cleanup,safety,remote
supersedes:
superseded_by:
accepted: 2026-11-30
---

## Context
Review of #105 (branch-sweep) found, one path at a time, that content-based evidence (no unique commits, net change already in the default branch) is not enough to delete a branch on origin: long-lived names such as develop, staging and release-* matter on their own even when their content is in main. The operator generalized the rule rather than patching each path.
## Decision
An automated or skill-driven deletion of a branch on origin is safe only when a merged or closed same-repo PR has that branch's exact current tip as its head. Any branch a PR ever targeted as its base is an integration branch and is never deleted without explicit per-item approval. Local branch deletion may rely on content evidence.
## Consequences
A plan that deletes origin branches because they have no unique commits, because their change is already in the default branch, or because of any PR history that does not match the exact tip, contradicts this record.
