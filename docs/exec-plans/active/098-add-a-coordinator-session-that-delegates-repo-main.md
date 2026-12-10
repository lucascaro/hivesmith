# Add a coordinator session that delegates repo maintenance to subagents and runs periodic jobs

- **Spec:** [docs/product-specs/098-add-a-coordinator-session-that-delegates-repo-main.md](../../product-specs/098-add-a-coordinator-session-that-delegates-repo-main.md)
- **Issue:** #98
- **Status:** active
- **PR:** #109
- **Branch:** feature/98-add-a-coordinator-session-that-delegates-repo-main
- **Phase:** 1 of 3          <!-- optional: "N of M" when this plan's PR delivers one slice of a
                             multi-phase feature. Absent (or "—") means single-phase, and the
                             gate behaves as it always has. While N < M, /merge-gate records a
                             per-phase PASS and refuses to write DONE. To start phase N+1:
                             reset the spec's `stage:` to IMPLEMENT, bump this field, and clear
                             `PR:`/`Branch:` above. -->

<!--
Stage is **not** carried here. The spec's YAML frontmatter `stage:` is the
sole source of truth. Skills read and write stage from the spec — never from
this file or from the generated `docs/product-specs/index.md`.
-->


## Summary

Phase 1 of 3: the coordinator. One operator-facing session dispatches one worker per feature into its own worktree. Each worker runs `feature-loop` there and parks at operator stops instead of prompting. The coordinator reconciles durable state with a tested script and surfaces pending decisions. Periodic jobs (Phase 2) and research/ideation workers (Phase 3) are out of this PR.

## Research

### Relevant code
- `skills/feature-loop/SKILL.md`
  - Plan stop: step 33, :302-319. On approval, step 34 writes sections and then `stage: IMPLEMENT` last (:329).
  - Merge stop: step 51, :411-435.
  - Other prompts: :155 (under-specified refusal), :170 (`ask` issue policy), :182 and :224 (clarifying rounds 1Q/3Q).
  - Phase 0 maps PLAN to Phase 4 (:147) and re-drafts. Park mode needs a "pending answer exists, go to step 34" branch.
  - `allowed-tools` (:6) restricts nothing.
- `skills/review-loop/SKILL.md`: it never prompts. Escalations stop the loop with a PR comment (:257-275), and §4a owns the GATE transition (:292). It calls `autofix`, which **does** prompt: "Apply N safe fixes?" at `skills/autofix/SKILL.md:154-163`, risky items at :208-215 and :244. Park mode needs a waiver there.
- `skills/merge-gate/SKILL.md`: prompts on NEEDS_FOLLOWUP (:157-162) and on missing criteria (:45, :190). It never merges (:145).
- `skills/plan-html/wait.sh`: the blocking operator wait. Park mode bypasses it.
- `skills/changelog-update/SKILL.md:21`: "Ask the user if ambiguous".
- `scripts/metrics/emit.sh`: `SCHEMA` :90-132, `ENUM` :139-180, INT/RANGE :182-197. Unknown event or field exits 64. `project` is the worktree basename (:74-75), so worker events carry the worktree name.
- `scripts/metrics/emit-test.sh`: `accept()` :123-130, `reject()` :71-77.
- `skills/branch-sweep/sweep.sh`:
  - common dir :41; default branch :54-65; gh online probe :68-84; config read from the default branch :99-112; spec DONE/pr from the default branch :115-121; process-cwd liveness :125-144; porcelain worktree parser :259-317.
  - All of it is inline top-level code, not a sourced lib.
- `skills/branch-sweep/test/run-all.sh`: hermetic git env :15-21, `setup()` with bare origin plus stub `gh` :62-91, gh-failure test :296-307. This is the fixture pattern for the reconcile test.
- Hooks today:
  - `scripts/telemetry/install-hooks.sh` (per-user, SubagentStart/Stop).
  - `skills/graphify-init/graphify-setup.sh` (per-project). Its security rule: the hook target lives in a gitignored dir and is invoked via `sh -c '[ -x ... ] || exit 0; exec ...'` (:235-260).
  - No hivesmith SessionStart hook exists, and no deny hook exists.
- `agents/hs-reviewer.md:4-5`: `disallowedTools: Edit, Write, NotebookEdit`. Agent frontmatter is the only enforcement hivesmith uses today.
- `install.sh`:
  - New `skills/<x>/` and `agents/*.md` are picked up automatically.
  - bin links: `brain_links` :1080-1099 and the uninstall list :757, both by hand.
- `skills/pr-queue/SKILL.md`: `--max-parallel N` (:88, :128). Scratch worktree per PR (:95-97). Workers return an `escalate_reason` JSON envelope rather than waiting (:189-221). This is the closest prior art.
- `scripts/decisions/decision.sh`:
  - `authorize plan` :594-652. Exits 0 only for S, approve, conf>=8, must-fix 0, conflicts 0, and `plan_paths` coverage.
  - Exit codes :27-29.
  - `fetch_base` :536-557 compares FETCH_HEAD with ls-remote. Concurrent workers can trip a spurious escalate.
  - **No accepted record here has `authorizes:`**, so every authorize escalates today. Autonomy tests need a fixture record.
- `scripts/regen-generated.py`: `split_frontmatter` :79, `load_all` :114, `ACTIVE_STAGES` :40. No "list active" CLI.
- Plan `### Files to change` / `### New files`: backticked paths, and no parser exists.

