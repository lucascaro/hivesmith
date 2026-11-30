# Add a skill that safely cleans up finished worktrees and branches

- **Spec:** [docs/product-specs/105-add-a-skill-that-safely-cleans-up-finished-worktr.md](../../product-specs/105-add-a-skill-that-safely-cleans-up-finished-worktr.md)
- **Issue:** #105
- **Status:** completed
- **PR:** #106
- **Branch:** `feature/105-branch-sweep`
- **Phase:** —

<!--
Stage is **not** carried here. The spec's YAML frontmatter `stage:` is the
sole source of truth.
-->

## Summary

A new operator-invoked skill that sorts every worktree, local branch, remote branch, stale tracking ref and stash entry in the current repo into safe / ambiguous / keep. It recognises squash merges, removes the safe set after one confirmation, and never loses unrecoverable work.

## Research

### Relevant code

- **Skill layout.** A script lives next to SKILL.md in `skills/<name>/`. install.sh copies the directory as-is and rewrites only SKILL.md (install.sh:793-817). Skills are auto-discovered (install.sh:313-316, 689-692), so there's no registration list.
- **Script invocation.** `skills/graphify-init/SKILL.md:43-46` runs the script "from this skill's own directory (or by its absolute path)". That is the portable form. `skills/plan-html/SKILL.md:51-58` hardcodes the repo path, which is fragile.
- **Test harness to copy:**
  - `skills/graphify-init/test/run-all.sh`: throwaway repo plus linked worktree in a tempdir, `GIT_CONFIG_GLOBAL=/dev/null`, `run_test` dispatcher, `assert_eq`, exit 77 = skip, bash 3.2.
  - `scripts/decisions/decision-test.sh:330`: builds a bare origin (`git init --bare` + `symbolic-ref HEAD`) for remote and default-branch fixtures.
