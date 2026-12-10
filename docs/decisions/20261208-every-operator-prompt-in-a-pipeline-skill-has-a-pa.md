---
id: every-operator-prompt-in-a-pipeline-skill-has-a-pa
title: "Every operator prompt in a pipeline skill has a park-mode path"
status: proposed
date: 2026-12-08
source: plan
origin: "#98 plan"
tags: coordinator,autonomy,park
supersedes:
superseded_by:
---

## Context
Coordinator workers are subagents. Claude Code strips AskUserQuestion from every subagent, so a prompt inside feature-loop, review-loop, autofix, merge-gate or changelog-update either hangs or gets skipped when a worker reaches it.
## Decision
Any skill reachable from feature-loop that asks the operator a question must also say what it does in park mode: record the pending decision on the feature branch and end the run, or apply a stated default.
## Consequences
A plan that adds an AskUserQuestion call to a skill in the feature-loop chain without a park-mode path contradicts this record.