### Host facts (Claude Code docs, 2026-12-08)
- AskUserQuestion is **filtered out of every subagent**. A dispatched worker cannot ask the operator, so park-at-stop is mandatory, not a nicety. https://code.claude.com/docs/en/sub-agents.md
- Subagents can run `Skill`, and can nest up to 3 levels.
- `isolation: "worktree"` exists. Changed worktrees persist until a `cleanupPeriodDays` sweep, and they are locked while running.
- Whether a background subagent survives the parent session's exit is **undocumented**. `claude -p` caps background waits at 10 min. Liveness therefore cannot rely on the host's agent list.
- Skill `allowed-tools` only pre-approves. Skill `disallowed-tools` removes tools, but in the main thread that clears on the next user message, so it can't hold a long-lived coordinator.
- `claude --agent <name>` runs the **main thread** under an agent definition's `tools`/`disallowedTools`. That is the mechanical "coordinator never edits". Bash can still write, so Bash needs deny rules or a PreToolUse hook.
- PreToolUse deny: `{"hookSpecificOutput":{"hookEventName":"PreToolUse","permissionDecision":"deny","permissionDecisionReason":"..."}}`. Hooks cannot see the active skill, so use a marker file or env var.
- SessionStart sources: startup, resume, clear, compact, fork.
- Agent teams are experimental, with no resume. The spec's non-goal already excludes them.

### Constraints / dependencies
- #99 is DONE. `hs-decision authorize` exists.
- Accepted records that bind this feature:
  - `records-stand-in-for-operator-stops-only-through-h`: autonomy only through `authorize`.
  - `only-the-operator-accepts-or-supersedes-decision-r`.
  - `branch-or-worktree-age-alone-never-makes-it-safe-t`: a stalled stream is never deleted for inactivity.
  - `destructive-git-operations-delete-by-compare-and-s` and `deleting-a-branch-on-origin-requires-a-pr-whose-he`: the coordinator delegates cleanup to `branch-sweep`.
  - `skills-never-drop-git-stash-entries`.
- The plan declares `Phase: 1 of 3`. The gate must not write DONE after this PR.

### Conventions card
- **Lint:** the AGENTS.md shellcheck list (mirrors the ci.yml shellcheck job). Add every new `.sh` to AGENTS.md:80 **and** the ci.yml `additional_files`.
- **Script suites:** the AGENTS.md `for s in ...` loop, then `bash scripts/decisions/decision.sh lint && bash scripts/decisions/decision.sh check`. A new test joins both AGENTS.md:91 and the ci.yml script-suites loop (:214-225).
- **Skill portability:** `bash tests/skill-portability-test.sh`. New skill contract lines go there. If it is an entry skill, its preamble comes from `scripts/upgrade/sync-preamble.sh` (ENTRY_SKILLS :35), and `--check` must pass.
- **Install smoke and render:** `HOME=$(mktemp -d) && mkdir -p "$HOME/.claude" && ./install.sh --prefix hs- --dry-run` (and `--prefix ""`). Render: grep `.rendered/hs-/skills/...`.
- **Changelog:** user-visible, so add `.changesets/<slug>.md` via changelog-update. CI fails when `[Unreleased]` is empty.
- **Conventions:**
  - bash 3.2-compatible scripts that end in `RESULT: PASS|FAIL` lines.
  - Hermetic fixture tests (bare origin plus stub `gh`).
  - No hardcoded `/hs-<skill>` (golden principle 5, ci.yml:116-127).
  - Claude-only hook setup is labelled as such (skill-portability-test :140-141).
  - Metrics fail loudly; never use `|| true`.

### Prior lessons
- `subagent-tool-grants-are-the-only-enforcement` (universal): a `tools:` grant is the only enforcement. An agent with Bash can still write, push and merge.
- `failed-git-worktree-add-still-creates-the-branch`: `worktree add -b` leaves the branch behind even when it fails. Judge ownership by a before/after probe, not by the exit code.
- `cleanup-must-cover-every-deletion-site`: state keyed by worktree path must be cleared wherever the worktree is destroyed. Re-created paths inherit stale state.
- `hook-events-invert-judge-order-per-entity` (headline only): parallel tool calls fire hooks in parallel and in unexpected order.
- Decision records: the five binding ones above. No conflicts found; the spec's autonomy rule was aligned to `authorize` on 2026-12-08.

## Approach

Phase 1 of 3. The coordinator is a **thin skill on top of one tested script**. The model handles routing and talking to the operator. The script handles everything that has to stay correct over time: state, reconcile, cap, overlap, and the board.

**Worker model, verified by two spikes on 2026-12-08:**
- A worker is a host subagent in the background with `isolation: worktree`.
- An isolated worker **cannot enter or write another worktree**, and it **cannot write the git common dir**.
- It **can** `git switch` to an existing branch, commit, and `git switch --detach`.

So **the feature branch is the stream's only durable state**:
1. **Dispatch.** The coordinator runs `hs-coordinator dispatch <NNN>`. That checks the claim, the cap and plan-file overlap, registers the stream, and prints the branch name. The coordinator then spawns a worker with a fixed brief.
2. **Worker start.** The worker runs `git fetch`; a `cannot lock ref` race gets one retry. If `feature/<NNN>-<slug>` exists, it runs `git switch` to it; otherwise `git switch -c` from the default branch.
   - `feature-loop` is `disable-model-invocation: true`, so the worker **Reads and follows the installed `<prefix>feature-loop/SKILL.md`** in park mode. The prefix is resolved from `~/.hivesmith.toml`, never hardcoded.