- **Registration touch points:**
  - `.github/workflows/ci.yml`: the shellcheck `additional_files` line and the `script-suites` loop.
  - AGENTS.md:79, the Lint line. It must match `find -name '*.sh'` (golden-principles.md #6, :80-88).
  - AGENTS.md:89, the Script-suites line, plus a bullet in AGENTS.md:77-92.
  - README.md skill table, around :40-72.
  - `scripts/upgrade/preamble.md` line 1, the entry-skills list. Then run `scripts/upgrade/sync-preamble.sh`, and update the README.md:208 list.
  - A changeset in `.changesets/`. Next id 102 (max+1); format as in `.changesets/078-pr-queue-inbound-triage.md`.
- **Prior art for PR and branch handling:**
  - pr-queue/SKILL.md:113: `gh pr list --json ...,headRefName,headRepositoryOwner,...`, the fork and bot signal.
  - pr-queue/SKILL.md:96-98: `git fetch --prune` first, and never `git stash`.
  - feature-loop/SKILL.md:413-422: `headRefOid` plus `--match-head-commit`.
- **Default branch:**
  - `fetch_base()` in `scripts/decisions/decision.sh:532-555` uses `git ls-remote --symref origin HEAD`. It is authoritative but needs the network.
  - `templates/scripts/check-changeset.sh:52-58` falls back through symbolic-ref origin/HEAD → origin/main → main → origin/master → master. It works offline.
- **No prior art** for `refs/pull`, `branch -d/-D`, `push --delete`, `lsof`, live-session detection, or a `gh` offline fallback. namecheck.sh:136 runs `gh auth status`, but it exits when that fails instead of falling back.

### External facts (verified read-only on this repo, git 2.55, Apple Git 2.54)

- **Merged-PR signal.** `gh pr list --state all --head <b> --json number,state,headRefOid,isCrossRepository,headRepositoryOwner`:
  - `headRefOid` is the PR head's last remote SHA. It matched the local tip for PR #68.
  - One head name can have several PRs, so require that none is OPEN.
  - `--head` takes no `owner:` prefix, so filter forks with `isCrossRepository`.
  - The default limit is 30, so raise it.
- **`refs/pull/N/head`** survives head-branch deletion (PR #1) and exists for closed-unmerged PRs (PR #96). Check it with `gh api repos/{o}/{r}/git/ref/pull/N/head -q .object.sha`, which returns 404 when missing. Recover with `git fetch origin pull/N/head:<b>`. Retention after the fork is deleted is undocumented.
- **Offline "content already in main":**
  - `git cherry <default> <tmp>` with `tmp = commit-tree <b>^{tree} -p merge-base`, the git-delete-squashed trick. This is the correct check.
  - `git merge-tree --write-tree` (git ≥2.38) gave false negatives on 2 of 4 merged branches here, because main edited the same lines after the merge.
  - Both checks write objects. Use `GIT_OBJECT_DIRECTORY` with a scratch alternate so the repo isn't touched.
- **Pitfall, measured.** `git rev-list b --not --remotes` reports 2-20 "unpushed" commits for already-squash-merged branches. Unpushed status needs the squash checks too.
- **`git worktree remove`:**
  - It refuses a worktree with modified tracked files or untracked files unless given `--force`.
  - A locked worktree needs `--force` twice.
  - The main worktree can't be removed.
  - Ignored files such as `node_modules` are deleted along with the directory. This is from reading git's source, not the docs.
  - Porcelain exposes `locked [reason]` and `prunable`.
- **Live processes:**
  - `lsof -a -d cwd -Fpn` lists every process's cwd in about 0.3s; filter by worktree path prefix. On Linux, `/proc/*/cwd` does the same.
  - Claude Code worktrees, under `.claude/worktrees/` with branch `worktree-<name>`, have no lock or pid marker, so the process cwd is the only signal.
- **Remote delete:**
  - `git push origin --delete <b>` is equivalent to `gh api -X DELETE .../git/refs/heads/<b>`, which returns 422 for the default branch.
  - Protected branches error out.
- **Housekeeping:**
  - `git fetch --prune` drops stale tracking refs.
  - `git worktree prune` removes admin dirs whose worktree is missing.
  - `git gc --auto` costs nothing below its thresholds. A plain `git gc` repacks everything.

### Constraints / dependencies

- Bash 3.2 compatible. `set -euo pipefail`. Read `gh --json` once into variables (golden-principles #2, #3). Avoid `| head` under pipefail.
- Hive (another project) keeps state keyed by worktree path. Removing a Hive worktree from outside Hive may leave its registry entry stale; see the brain lesson below.

### Conventions card

- **Lint:** the `shellcheck ...` list in AGENTS.md (mirrors the ci.yml shellcheck job). Every new `.sh` is added to both.
- **Script suites:** the `for s in ...; do bash "$s" || echo "FAILED $s"; done` loop in AGENTS.md, then `bash scripts/decisions/decision.sh lint && bash scripts/decisions/decision.sh check`.
- **Skill portability:** `bash tests/skill-portability-test.sh`; `scripts/upgrade/sync-preamble.sh --check`.
- **Install smoke and render:** `HOME=$(mktemp -d) && mkdir -p "$HOME/.claude" && ./install.sh --prefix hs- --dry-run`, then render correctness with no hardcoded `/hs-` references (golden-principles #5).
- **Changelog:** `awk '/^## \[Unreleased\]/{f=1;next} f&&/^## \[/{exit} f' CHANGELOG.md | grep -q .`, with a changeset in `.changesets/`.
- **Conventions:**
  - A test harness builds a temp repo per test with `GIT_CONFIG_GLOBAL=/dev/null`.
  - Skill frontmatter: `name`, `description`, `argument-hint`, `allowed-tools`. `disable-model-invocation` is only for `feature-*` skills.
  - The script is invoked from the skill's own directory.

### Prior lessons

- Brain hits come from another project (Hive, cb1478):
  - A failed `git worktree add -b` still creates the branch, so branches without worktrees are a separate residue from worktree dirs and admin entries.
  - A cleanup must cover every path that deletes the resource. Test the common path and the deliberately kept case, and check that each test fails when the fix is removed.
- Decision records: none accepted. Two proposed in the brainstorm and relevant here: `20261129-skills-never-drop-git-stash-entries`, `20261129-branch-or-worktree-age-alone-never-makes-it-safe-t`.

## Approach

A new operator-invoked skill, `branch-sweep`, made of a thin SKILL.md and one deterministic bash script, `sweep.sh`. All classification and deletion live in the script, so the safety criteria (no work lost, idempotent, stashes untouched, live sessions kept) can be tested with fixture repos. An LLM reading prose rules would be neither repeatable nor testable. That alternative was rejected because a skill that deletes things needs to give the same answer on every run.

**`sweep.sh scan [--offline]`**
1. **Refresh remote state first.** When online, run `git fetch origin` without `--prune`. That keeps the remote shas current and deletes nothing. Stale tracking refs (found with `git remote prune origin --dry-run`) are classified like any other item. Offline, nothing is fetched and the report carries a banner.
2. **Classify** every item. The plan is written to `$(git rev-parse --git-common-dir)/branch-sweep/plan.tsv` with the columns `id kind bucket reason tip note detail`. `note` carries `spec-done`, which keeps "one line per reason" literal.
3. **Print the short report:**
   - safe items as one line per reason, with counts;
   - ambiguous items one per line, each with what would be lost;
   - keep items one per line, each with its reason;
   - stashes, report only;
   - the offline banner, and a truncation warning when the PR list hits its limit.

Scan never deletes a ref, a worktree or a stash. Its only writes are `plan.tsv`, the non-pruning fetch, and scratch objects in a temp `GIT_OBJECT_DIRECTORY`.

**`sweep.sh show <reason>`**
- Prints the safe items for one reason. This is the "detail on request".

**`sweep.sh apply [--approve <id,...>]`**
- **Re-scans.** It acts only on items whose bucket, tip and detail (the dirty and ignored-file lists included) are unchanged since the plan was written (TOCTOU guard). A non-regenerable ignored file created after the scan therefore blocks the item. That covers every safe item, plus the ambiguous items named in `--approve`.
- **Applies each item on its own.** The deletion loop does not run under `set -e`: failures are collected and reported, and the run exits 1 if any item failed. A failure never aborts the rest of the batch.
- **Order:**
  1. `git worktree remove <path>`, adding `--force` only for an approved ambiguous dirty worktree.
  2. `git update-ref -d refs/heads/<b> <scanned_tip>`, an atomic compare-and-delete. It is skipped when the branch's worktree removal failed, and refused when `git worktree list --porcelain` still shows the branch checked out anywhere.
  3. Online only: `git push --force-with-lease=refs/heads/<b>:<scanned_sha> origin :refs/heads/<b>`, a compare-and-swap delete. If someone pushed since the scan, the lease fails and the push is refused. Approved stale tracking refs are removed with `git update-ref -d refs/remotes/origin/<b> <sha>`.
  4. Housekeeping: `git gc --auto` with `gc.worktreePruneExpire=never`. There is no blanket `git worktree prune` and no blanket `fetch --prune`: only confirmed prunable entries and tracking refs are removed.
- **Never** runs any `git stash` command.

**Rules.** Each item goes through these in order and the first match wins.

*A worktree and the branch checked out in it share one bucket.*
- Classify the working-tree state first, then the commits.
- If the worktree is keep or ambiguous, its branch is not offered on its own.
- If the worktree is safe, it is removed together with its branch.
- A branch that is checked out in any kept worktree is keep.

*Keep (never offered):*
- the default branch;
- the main worktree and the current worktree;
- **a live process in the worktree:**
  - Liveness comes from `lsof -a -d cwd -Fn` on macOS, or a `/proc/*/cwd` readlink on Linux.
  - Both sides are canonicalised with `pwd -P` and matched on a path boundary: the cwd equals the path, or starts with the path followed by `/`.
  - If lsof exits non-zero with no output, or neither source works, the worktree is keep with reason `liveness-unknown`.
- a locked worktree;
- a branch whose head has an OPEN PR from this repo;
- a remote branch that belongs to a bot (the PR author `is_bot`, or a `dependabot/` or `renovate/` prefix);
- `unmerged`: unique commits and no done signal;

*Ambiguous (needs a per-item OK; each item states what would be lost):*
- a done signal, plus tracked or untracked changes (`n files`);
- a done signal, plus ignored files outside the regenerable allowlist. The allowlist is `node_modules`, `dist`, `build`, `.next`, `target`, `.venv`, `__pycache__`, `coverage` and `graphify-out`, matched as a path component at any depth. Anything else, such as `.env` or a nested `pkg/.env`, is listed;
- a merged PR, but the local tip is ahead and the extra commits are not in the default branch;
- a closed PR whose `refs/pull/N/head` ≠ the tip, or is gone;
- net-zero change: unique commits whose combined tree equals the merge-base tree, i.e. work that was reverted;
- any PR-based signal while offline;
- a detached-HEAD worktree whose `rev-list HEAD --not <default> --remotes` is non-empty and that fails the squash check. The commits that would be lost are listed;
- a stale tracking ref whose sha is not reachable from the default branch or a local branch, has no matching PR ref, and fails the squash check.

*Safe:*
- `no-unique-commits`: `rev-list <default>..<tip>` is 0.
- `merged-pr`: a non-fork (`isCrossRepository` false) PR is MERGED with `headRefOid` == tip.
- `content-in-default`: build a squash commit with `commit-tree <tip>^{tree} -p <merge-base>`, and `git cherry <default> <squash>` reports `-`. The scratch objects go into a temp object dir with an alternate.
- `closed-pr-recoverable`: the PR is CLOSED and `refs/pull/N/head` == tip. The report shows `#N` and `git fetch origin pull/N/head:<b>` as the way back.
- A detached-HEAD worktree whose HEAD is reachable from the default branch or a remote, or that passes the squash check.

- `stale-tracking-ref`: a tracking ref whose branch is gone on origin and whose sha is reachable from the default branch or a local branch, matches a PR ref, or passes the squash check.

*Report only (never offered):*
- stash entries, with age and source branch.

Notes:
- `spec-done` goes in the `note` column, from a spec at DONE or from a plan in `docs/exec-plans/completed/` whose `Branch:` names the branch. It never changes a bucket.
- Age is never read.
- **Online check:** `gh auth status` succeeds and one call to `gh pr list --state all --limit 1000 --json number,state,headRefName,headRefOid,isCrossRepository,author` succeeds. That output is read once into a variable (golden-principles #2). Otherwise the run is offline. When the returned count equals 1000, the report says so.
- `refs/pull/N/head` comes from `gh api` only for closed-PR candidates.
- **Default branch**, in order: `git symbolic-ref refs/remotes/origin/HEAD`, then origin/main, main, origin/master, master.
- **Hive note in the report:** worktrees removed outside Hive may leave stale idle-session entries in Hive.

**SKILL.md flow**
1. Run `scan` and show the report.
2. Ask with AskUserQuestion:
   - one question for the whole safe set;
   - a multi-select over the ambiguous items, each showing what would be lost.
3. Run `apply --approve <ids>`.
4. Run `scan` again and show that nothing safe remains.

Without a structured question tool, ask in chat and wait. No answer, or an unclear one, is never approval: the run stops without applying.

### Files to change

1. `.github/workflows/ci.yml`: add `skills/branch-sweep/sweep.sh skills/branch-sweep/test/run-all.sh` to the shellcheck `additional_files`, and add `skills/branch-sweep/test/run-all.sh` to the `script-suites` loop.
2. `AGENTS.md`:
   - add both scripts to the Lint line;
   - add the suite to the Script-suites line;
   - add a `**branch-sweep tests:**` bullet;
   - add a one-line `/branch-sweep` mention under "Background workflows".
3. `templates/AGENTS.hivesmith.md`: the same `/branch-sweep` line under Background workflows (:20-24), so that installed projects learn about it.
4. `README.md`: a row in the "Loop primitives" table, and `/branch-sweep` added to the upgrade-check front-door list (:208).
5. `scripts/upgrade/preamble.md`: add `branch-sweep` to the `entry-skills` list, then run `scripts/upgrade/sync-preamble.sh`.

### New files

- `skills/branch-sweep/SKILL.md`:
  - frontmatter: `name`, `description`, `argument-hint: "[--offline]"`, `allowed-tools: Bash Read AskUserQuestion`;
  - body: the flow, the rules, the safety rules, the chat fallback, anti-injection, and the limits (the cwd-only liveness check and the Hive note);
  - the script is invoked from the skill's own directory.
- `skills/branch-sweep/sweep.sh`: bash 3.2, `set -euo pipefail`, except that the per-item apply loop runs with `set +e` and collects failures. Subcommands `scan|show|apply`.
- `skills/branch-sweep/test/run-all.sh`:
  - a graphify-init-style harness;
  - each test makes a temp bare origin, a clone and linked worktrees, with `GIT_CONFIG_GLOBAL=/dev/null`;
  - it runs inside the macOS `$TMPDIR`, whose realpath differs from the path it is given;
  - a stub `gh` on PATH serves fixture JSON for `auth status`, `pr list` and `api .../git/ref/pull/N/head`.
- `.changesets/102-branch-sweep.md`: `issue: 105`, `type: added`, `bump: minor`. `pr:` is backfilled once the PR exists.

### Tests (skills/branch-sweep/test/run-all.sh)

**Safe signals**
- `test_no_unique_commits_is_safe`
- `test_squash_merged_pr_matching_tip_is_safe`: also asserts the branch is absent from `git branch --merged`.
- `test_content_in_default_offline_is_safe`: the squash is applied to main by hand; run with `--offline`.
- `test_closed_pr_with_pull_ref_is_safe`

**Ambiguous**
- `test_merged_pr_tip_ahead_is_ambiguous`
- `test_closed_pr_ref_missing_is_ambiguous`
- `test_net_zero_change_is_ambiguous`
- `test_dirty_worktree_is_ambiguous`: both the worktree and its branch are ambiguous, and the branch is not offered on its own.
- `test_ignored_non_regenerable_is_ambiguous`: a `.env` in the worktree makes it ambiguous; `node_modules/` alone keeps it safe.

**Keep**
- `test_open_pr_is_keep`
- `test_fork_pr_same_name_ignored`
- `test_bot_remote_branch_is_keep`
- `test_unmerged_old_branch_is_keep`: commit date 2001; age never yields safe.
- `test_live_process_worktree_is_keep`: backgrounds `sleep` with its cwd in the worktree, run in the realpath-divergent tmp. Asserts both the worktree and its branch are keep.
- `test_live_process_sibling_prefix_not_matched`: a process in `wt/foo-bar` does not mark `wt/foo` as live.
- `test_liveness_unknown_is_keep`: a stub `lsof` exits 1 with no output.
- `test_locked_worktree_is_keep`
- `test_detached_head_unreferenced_is_ambiguous` (move to Ambiguous)
- `test_default_and_current_never_offered`

**Report and offline**
- `test_report_groups_safe_counts`: five safe branches, one with `spec-done`, give the single line `no-unique-commits: 5` and no per-item lines.
- `test_offline_banner_and_no_remote_delete`: the stub `gh` fails; asserts the banner, PR-based items ambiguous, no origin ref deleted, and that apply exits 0 without a fetch error.

**Apply**
- `test_apply_removes_safe_and_rescan_is_idempotent`
- `test_apply_requires_approval_for_ambiguous`
- `test_apply_no_work_lost`: records every removed tip. Each must be reachable from origin, the default branch or the stub pull ref, or pass the same commit-tree squash-cherry check that `content-in-default` uses.
- `test_apply_skips_item_changed_since_scan`: a local commit after scan; the branch survives.
- `test_apply_remote_advanced_after_scan_not_deleted`: the bare origin is pushed to after scan; the remote branch survives and the item is reported as failed.
- `test_apply_partial_failure_continues`: one worktree is made unremovable. The other items are still removed, the failure is listed, the exit is 1, and the unremovable worktree's branch still exists.
- `test_apply_never_touches_stash`: `git stash list` is the same before and after.
- `test_stale_tracking_ref_kept_by_scan_removed_by_apply`: the ref still exists after `scan` and is gone only after `apply`.
- `test_stale_tracking_ref_unreferenced_is_ambiguous`

## Verification

```bash
bash skills/branch-sweep/test/run-all.sh
shellcheck skills/branch-sweep/sweep.sh skills/branch-sweep/test/run-all.sh
scripts/upgrade/sync-preamble.sh --check && bash tests/skill-portability-test.sh
for f in skills/branch-sweep/sweep.sh skills/branch-sweep/test/run-all.sh; do grep -qF "$f" AGENTS.md && grep -qF "$f" .github/workflows/ci.yml || { echo "MISSING $f"; exit 1; }; done
test -f .changesets/102-branch-sweep.md && grep -q '^issue: 105' .changesets/102-branch-sweep.md
HOME=$(mktemp -d) && mkdir -p "$HOME/.claude" && ./install.sh --prefix hs- && test -x .rendered/hs-/skills/hs-branch-sweep/sweep.sh && ! grep -q '/hs-' skills/branch-sweep/SKILL.md
# real-repo scan is non-mutating for refs/worktrees/stash (scan --offline to avoid the fetch)
snap() { git for-each-ref --format='%(refname) %(objectname)'; git worktree list --porcelain; git stash list; }
b=$(mktemp) a=$(mktemp); snap > "$b" && skills/branch-sweep/sweep.sh scan --offline && snap > "$a" && diff "$b" "$a"
```

Plus the full AGENTS.md suite: the shellcheck list, script suites, install smoke and render correctness.

### Risks

- **Liveness is cwd-based.** An editor that has files in the worktree open from a cwd elsewhere is not seen. The SKILL.md states this limit. Dirty-file checks still apply.
- **`headRefOid` is the remote tip at merge.** A local tip that differs falls back to the squash check, a safe false negative.
- **PR list limit of 1000.** When the limit is hit the report warns; older PRs fall back to the squash check (`ponytail:` ceiling).
- **Shared `plan.tsv`.** It lives under the common git dir, so concurrent sweeps race. The TOCTOU re-scan and the CAS deletes make that harmless.
- **The scan's online fetch** updates tracking refs. It never deletes one, and it is needed for correct remote shas.

## Second opinion

- **Round 1:** verdict revise, confidence 7. Independent Plan agent, 124s. 10 must-fix items, all applied:
  - remote deletes made compare-and-swap;
  - liveness check uses canonical paths with a boundary match;
  - detached HEAD handled;
  - non-regenerable ignored files made ambiguous;
  - per-item apply failures collected instead of aborting;
  - worktree and branch share one bucket;
  - three vacuous verification lines replaced;
  - AskUserQuestion, with a no-answer-is-no fallback.
- **Round 2:** verdict revise, confidence 7. 2 must-fix items, applied after the round with no third review, per the loop rule:
  - scan never prunes tracking refs; only apply removes confirmed ones;
  - `update-ref -d` is guarded when worktree removal failed or the branch is still checked out.
- No conflicts with decision records.
- Plan stop escalated: `no accepted record on origin/main authorizes plan`. Approved by the operator through plan-html after 132s.

## Decision log

- **2026-11-29** — Spec created by /hs-brainstorm, then /hs-feature-new. Triage: enhancement / M / P2. Operator answers from the brainstorm are in the spec's Desired behavior and Non-goals.
- **2026-11-29** — Round B: "No work lost" now also accepts a change patch-equivalent in main, and spec DONE only backs up another signal (spec edited). Why: after a squash merge the branch commits are reachable nowhere else.
- **2026-11-29** — Round B: skill named `branch-sweep`. Why: matches gc-sweep and code-garden naming.
- **2026-11-29** — Round B: idle worktrees are removed with git, and the report carries a Hive note. Why: Hive integration is out of scope; the live-process check protects active sessions.
- **2026-11-29** — The round-2 second_opinion metric was emitted with duration_s=90, an estimate; the actual time was about 39s. The event stream is append-only, so it was not corrected.
- **2026-11-29** — proposed records: 20261129-destructive-git-operations-delete-by-compare-and-s
- **2026-11-29** — Implement: a worktree and its checked-out branch are one `wt:` item, not two linked rows. Why: shared bucket by construction, and approving the worktree removes its branch, with no cross-row bookkeeping.
- **2026-11-29** — Implement: per-repo regenerable allowlist under `[branch-sweep] regenerable` in `.hivesmith/config.toml`, path-component names only, validated to `[A-Za-z0-9._-]`. Why: the operator chose it after a real scan made 10 of 12 worktrees ambiguous over `.rendered` and `.plans`. This repo adds both; `.claude/settings.local.json` stays ambiguous.
- **2026-11-29** — Implement: empty plan columns are written as `-`. Why: tab is IFS whitespace, so `read` collapsed empty columns and made every unchanged row look changed to apply's TOCTOU check.
- **2026-11-29** — Implement: offline, a branch with an upstream or tracking ref and unique commits is `offline-pr-unknown` (ambiguous); a never-pushed branch is `unmerged` (keep). Why: the spec's "items that depend on a PR become ambiguous" needs a concrete test of "depends on a PR" offline.
- **2026-11-29** — Implement: `gh pr list --jq` produces TSV, so there is no jq dependency.
- **2026-11-29** — Review iter 1 escalated: the blanket `git worktree prune` deleted report-only prunable entries, the last ref to detached commits. Operator chose to classify prunable entries like worktrees: each is removed alone with `git worktree remove` (which works on a missing directory), and a detached entry with unreferenced commits is ambiguous with a repair hint. `gc --auto` now runs with `gc.worktreePruneExpire=never`.
- **2026-11-29** — Review iter 1 minors, both fixed at the operator's request. Remote items count "no unique commits" against `origin/<default>` only. A branch targeted by an open PR (`baseRefName`) is keep `base-of-open-pr`.
- **2026-11-29** — Review iter 2 escalated, with 3 risky items; operator decisions:
  - A remote branch with no unique commits and no PR row is ambiguous `no-pr-evidence`, because a long-lived branch name can matter on origin. Local branches stay safe.
  - `[branch-sweep] regenerable` is read from the default branch via `git show`. Entries are read one per line, with no word splitting and no globbing.
- **2026-11-30** — Review iter 3 escalated; operator decision: an idle remote branch is safe only when a merged or closed PR's head equals its tip. Any remote branch that a PR ever targeted as its base is ambiguous `integration-branch`, regardless of content.
- **2026-11-30** — Review iter 4 escalated; the operator generalized the rule: on origin, every safe verdict needs a merged or closed PR whose head is the exact tip, otherwise the branch is ambiguous `no-pr-evidence`. This closes the class (no-unique-commits, content-in-default) instead of patching one path at a time.

## Progress

- **2026-11-29** — Research complete.
- **2026-11-29** — Plan approved by the operator (plan-html, round 1).
- **2026-11-29** — Implemented: `skills/branch-sweep/{SKILL.md,sweep.sh,test/run-all.sh}` with 30 tests passing, plus registrations and a changeset. Mutation checks confirmed that breaking the squash check or the liveness check fails its test. A real offline scan of this repo left refs, worktrees and stash unchanged.
- **2026-11-30** — Gate FAIL: doc accuracy (spec Desired behavior, changeset body, undocumented `unfetched` reason).

## Open questions

## PR convergence ledger

- **2026-11-29 iter 1** — verdict: REQUEST_CHANGES; mergeable: MERGEABLE; findings_hash: 5f21ae7fe7f926fc3c591c685827d58c752bc5e1830d60e366bc728a4b978120; threads_open: 0; action: escalated:risky-fix-needs-human-decision; head_sha: c714527.
- **2026-11-29 iter 2** — verdict: COMMENT; mergeable: MERGEABLE; findings_hash: 16d1bd292ea3cf344813eed481a7fd5e49c910dc16a886914c080f7078805226; threads_open: 0; action: escalated:risky-fix-needs-human-decision; head_sha: 0966977.
- **2026-11-29 iter 3** — verdict: REQUEST_CHANGES; mergeable: MERGEABLE; findings_hash: 11ba4508452ae308c1b4292d3346719d1afea6c2a9b768d17db8652383a7f0f5; threads_open: 0; action: escalated:risky-fix-needs-human-decision; head_sha: 138c8bd.
- **2026-11-30 iter 4** — verdict: REQUEST_CHANGES; mergeable: MERGEABLE; findings_hash: 281986470bec18eedd7baa1b7edee121c38f48a31b10977c673eefde370009e2; threads_open: 0; action: escalated:risky-fix-needs-human-decision; head_sha: 411419d.
- **2026-11-30 iter 5** — verdict: APPROVE; mergeable: MERGEABLE; findings_hash: empty; threads_open: 0; action: stop; head_sha: 52a8923. A MINOR doc-wording fix (PR-cap fallback text) was folded into the GATE commit.

## Gate verdict

- **2026-11-30** — verdict: FAIL; phase: —; checks: 3 passed / 1 failed / 0 followups; followups: none; one-line: the code meets every success criterion, but the docs are stale against the remote-branch policy that review tightened.
  - 2026-11-30 dimensions:
    - acceptance — PASS — all 8 criteria have passing named tests (39/39); a real offline scan changed nothing and collapsed 66 safe items into 2 lines.
    - non-goals — PASS — no source-cleanup edits, no non-git deletes, one repo per run, no unattended path, stash list only, bots and open PRs kept, age unused.
    - doc accuracy — FAIL — the spec's Desired behavior lacks the exact-tip PR rule on origin, `integration-branch` and per-item prunable handling, and still says "bot or fork"; the changeset body predates the tightened policy; the `unfetched` keep reason is not documented in SKILL.md.
    - decision records — PASS — `hs-decision check`: 0 rules ok; no accepted records.
  - 2026-11-30 proposed records: none — verdict set no direction
- **2026-11-30** — verdict: PASS; phase: —; checks: 4 passed / 0 failed / 0 followups; followups: none; one-line: re-run after the doc fixes; every success criterion and non-goal holds and the docs match the shipped behavior.
  - 2026-11-30 dimensions:
    - acceptance — PASS — carried over from the earlier run; the changes since (1528c26, 3654d0e) are docs only. 39/39 tests pass.
    - non-goals — PASS — carried over; docs-only delta.
    - doc accuracy — PASS — spec, changeset and SKILL.md match sweep.sh both ways; `sync-preamble --check` and portability (120) pass.
    - decision records — PASS — `hs-decision check`: 0 rules ok; no accepted records.
  - 2026-11-30 proposed records: 20261130-deleting-a-branch-on-origin-requires-a-pr-whose-he
