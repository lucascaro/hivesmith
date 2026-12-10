---
id: the-coordinator-self-edit-rule-warns-and-measures
title: "The coordinator self-edit rule warns and measures, never blocks"
status: proposed
date: 2026-12-08
source: operator
origin: "#98 plan"
tags: coordinator,enforcement,hooks
supersedes:
superseded_by:
---

## Context
The operator chose soft enforcement for the rule that the coordinator never edits files: it should not edit, but nothing blocks it.
## Decision
The coordinator's self-edit hook allows the call, warns in context, and emits a coordinator self_edit metric. It never denies.
## Consequences
A plan that makes the hook deny edits, or drops the metric, contradicts this record until the operator supersedes it.