3. **Park, before any PR exists** (stop at the plan, the overlap check, `implement`'s failing checks, or Phase 1 questions):
   - The worker writes a `## Pending decision` section into the exec plan: `stop:`, `ask:`, `options:`, with the draft below it.
   - It commits `chore: park #<NNN> at <stop>` locally (no push; the branch ref lives in the shared repo).
   - It emits `coordinator action=park`, runs `git switch --detach` to free the branch, and ends.
   
   **Once a PR is open, there are no park commits.** The pending decision is derived from what review-loop and merge-gate already commit:
   - The ledger's last line `action: escalated:<reason>` means `parked(escalation)`.
   - The latest `## Gate verdict` FAIL or NEEDS_FOLLOWUP means `parked(gate)`.
   - Stage GATE (phase PASS) or DONE, plus an open PR whose head subject starts with `chore: gate pass`, means `awaiting-merge`.
   - At the merge stop, the worker tries `authorize merge` and, failing that, ends.
   - After an escalation, the worker commits the ledger line that review-loop appended (`chore: park #<NNN> ledger`) **locally, never pushed**, so no CI or review runs. A gate FAIL or NEEDS_FOLLOWUP verdict line is committed the same way when merge-gate has not committed it.
   
   **Every worker exit ends with `git switch --detach`**, whether it parks, escalates, reaches the merge stop, or finishes. Reconcile reads only committed branch content.
   
   This keeps the gate-pass head intact (skills/feature-loop/SKILL.md:414) and triggers no extra CI or review.
4. **Surface.** `hs-coordinator reconcile` reads the plan from the branch with `git show`. It lists the stream as `parked`. The skill batches every parked ask into one AskUserQuestion.
5. **Answer.** The answer travels **in the next dispatch brief**. The coordinator writes no file, and `dispatch --answered` emits `coordinator action=resume`. The re-dispatched worker switches to the branch, records the answer in the Decision log, removes the Pending decision section, and resumes at the stop without redoing research. A merge answer of "yes" is carried out by a re-dispatched worker running step 52 (`--match-head-commit`).
6. **Fresh requests.** A concrete description becomes a number before dispatch, so no two workers race for the same NNN and the coordinator edits no file:
   - Under `create_issues` opt-out, always or ask, the coordinator runs `gh issue create` and dispatches the issue number. In park mode, the worker follows `feature-ingest`'s steps for a number with no spec, then continues at TRIAGE.
   - Under opt-in, `hs-coordinator reserve "<title>"` allocates max+1 across the default branch's spec and plan prefixes **and** the TSV. The worker gets `--number <NNN> "<description>"`.
   - Vague ideas go to `brainstorm` with the operator.

**Source of truth.** Stage, pending decision and PR all come from git and `gh`. The coordinator's own state is one TSV under `<git-common-dir>/hivesmith/coordinator/`: registered streams plus dispatch count. Reconcile is the only thing that corrects it, and it prints a `DRIFT:` line for each correction. When `gh` fails, reconcile says so and clears nothing.

**Liveness.** The TSV stores `dispatched_at`. A stream is `stalled` only once `stall_minutes` (default 30) have passed since the latest of: `dispatched_at`, the branch's last commit, and the newest mtime in its checked-out worktree. In addition, it must be in one of these states:
- checked out in a worktree with no process cwd inside it;
- or registered, not checked out, not parked, no PR, and not done.

A just-dispatched worker is therefore never stalled. When `lsof` cannot answer, the stream is `running?`. The lsof check misreads a live subagent with no shell open as dead, so the time bound is the real guard.

**Dead claim.** A worker that dies before detaching leaves its branch checked out in its own worktree. `hs-coordinator reclaim <NNN>` runs `git -C <wt> switch --detach` only if the stream is stalled, the tree is clean, and no process is live there. That moves no ref and deletes nothing. A dirty tree becomes an operator decision (`parked(dead-claim)`). Removing worktrees or branches is always `branch-sweep`'s job (accepted git-safety records).

**Plan-time overlap.** Right after plan approval, and before `stage: IMPLEMENT`, the worker runs the read-only `hs-coordinator overlap <NNN>`. It compares this plan's file lists with every other registered stream's branch plan. In park mode, the worker first **commits the approved plan sections locally** (`chore: plan #<NNN>`), then runs `overlap`. Commit-then-check means two streams approved together each see the other's committed plan. If both hit, both park, which is safe. On a hit it parks with `stop: overlap`. This closes the gap where two pre-PLAN streams are both auto-approved.

**Merge history.** A merged or closed stream's TSV row becomes `merged` (or `closed`), with `merged_at` and `via=record|operator`. `via=record` is detected from the `Auto-merged under docs/decisions/` PR comment that step 51 writes. Status lists merges from the last 7 days, and `unregister` drops older rows.

**Park mode in the pipeline.** `feature-loop --park` replaces every operator prompt with a park:
- plan stop, after `authorize plan` escalates;
- merge stop, after `authorize merge` escalates;
- `review-loop` escalation, second gate FAIL, and NEEDS_FOLLOWUP;
- a check failing twice.

Clarifying rounds 1Q/3Q record assumptions only; the operator sees them at the plan stop. Under the `ask` issue policy, the worker behaves as under `opt-out`. Vague descriptions never reach a worker: the coordinator routes them to `brainstorm` with the operator.

`autofix` gains a non-interactive mode (operator decision): safe fixes apply without asking, and risky items return as `escalate_reason`. `review-loop` already maps that to an escalation, and the escalation parks.

The only autonomy is the existing `hs-decision authorize` (accepted record `records-stand-in-...`). There is no second "safe and clear" test.

**Soft self-edit guard (operator decision, Claude-only).** `hs-coordinator begin` records `$CLAUDE_CODE_SESSION_ID` as the coordinator session. A user-level PreToolUse and SessionStart hook does the rest:
- **PreToolUse:** on Edit, Write, MultiEdit, NotebookEdit, or a file-writing Bash call, it fires only when `session_id` matches the coordinator and **no `agent_id`** is present. Workers share the session id but carry an `agent_id`. It **allows** the call, injects a warning as `additionalContext`, and emits `coordinator action=self_edit`.
- **SessionStart:** on `compact` or `resume` in the coordinator session, it prints `reconcile`, so state survives compaction.

The hook is installed by `hs-coordinator hook install` (with `--status` and `--uninstall`), in the same shape as `scripts/telemetry/install-hooks.sh`. The skill never installs it silently; it tells the operator when it is missing.

**Why not the obvious alternatives:**
- A coordinator-owned worktree per stream is impossible: spike 1 showed that isolated agents cannot enter it.
- A shared park file in the common dir is impossible: spike 2 showed the write is blocked.
- An HTML board breaks the spec's no-GUI non-goal.
- A second autonomy predicate contradicts the accepted record.

### Files to change

1. `skills/feature-loop/SKILL.md`
   - Add a **Park mode** section next to "The two stops": the `--park` flag, the park write order, resume-with-answer, and the list of replaced prompts.
   - Phase 0: a PLAN stage with an answer in the brief jumps to step 34 (approve) or re-drafts from the parked draft (revise), skipping research.
   - Step 33: park instead of presenting.
   - Step 51: park instead of asking. `authorize merge` is still tried first.
   - Phase 1: the refusal and the `ask` policy.
   - Phase 1Q/3Q: assumptions only.
   - Stall table: park instead of stop.
   - Step 38: switch to the branch when it already exists.
   - Step 34: run `hs-coordinator overlap <NNN>` before the stage write when parked.
   - Phase 0: a number with no spec, in park mode, follows `feature-ingest`.
   - Phase 1: `--number <NNN>` uses the reserved number. It skips step 7's allocation and keeps step 8's duplicate check.
   - The resolved prefix is read from `./.hivesmith.toml`, then `~/.hivesmith.toml`.
   - Park and resume emit the `coordinator` metric.
2. `skills/autofix/SKILL.md`: a **non-interactive mode**. Steps 6, 9 and the caller-break ask (~:244) do not prompt. Safe fixes are applied; risky items are returned as deferred with `escalate_reason`.
3. `skills/review-loop/SKILL.md`: pass non-interactive to the autofix worker when the run is parked (:132). State that a risky deferral escalates.
4. `skills/merge-gate/SKILL.md`: in park mode, NEEDS_FOLLOWUP (:157) and missing criteria (:45, :190) hold at GATE and return a parkable reason instead of asking.
5. `skills/changelog-update/SKILL.md:21`: in park mode, take the best-guess type and log it instead of asking.
6. `scripts/metrics/emit.sh`
   - New event `coordinator`, required `{action}`, optional `{feature, reason, count}`.
   - `ENUM` for `action`: dispatch, park, resume, stall, drift, cap_reached, overlap_blocked, self_edit.
   - `count` is in `INT`.
7. `scripts/metrics/emit-test.sh`: accept and reject cases for `coordinator`.
8. `install.sh`
   - Link `scripts/coordinator/coord.sh` as `~/.hivesmith/bin/hs-coordinator` (`brain_links` :1080-1099).
   - Add it to the uninstall list (:757).
   - The new skill and agents are picked up automatically.
9. `scripts/upgrade/preamble.md`: add `coordinator` to the `entry-skills` line, then run `scripts/upgrade/sync-preamble.sh`.
10. `AGENTS.md`
    - Workflow paragraph: `/coordinator`, park mode.
    - Shellcheck list: both new scripts.
    - Script-suites loop: the new test.
    - A test bullet.
11. `.github/workflows/ci.yml`: shellcheck `additional_files` and the script-suites loop.
12. `tests/skill-portability-test.sh`: contract lines.
    - The coordinator skill names the hook as Claude-only.
    - The skill has a host fallback for dispatch.
    - feature-loop names `--park`.
    - The skill has no hardcoded `/hs-`.
13. `README.md`: a skills-table row and one "what you get" bullet.
14. `templates/AGENTS.hivesmith.md:20-25`: a `/coordinator` bullet that names the `[coordinator] max_in_flight` and `stall_minutes` keys.
15. `.hivesmith/config.toml`: a commented `[coordinator]` section with the defaults (2, 30).
16. `AGENTS.md:61`: add `coordinator` (and `/coordinator`) to the "Skills that emit" list.

### New files

- `skills/coordinator/SKILL.md`: the thin procedure.
  1. On start: `begin`, `reconcile`, `board`.
  2. Waiting on you first: parked asks and `awaiting-merge` streams, batched.
  3. `ready`: active specs on the default branch, by priority.
  4. Dispatch up to the cap with a fixed worker brief.
  5. When a worker reports, run reconcile (never trust the report).
  6. Routing table: review a PR goes to `review-pr`, a PR queue to `pr-queue`, cleanup to `branch-sweep`, a vague idea to `brainstorm` (asked in this thread), release is operator-only.
  7. Rules: never merge, release or destroy without an answer, except a worker's `authorize` exit 0. Never accept records. File discovered problems as issues.
  8. Host fallbacks: no agent tool means run one stream inline, and say so. No hooks means print "self-edit rule unenforced".
- `scripts/coordinator/coord.sh` (bash 3.2, `RESULT:` lines). Subcommands:
  - `begin`
  - `ready`
  - `dispatch <NNN> [--answered]`: checks claim, cap, overlap and done; registers.
  - `overlap <NNN>`: read-only.
  - `reclaim <NNN>`
  - `reserve "<title>"`
  - `reconcile [--json]`
  - `board`: writes `<common>/hivesmith/coordinator/board.md`.
  - `unregister <NNN>`: only for merged or closed streams older than 7 days.
  - `hook install|--status|uninstall`
  - Reads `[coordinator] max_in_flight` / `stall_minutes` from the default branch's `.hivesmith/config.toml`, with the branch-sweep reader pattern.
  - Emits the `coordinator` metric for dispatch, stall, drift, cap_reached and overlap_blocked.
- `scripts/coordinator/hook.sh`: PreToolUse and SessionStart handler.
  - Fails open: always exit 0, never blocks.
  - Silent unless the marker matches and no `agent_id` is present.
  - A cheap global flag, `~/.hivesmith/coordinator-active`, is checked first, so unrelated sessions pay no `git` call.
  - Bash write detection is a heuristic (`>`, `>>`, `tee`, `sed -i`, `cp`, `mv`, `rm`, `git commit`), marked `ponytail:` with its ceiling.
- `scripts/coordinator/test/run-all.sh`: a hermetic fixture.
  - Bare origin, a clone, and stub `gh`, copied from the branch-sweep `setup()` pattern.
  - A stub `hs-metric` on PATH records calls.
- `.changesets/098-coordinator.md`: user-visible minor.

### Tests

`scripts/coordinator/test/run-all.sh`:
- `test_reconcile_reads_stage_from_branch`: a registered stream's stage comes from the spec on `feature/<NNN>-*`, not from the default branch.
- `test_reconcile_parked_stream_lists_pending_decision`: a plan on the branch with `## Pending decision` prints as `parked` with `stop` and `ask`.
- `test_reconcile_dead_worker_is_stalled`
  - Registered, not checked out, no PR, not parked, and older than `stall_minutes`, gives `stalled` plus a `coordinator action=stall` metric.
  - A checked-out branch with no live cwd and old mtime is also stalled.
  - A failing `lsof` stub gives `running?`.
- `test_reconcile_just_dispatched_not_stalled`: `dispatched_at` set to now, not checked out, gives `dispatched`, never `stalled`, and no metric.
- `test_reconcile_pr_stage_states_from_ledger_and_verdict`
  - The ledger's last line `escalated:` gives `parked(escalation)`, read from committed branch content only; an uncommitted ledger line is invisible.
  - A gate FAIL with recent branch activity gives `running`, not `parked(gate)`, which leaves room for the one-retry rule.
  - A gate FAIL gives `parked(gate)`.
  - DONE plus an open PR with a `chore: gate pass` head gives `awaiting-merge`.
  - DONE plus a head that is not the gate-pass commit is not `awaiting-merge`.
- `test_reclaim_detaches_clean_dead_worktree`: the branch is checked out in a clean dead worktree. `reclaim` detaches it, the ref sha is unchanged, and the next `dispatch` succeeds. With a dirty tree it gives `RESULT: FAIL reason=dirty` and leaves the tree untouched.
- `test_overlap_readonly_hit_and_miss`: `overlap` names the shared path and exits 1, exits 0 on disjoint plans, and the TSV is byte-identical either way.
- `test_overlap_ignores_uncommitted_plan`: the other stream's plan exists only uncommitted in its worktree, so `overlap` passes. This pins why the worker must commit before checking.
- `test_reserve_avoids_collision`: two `reserve` calls in a row return distinct numbers above both the default branch's max and the TSV's.
- `test_status_lists_auto_merge`: a stub PR in state MERGED with an `Auto-merged under docs/decisions/` comment gives `merged via=record` in `reconcile` and in `board.md`.
- `test_reconcile_merged_pr_marked`: a stub PR in state MERGED gives `DRIFT: merged <NNN>`, and the row becomes `merged via=operator`. `unregister` drops only rows older than 7 days.
- `test_reconcile_adopts_unregistered_feature_pr`: an open PR on `feature/<NNN>-*` that the TSV does not know gives `DRIFT: adopted`.
- `test_reconcile_gh_failure_clears_nothing`: with `GH_STUB_AUTH=1`, the TSV is byte-identical afterwards and the output says `gh: offline`.
- `test_dispatch_refuses_over_cap`: with `max_in_flight=1` and one running stream, the second dispatch gives `RESULT: FAIL reason=cap-reached` and a metric `cap_reached`.
- `test_dispatch_refuses_overlapping_plan_files`: two branches whose plans list a common path under `### Files to change` give `reason=overlap` with the path named.
- `test_dispatch_refuses_finished_stream`: a spec at `DONE` with PR MERGED gives `reason=finished`.
- `test_dispatch_parked_needs_answer`: a parked stream without `--answered` gives `reason=parked`. With it, the result is a pass plus a `resume` metric.
- `test_dispatch_refuses_claimed_branch`: a branch checked out in a live worktree that is not registered gives `reason=claimed`.
- `test_board_shared_and_untracked`: `board` run from two worktrees writes the same path with identical content, and `git status --porcelain` is empty in both.
- `test_ready_orders_by_priority`: P1 before P2, then by number, and DONE is skipped.
- `test_hook_self_edit_warns_and_records`: marker set, Write input with no `agent_id` gives `additionalContext`, exit 0, and metric `self_edit`.
- `test_hook_silent_without_marker_or_for_subagent`: no marker, or with an `agent_id`, gives no output and no metric.
- `test_hook_bash_readonly_is_silent`: `git status` / `cat` give no warning; `echo x > f` warns.
- `test_hook_install_idempotent_status_uninstall`: a scratch `--settings` file; double install gives one entry; `--status` and `--uninstall` restore it.

`scripts/metrics/emit-test.sh`:
- `test_coordinator_event_valid`
- `test_coordinator_bad_action_rejected`
- `test_coordinator_missing_action_rejected`

`tests/skill-portability-test.sh`: new `has` and `lacks` lines (Files to change, item 12). These include that the coordinator's worker brief says to read and follow the installed `feature-loop/SKILL.md`, not invoke it, and that feature-loop names `--number`.

## Verification

```bash
bash scripts/coordinator/test/run-all.sh
bash scripts/metrics/emit-test.sh
bash tests/skill-portability-test.sh
scripts/upgrade/sync-preamble.sh --check
shellcheck scripts/coordinator/coord.sh scripts/coordinator/hook.sh scripts/coordinator/test/run-all.sh   # plus the full AGENTS.md list
for s in <AGENTS.md script-suites list incl. scripts/coordinator/test/run-all.sh>; do bash "$s" || echo "FAILED $s"; done
bash scripts/decisions/decision.sh lint && bash scripts/decisions/decision.sh check
( HOME=$(mktemp -d) && mkdir -p "$HOME/.claude" && ./install.sh --prefix hs- --dry-run | grep -q hs-coordinator )
( HOME=$(mktemp -d) && mkdir -p "$HOME/.claude" && ./install.sh --prefix hs- && test -f .rendered/hs-/skills/hs-coordinator/SKILL.md && test -L "$HOME/.hivesmith/bin/hs-coordinator" )
! grep -nE '(^|[^a-z/.-])/hs-[a-z]' skills/coordinator/SKILL.md     # GP5: no hardcoded prefixed slash commands
test -f .changesets/098-coordinator.md
```

Each test is written to fail first: `run-all.sh` exits non-zero when `coord.sh` is missing, and the emit-test reject cases fail while the schema lacks `coordinator`.

**Manual live check (P1 E2E, recorded in Progress):** in a scratch repo with hivesmith installed, start the coordinator and ask for two concrete S features.
- Expect two `feature/*` branches and two PRs, or a parked plan per feature.
- No `self_edit` metric rows.
- Kill the session, restart, and the opening message lists both streams with stage and pending decisions.

**Manual autonomy check (P1 "covered vs uncovered"):**
1. In the same scratch repo, accept a fixture record with `authorizes: plan` and `plan_paths: docs/**` on origin's default branch.
2. File two S issues: one touching only `docs/`, one touching `src/`.
3. Expect the docs issue to reach PR-open with an `auto_approved stop=plan` metric and no operator prompt. Expect the src issue to show `parked(plan)` with the `escalate:` line.

The gate cannot replay either check mechanically. The Progress entry carries the transcript excerpts and the metric rows as evidence.

## Risks

- **Worker death on session exit** is undocumented. It is handled by stall detection and re-dispatch from branch state; nothing relies on survival.
- **Expected self-edit exception:** routing a vague idea to `brainstorm` in the coordinator thread lets brainstorm, then feature-new, write the spec there. The operator is present, and the `self_edit` metrics from that step are expected. The skill says so.
- **Nesting depth:** worker (1), then review-loop's iteration agent (2), then review-pr's dimension agents (3) reaches the host's 3-level limit. review-loop and review-pr already have inline fallbacks, so a depth refusal degrades to inline review.
- **Reading the TSV from an isolated worker:** spike 2's block was a compound git command string, not a read. If plain reads of the common dir are also refused, `overlap` gives `RESULT: FAIL reason=unreadable`, and the worker parks with `stop: overlap` (safe, noisy). This is verified in the first manual run.
- **The FETCH_HEAD race:** concurrent workers calling `hs-decision authorize` can trip `fetch_base`'s FETCH_HEAD check (`scripts/decisions/decision.sh:536-557`) and escalate spuriously. An escalation is safe (it parks), but noisy. Mitigation: the worker retries `authorize` once on a `base moved` escalate. It is not fixed in decision.sh, which is out of scope for this PR.
- **Uncommitted worker progress** between park points is lost if the worker dies. Resuming from the last committed stage redoes at most one phase.
- **WIP commits** (`chore: park ...`) land in the PR's history. They are squash-merged, so they never reach main's history.
- **Overlap** is checked twice: at dispatch, against committed plans, and at plan approval, by commit-then-check. Pre-PLAN streams edit only their own spec and plan files.
- **The heuristic Bash write detection** misses some writes. Acceptable under the soft guard; the metric is a drift signal, not a proof.
- **Ruled out:** headless `claude -p` workers (operator choice), coordinator-owned worktrees (spike 1), a shared park file (spike 2), an HTML board (non-goal), and agent teams (non-goal).

## Second opinion

Independent reviewer (Plan agent), 2 rounds.

- **Round 1:** revise, confidence 7, 11 must-fix. All applied. The main ones:
  - The worker reads and follows the installed feature-loop SKILL.md (`disable-model-invocation`).
  - Merge-stop parking no longer commits on top of the gate-pass head.
  - A `dispatched_at` time bound stops a fresh worker being marked stalled.
  - `reclaim` recovers a dead claim; plan-time overlap check; numbers reserved for fresh requests; merge history; fixes to the vacuous checks.
- **Round 2:** revise, confidence 7. 8 of the 11 confirmed resolved. Three partial fixes are now addressed, without a third review round (the pipeline caps at two):
  - Commit the escalation ledger line locally, never pushed.
  - Commit the plan before the overlap check.
  - feature-loop gains `--number`.
- Nice-to-haves taken: the subcommand is renamed to `unregister`; local-scope prefix; a just-failed gate shows as `running`; a global hook flag for speed.
- `hs-decision authorize plan` escalated: no accepted record on origin/main authorizes plan.

Disposition: presented to the operator via plan-html and approved on the first pass (2026-12-08).

## Decision log

<Append-only.>

- **2026-12-08**: The spec was updated before research. It folds in the critique of lucas-game-studios `/orchestrate`: park-at-stop, one source of truth, a reconcile script, a fan-out cap, metrics, and mechanical test witnesses. It also resolves open questions 1 and 3. Why: the operator asked to "update the spec if needed".
- **2026-12-08**: Workers are host subagents (background, worktree isolation), not headless `claude -p` processes. Why: operator choice (3Q). Worker death on session exit is handled by reconcile marking the stream stalled and re-dispatch resuming from the spec stage.
- **2026-12-08**: "Coordinator never edits" is soft. A hook warns and records a metric; it never blocks. Why: operator choice (3Q, "shouldn't but don't block"). The spec's enforcement bullet and criterion were rewritten to match.
- **2026-12-08**: In park mode, autofix applies the fixes it classifies as safe without asking and parks the risky ones. Why: operator choice (3Q).
- **2026-12-08**: Two spikes shaped the worker model.
  - Spike 1: an isolated subagent cannot `EnterWorktree` into, or Write, a sibling worktree.
  - Spike 2: it can `git switch` to an existing branch, commit, and detach. It cannot write the git common dir through a compound git command, and it shares the parent's `CLAUDE_CODE_SESSION_ID`.
  
  So the feature branch is the stream's durable state, and the hook tells workers apart by `agent_id`.
- **2026-12-08**: Assumptions (not contradicted):
  - The skill is named `coordinator`.
  - A worker runs the whole feature-loop as its own main thread, so "Implementation is never delegated" is not violated.
  - Worktree and branch cleanup is delegated to `branch-sweep`, never done by the coordinator.
  - Autonomy tests use a fixture record with `authorizes: plan`.

- **2026-12-08**: The plan was approved via plan-html on the first pass. `hs-decision authorize plan` escalated (no record authorizes plan).
- **2026-12-08**: Proposed records:
  - `every-operator-prompt-in-a-pipeline-skill-has-a-pa`
  - `a-coordinator-stream-keeps-its-durable-state-on-it`
  - `the-coordinator-self-edit-rule-warns-and-measures`

- **2026-12-08**: Implementation deviations from the approved plan:
  - **The self-edit hook runs on PostToolUse, not PreToolUse.** PostToolUse's `additionalContext` is the documented way to put a warning in front of the model, and a hook that never blocks loses nothing by firing after the call. It still never denies.
  - **The worker finds feature-loop's SKILL.md as a sibling of the installed coordinator skill** (`<dir>/<prefix>feature-loop/`), not by reading `.hivesmith.toml`. The installed layout is the ground truth for the prefix, whatever the scope.
  - **Skill text names the helper as "`hs-coordinator` in `~/.hivesmith/bin`".** The literal `bin/hs-coordinator` matches the golden-principle-5 `/hs-<skill>` check, because the skill is named `coordinator`.
- 2026-12-10 operator correction during E2E: "I don't want to have to run cli commands to accept adr records". Decided: accept in chat. A proposing skill with a live operator asks Accept / Leave proposed per record and runs `hs-decision accept` on Accept; park-mode workers never accept; the coordinator offers worker-proposed records and carries `accept <slug>` in the next brief. Fits accepted record `only-the-operator-accepts-or-supersedes-decision-r` (explicit request in the current session), so no supersede.

## Progress

<Append-only. One entry per meaningful state change.>

- **2026-12-08**: Implemented on `feature/98-add-a-coordinator-session-that-delegates-repo-main`.
  - `scripts/coordinator/coord.sh` and `hook.sh`, with 26 fixture tests.
  - The `coordinator` metric event.
  - The `coordinator` skill.
  - Park mode in feature-loop, plus the matching review-loop, autofix, merge-gate and changelog-update changes.
  - Installer, CI, AGENTS.md, README, template and config wiring.

- **2026-12-10**: Gate NEEDS_FOLLOWUP. These P1 criteria need a live run: two features to PR, merge only under a record, covered vs uncovered autonomy, kill and restart, worker park and resume, routing. The operator chose to run the end-to-end checks before merging.
- 2026-12-10 live E2E in private scratch repo `lucascaro/hivesmith-coordinator-e2e` (issues #1 count -w, #2 upper --lower, #3 greet --name; record `upper-sh-changes-may-skip-the-plan-stop` authorizes plan for upper.sh paths only, accepted in chat as f14e0d9). Headless coordinator via `claude -p "/hs-coordinator ..." --permission-mode auto`:
  - Run 1 (session c0cfb9c8): dispatched 001 and 002, `cap_reached` held 003 at max_in_flight 2, then dispatched it when a slot freed. All three parked at `plan`. 001 and 003 escalated from `authorize plan` (`first miss: bin/count.sh` / `bin/greet.sh`). 002 parked without its round-2 verdict: the worker resumed its reviewer with SendMessage, which does not wait. Fixed in feature-loop step 32.
  - Run 2 (session 66e99f8b, a fresh session = kill/restart): the opening reconcile listed all three parked streams with their pending decisions. 001 and 003 resumed on `approve` without re-running research (`plan_approved via=chat`, then IMPLEMENT). They opened PR #4 and PR #5, and review-loop APPROVE stop, gate PASS and CI green followed. `authorize merge` escalated (`no accepted record on origin/main authorizes merge`). Nothing merged. Found: worker metrics used the worktree name as `project`; `session_id` was null; `begin` missed a hook in project settings. All fixed in 76f9319.
  - Run 3 (session fe9670ea): 002 revised, then second opinion approve 8, then `authorize plan` exit 0 (`plan_approved via=record`, `auto_approved stop=plan record=upper-sh-changes-may-skip-the-plan-stop`). It opened PR #6; review APPROVE, gate PASS, and the merge escalated. "review PR #4" routed to review-pr and returned a verdict without posting. Metrics now carry `project=hivesmith-coordinator-e2e` and the session id.
  - Not exercised live: an actual merge under an `authorizes: merge` record (covered by `hs-decision` tests and the refusal seen here); a `self_edit` row (the coordinators made no edits; covered by the hook tests).

## Open questions

<Anything that needs human judgment before this plan can land. Empty when complete.>

## PR convergence ledger

<Append-only. One entry per `/review-loop` iteration so a fresh harness run can pick up where the previous one left off without rereading PR comments. Keep entries one line each.>

- **<date> iter <N>** — verdict: <APPROVE|COMMENT|REQUEST_CHANGES>; mergeable: <MERGEABLE|CONFLICTING|UNKNOWN>; findings_hash: <hex|empty>; threads_open: <n>; action: <stop|autofix+push|autofix+push (conflict)|escalated:<reason>>; head_sha: <short-sha>.
- **2026-12-09 iter 1** — verdict: COMMENT; mergeable: MERGEABLE; findings_hash: b7e28c9261866b99bbef1b14b7a37507b016ccb252ef2591c253765ca940418f; threads_open: 0; action: escalated:ci-check-failed; head_sha: 64c4320.
- **2026-12-09 iter 2** — verdict: COMMENT; mergeable: MERGEABLE; findings_hash: 2d44f2ebe4c382f1ebc2db55518799d1601e08562e1680eab6ecb64fb8cc5673; threads_open: 0; action: escalated:risky-fix-needs-human-decision; head_sha: a548ee5.
- **2026-12-09 iter 3** — verdict: COMMENT; mergeable: MERGEABLE; findings_hash: 04a357dfcc449ae1060c9c123c4c74592007327e4bc870d7e89ff06f4304a049; threads_open: 0; action: escalated:risky-fix-needs-human-decision; head_sha: f18cc7b.
- **2026-12-09 iter 4** — verdict: COMMENT; mergeable: MERGEABLE; findings_hash: a9ae8b3daa4021cb6a260246ca127f70a6cca6ae1653fc06896c87c8016c6f9d; threads_open: 0; action: escalated:risky-fix-needs-human-decision; head_sha: 40aafeb.
- **2026-12-09 iter 5** — verdict: COMMENT; mergeable: MERGEABLE; findings_hash: 2cb6d93f648af45e4a5f0a38259bf6ddeb536abd6dbb4a11876bd5e6b01c5866; threads_open: 0; action: escalated:max-iterations; head_sha: 3c12d71.
- **2026-12-10 iter 6** (run 2, iter 1) — verdict: APPROVE; mergeable: MERGEABLE; findings_hash: empty; threads_open: 0; action: stop; head_sha: c46c1d3.
- **2026-12-10 iter 7** (run 2, iter 2) — verdict: APPROVE; mergeable: MERGEABLE; findings_hash: empty; threads_open: 0; action: stop; head_sha: a9739df.
- **2026-12-10 iter 8** (run 3, iter 1) — verdict: COMMENT; mergeable: MERGEABLE; findings_hash: eb97b92f1e80c573dea4de1e9b7669c7c8f65e12ad10549efef25fa1fb14d1a9; threads_open: 0; action: autofix+push; head_sha: 73fef89.
- **2026-12-10 iter 9** (run 3, iter 2) — verdict: APPROVE; mergeable: MERGEABLE; findings_hash: empty; threads_open: 0; action: stop; head_sha: c144ed1.

## Gate verdict

<Filled by `/merge-gate` before the PR merges. Append-only; one entry per gate run. Stage advances to DONE only when the latest entry is PASS *and* the plan declares no non-final `Phase:` — a `Phase: N of M` with `N < M` records a per-phase PASS and holds the spec at GATE.>

- **<date>** — verdict: <PASS|FAIL|NEEDS_FOLLOWUP>; phase: <N/M or —>; checks: <bullet summary>; followups: <issue numbers or "none">; one-line: <summary>.
- **2026-12-10** — verdict: NEEDS_FOLLOWUP; phase: 1/3; checks: 5 passed / 0 failed / 7 followups / 3 deferred; followups: none; one-line: tests and docs check out; the P1 criteria that need a live coordinator run are unproven. The operator chose to run the live checks before merging.
  - 2026-12-10 dimensions:
    - acceptance — NEEDS_FOLLOWUP — pass: board, hook, reconcile fixture, cap and overlap, metrics. Follow-up (a live run is needed): two features to PR, merge only under a record, covered vs uncovered autonomy, kill and restart, worker park and resume, routing. "All phases" closes on green CI. P2 and P3 are deferred to later phases.
    - non-goals — PASS
    - doc accuracy — PASS — regression_of not needed (type: added)
    - decision records — PASS — check: 0 rule(s) ok; lint 9 ok; 3 proposed, none accepted; no conflicts with the 6 relevant records
  - 2026-12-10 proposed records: none — verdict set no direction
- **2026-12-10** — verdict: PASS; phase: 1/3; checks: 11 passed / 0 failed / 0 followups / 3 deferred; followups: none; one-line: the live E2E in a private scratch repo proved every P1 criterion the earlier gate left open (see Progress); P2 and P3 are deferred to phases 2 and 3.
  - 2026-12-10 dimensions:
    - acceptance — PASS:
      - two features to PR in separate worktrees, with 0 Edit/Write or file-writing Bash calls in the 3 coordinator transcripts (PR #4, #5, #6);
      - no merge without a record: `authorize merge` escalated three times and nothing merged;
      - covered vs uncovered: `auto_approved stop=plan` for 002, escalation for 001 and 003;
      - kill/restart: fresh sessions 66e99f8b and fe9670ea reconciled and re-dispatched nothing finished;
      - park/resume without research;
      - cap: `cap_reached` held 003;
      - metrics;
      - routing: review PR #4 went to review-pr;
      - board and hook: fixture tests;
      - all phases: CI green.
      DEFERRED (phase > 1): P2 jobs, P2 job status, P3 research.
    - non-goals — PASS
    - doc accuracy — PASS:
      - accept-in-chat is documented once (`docs/decisions/README.md` and its template) and every proposing skill points to it;
      - changesets 098-accept-in-chat (changed) and 098-metric-identity (fixed).
    - decision records — PASS — lint ok; check: 0 rule(s) ok. Accepting in chat fits `only-the-operator-accepts-or-supersedes-decision-r`, which requires an explicit request in the current session.
  - 2026-12-10 proposed records: none — verdict set no direction
