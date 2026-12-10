---
id: a-coordinator-stream-keeps-its-durable-state-on-it
title: "A coordinator stream keeps its durable state on its feature branch"
status: proposed
date: 2026-12-08
source: plan
origin: "#98 plan"
tags: coordinator,state,worktree
supersedes:
superseded_by:
---

## Context
Isolated worker subagents cannot write another worktree or the git common dir, and a worker may die with the session. The lucas-game-studios orchestrate skill drifted because its state file and each item's own status were two sources of truth.
## Decision
A stream's stage, pending decision, ledger and gate verdict are read from committed content on its feature branch and from gh. The coordinator's own state holds only registrations, dispatch times and merge history, and only the reconcile script corrects it.
## Consequences
A plan that stores stream stage or pending decisions in a coordinator-side file, or relies on the host's live-agent list for liveness, contradicts this record.
