#!/usr/bin/env bash
# scripts/coordinator/test/run-all.sh — coordinator test runner (bash 3.2).
#
# Each test_* builds a throwaway bare origin plus a clone (and linked worktrees where needed).
# A stub `gh` on PATH serves PR rows from $GH_STUB_PRS (TSV: number state head oid) and PR
# comments from $T/comments/<n>; a stub hs-metric (HS_METRIC) logs every call to $T/metrics.log.
# Pass test names to run a subset.
#
# All test_* functions are called by name through run_test — shellcheck cannot see those
# invocations and would warn SC2329 "never invoked"; suppressed below.
# shellcheck disable=SC2329
set -uo pipefail

export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_NAMESPACE
unset CLAUDE_CODE_SESSION_ID HS_COORD_NOW

REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
COORD="$REPO/scripts/coordinator/coord.sh"
HOOK="$REPO/scripts/coordinator/hook.sh"

PASS=0; FAIL=0; FAILED_TESTS=""
assert_eq() { if [ "$1" = "$2" ]; then return 0; fi; printf '  ASSERT FAIL: expected [%s], got [%s]\n' "$2" "$1" >&2; return 1; }
assert_contains() { if grep -qF -- "$2" <<<"$1"; then return 0; fi; printf '  ASSERT FAIL: output did not contain [%s]\n%s\n' "$2" "$1" >&2; return 1; }
assert_lacks() { if ! grep -qF -- "$2" <<<"$1"; then return 0; fi; printf '  ASSERT FAIL: output unexpectedly contained [%s]\n%s\n' "$2" "$1" >&2; return 1; }

run_test() {
    local name="$1"; shift
    printf '\n• %s\n' "$name"
    ( "$@" ); local rc=$?
    if [ "$rc" -eq 0 ]; then PASS=$((PASS + 1)); printf '  ok\n'
    else FAIL=$((FAIL + 1)); FAILED_TESTS="$FAILED_TESTS $name"; printf '  FAILED\n'; fi
}

# ---------- fixtures ----------
OLD=202001010000      # touch -t stamp, far older than any stall window
OLD_EPOCH=1577836800
cleanup_fixtures() { local d; for d in ${CLEAN_DIRS:-}; do chmod -R u+w "$d" 2>/dev/null; rm -rf "$d"; done; }
setup() {
    T="$(mktemp -d "${TMPDIR:-/tmp}/coord.XXXXXX")"
    # A test may call setup twice; clean up every fixture it made, not just the last.
    CLEAN_DIRS="${CLEAN_DIRS:-} $T"
    trap cleanup_fixtures EXIT
    O="$T/origin.git"; C="$T/clone"
    git init -q --bare -b main "$O"
    git init -q -b main "$C"
    cd "$C" || exit 1
    git remote add origin "$O"
    mkdir -p docs/product-specs docs/exec-plans/active docs/exec-plans/completed .hivesmith
    printf '[coordinator]\nmax_in_flight = 2\nstall_minutes = 30\n' > .hivesmith/config.toml
    printf 'base\n' > README.md
    git add -A && git commit -q -m initial
    git push -q -u origin main
    git fetch -q origin
    git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
    mkdir -p "$T/bin" "$T/comments" "$T/home"
    cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 ${2:-}" in
    "auth status") exit "${GH_STUB_AUTH:-0}" ;;
    "pr list") [ "${GH_STUB_AUTH:-0}" = 0 ] || exit 1; cat "$GH_STUB_PRS"; exit 0 ;;
    "pr view") f="$GH_STUB_COMMENTS/$3"; [ -f "$f" ] && cat "$f"; exit 0 ;;
    *) exit 1 ;;
esac
GH
    cat > "$T/bin/metric" <<'M'
#!/usr/bin/env bash
printf '%s\n' "$*" >> "$METRIC_LOG"
M
    chmod +x "$T/bin/gh" "$T/bin/metric"
    export PATH="$T/bin:$PATH" GH_STUB_PRS="$T/prs.tsv" GH_STUB_COMMENTS="$T/comments"
    export HS_METRIC="$T/bin/metric" METRIC_LOG="$T/metrics.log" HIVESMITH_HOME="$T/home" HOME="$T/home"
    : > "$GH_STUB_PRS"; : > "$METRIC_LOG"
    COMMON="$(cd "$(git rev-parse --git-common-dir)" && pwd -P)"
    TSV="$COMMON/hivesmith/coordinator/streams.tsv"
}
coord() { "$COORD" "$@" 2>&1; }
spec() { # nnn stage [priority] [title]
    printf -- '---\nissue: %d\ntitle: %s\npriority: %s\nstage: %s\n---\n\n# %s\n' "$((10#$1))" "${4:-Feature $1}" "${3:-P2}" "$2" "${4:-Feature $1}"
}
add_spec_main() { # nnn stage [priority] [title]
    spec "$@" > "docs/product-specs/$1-feat-$1.md"
    git add -A && git commit -q -m "spec $1" && git push -q origin main && git fetch -q origin
}
# stream nnn stage [plan-body] : creates feature/<n>-feat-<nnn> with spec + plan committed, returns to main.
stream() {
    local nnn="$1" b="feature/$((10#$1))-feat-$1"
    git checkout -q -b "$b" main; mkdir -p docs/product-specs docs/exec-plans/active
    spec "$nnn" "$2" > "docs/product-specs/$nnn-feat-$nnn.md"
    printf '# Plan %s\n\n%s\n' "$nnn" "${3:-}" > "docs/exec-plans/active/$nnn-feat-$nnn.md"
    git add -A && GIT_COMMITTER_DATE="@$OLD_EPOCH +0000" git commit -q -m "wip $nnn"
    git checkout -q main
}
reg() { # nnn dispatched_at [last_state]
    mkdir -p "$(dirname "$TSV")"
    printf '%s\tfeature/%d-feat-%s\tactive\t%s\t1\t%s\t-\t-\n' "$1" "$((10#$1))" "$1" "$2" "${3:-dispatched}" >> "$TSV"
}
pr() { printf '%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" >> "$GH_STUB_PRS"; }
state_of() { coord reconcile | awk -F'\t' -v n="$1" '$1==n{print $2}'; }
# shellcheck disable=SC2016  # the backticks are literal Markdown
files_plan() { # paths... -> plan body with a Files to change section
    printf '## Approach\n\n### Files to change\n\n'
    local p i=1; for p in "$@"; do printf '%d. `%s` — change\n' "$i" "$p"; i=$((i+1)); done
    printf '\n### New files\n\n- `docs/new-%s.md`: placeholder\n\n## Decision log\n' "$(printf '%s' "$1" | tr '/.' '--')"
}

# ---------- reconcile ----------
test_reconcile_reads_stage_from_branch() {
    setup; add_spec_main 010 RESEARCH; stream 010 PLAN; reg 010 "$(date +%s)"
    out="$(coord reconcile)"
    assert_contains "$out" "010	dispatched	PLAN	feature/10-feat-010" && assert_contains "$out" "RESULT: PASS cmd=reconcile"
}

test_reconcile_parked_stream_lists_pending_decision() {
    setup; stream 011 PLAN "$(printf '## Pending decision\n\n- **stop:** plan\n- **ask:** Approve the plan for #11?\n- **options:** approve | revise | stop\n')"
    reg 011 "$OLD_EPOCH"
    out="$(coord reconcile)"
    assert_contains "$out" "011	parked(plan)	PLAN" && assert_contains "$out" "Approve the plan for #11?"
}

test_reconcile_dead_worker_is_stalled() {
    setup; stream 012 RESEARCH; reg 012 "$OLD_EPOCH"
    assert_eq "$(state_of 012)" stalled || return 1
    assert_contains "$(cat "$METRIC_LOG")" "action=stall --field feature=012" || return 1
    # Checked out in a dead worktree with old files: also stalled.
    setup; stream 013 RESEARCH; reg 013 "$OLD_EPOCH"
    git worktree add -q "$T/wt13" feature/13-feat-013
    find "$T/wt13" -path "$T/wt13/.git" -prune -o -type f -exec touch -t "$OLD" {} +
    assert_eq "$(state_of 013)" stalled || return 1
    # lsof cannot answer: running?, never stalled.
    printf '#!/bin/sh\nexit 1\n' > "$T/bin/lsof"; chmod +x "$T/bin/lsof"
    assert_eq "$(state_of 013)" 'running?'
}

test_reconcile_just_dispatched_not_stalled() {
    setup; stream 014 RESEARCH; reg 014 "$(date +%s)"
    assert_eq "$(state_of 014)" dispatched || return 1
    assert_lacks "$(cat "$METRIC_LOG")" "action=stall"
}

test_reconcile_pr_stage_states_from_ledger_and_verdict() {
    setup
    stream 020 REVIEW "$(printf '## PR convergence ledger\n\n- **2026-12-08 iter 3** — verdict: REQUEST_CHANGES; action: escalated:max-iterations; head_sha: abc\n')"
    reg 020 "$OLD_EPOCH"; pr 120 OPEN feature/20-feat-020 "$(git rev-parse feature/20-feat-020)"
    assert_eq "$(state_of 020)" 'parked(escalation)' || return 1
    stream 021 GATE "$(printf '## Gate verdict\n\n- **2026-12-08** — verdict: FAIL; phase: —; one-line: x\n')"
    reg 021 "$OLD_EPOCH"; pr 121 OPEN feature/21-feat-021 "$(git rev-parse feature/21-feat-021)"
    assert_eq "$(state_of 021)" 'parked(gate)' || return 1
    # A just-failed gate with recent activity is still running (one-retry rule).
    stream 022 GATE "$(printf '## Gate verdict\n\n- **2026-12-08** — verdict: FAIL; one-line: x\n')"
    git checkout -q feature/22-feat-022; git commit -q --allow-empty -m "fix: gate finding"; git checkout -q main
    reg 022 "$OLD_EPOCH"; pr 122 OPEN feature/22-feat-022 "$(git rev-parse feature/22-feat-022)"
    assert_eq "$(state_of 022)" running || return 1
    # DONE + open PR whose head is the gate-pass commit: awaiting-merge.
    stream 023 DONE; git checkout -q feature/23-feat-023; git commit -q --allow-empty -m "chore: gate pass #23"; git checkout -q main
    reg 023 "$OLD_EPOCH"; pr 123 OPEN feature/23-feat-023 "$(git rev-parse feature/23-feat-023)"
    assert_eq "$(state_of 023)" awaiting-merge || return 1
    # Same, but something was pushed after the gate: not awaiting-merge.
    git checkout -q feature/23-feat-023; git commit -q --allow-empty -m "fix after gate"; git checkout -q main
    : > "$GH_STUB_PRS"; pr 123 OPEN feature/23-feat-023 "$(git rev-parse feature/23-feat-023)"
    s="$(state_of 023)"; [ "$s" != awaiting-merge ] || { echo "  ASSERT FAIL: ungated head offered for merge" >&2; return 1; }
    # An escalation line that was never committed is invisible.
    stream 024 REVIEW; reg 024 "$OLD_EPOCH"; pr 124 OPEN feature/24-feat-024 "$(git rev-parse feature/24-feat-024)"
    git worktree add -q "$T/wt24" feature/24-feat-024
    printf '## PR convergence ledger\n\n- iter 1 — action: escalated:x\n' >> "$T/wt24/docs/exec-plans/active/024-feat-024.md"
    git -C "$T/wt24" switch -q --detach
    s="$(state_of 024)"; [ "$s" != 'parked(escalation)' ] || { echo "  ASSERT FAIL: read uncommitted ledger" >&2; return 1; }
}

test_reconcile_merged_pr_marked() {
    setup; stream 030 REVIEW; reg 030 "$OLD_EPOCH"; pr 130 MERGED feature/30-feat-030 "$(git rev-parse feature/30-feat-030)"
    out="$(coord reconcile)"
    assert_contains "$out" "DRIFT: merged 030 via=operator" || return 1
    assert_eq "$(awk -F'\t' '$1=="030"{print $3, $8}' "$TSV")" "merged operator" || return 1
    # unregister (no argument) drops only rows older than 7 days.
    coord unregister >/dev/null; assert_eq "$(awk -F'\t' '$1=="030"' "$TSV" | wc -l | tr -d ' ')" 1 || return 1
    awk -F'\t' 'BEGIN{OFS="\t"} $1=="030"{$7=1} {print}' "$TSV" > "$TSV.n" && mv "$TSV.n" "$TSV"
    coord unregister >/dev/null; assert_eq "$(awk -F'\t' '$1=="030"' "$TSV" | wc -l | tr -d ' ')" 0
}

test_status_lists_auto_merge() {
    setup; stream 031 DONE; reg 031 "$OLD_EPOCH"; pr 131 MERGED feature/31-feat-031 "$(git rev-parse feature/31-feat-031)"
    printf 'Auto-merged under docs/decisions/20261201-x.md (accepted on main). Gate: PASS; decision records: PASS.\n' > "$T/comments/131"
    out="$(coord reconcile)"
    assert_contains "$out" "DRIFT: merged 031 via=record" || return 1
    assert_contains "$out" "031	merged" || return 1
    assert_contains "$(cat "$COMMON/hivesmith/coordinator/board.md")" "| 031 | merged |" || return 1
    assert_contains "$(cat "$COMMON/hivesmith/coordinator/board.md")" "via=record"
}

test_reconcile_adopts_unregistered_feature_pr() {
    setup; stream 040 REVIEW; pr 140 OPEN feature/40-feat-040 "$(git rev-parse feature/40-feat-040)"
    out="$(coord reconcile)"
    assert_contains "$out" "DRIFT: adopted 040" && assert_contains "$(cat "$TSV")" "feature/40-feat-040"
}

test_reconcile_gh_failure_clears_nothing() {
    setup; stream 050 REVIEW; reg 050 "$OLD_EPOCH"; pr 150 MERGED feature/50-feat-050 "$(git rev-parse feature/50-feat-050)"
    before="$(cat "$TSV")"
    out="$(GH_STUB_AUTH=1 coord reconcile)"
    assert_contains "$out" "gh: offline" || return 1
    assert_eq "$(cat "$TSV")" "$before" || return 1
    assert_lacks "$out" "DRIFT:"
}

# ---------- dispatch ----------
test_dispatch_registers_and_emits() {
    setup; add_spec_main 060 TRIAGE
    out="$(coord dispatch 60)"
    assert_contains "$out" "RESULT: PASS cmd=dispatch feature=060 branch=feature/60-feat-060" || return 1
    assert_contains "$(cat "$METRIC_LOG")" "action=dispatch --field feature=060"
}

test_dispatch_fails_loudly_when_metric_rejected() {
    setup; add_spec_main 064 TRIAGE
    printf '#!/bin/sh\nexit 64\n' > "$T/bin/metric"
    out="$(coord dispatch 64)"; rc=$?
    assert_contains "$out" "RESULT: FAIL reason=metric-rejected" || return 1
    assert_lacks "$out" "RESULT: PASS" || return 1
    assert_eq "$rc" 1 || return 1
    # The registration is undone: no worker will run for it.
    assert_eq "$(awk -F'\t' '$1=="064"' "$TSV" | wc -l | tr -d ' ')" 0
}

test_dispatch_refuses_multiline_slug() {
    setup; add_spec_main 065 TRIAGE
    assert_contains "$(coord dispatch 065 --slug "$(printf 'x\nfeature/65-y')")" "RESULT: FAIL reason=bad-branch" || return 1
    assert_eq "$(awk -F'\t' '$1=="065"' "$TSV" | wc -l | tr -d ' ')" 0
}

test_stale_lock_is_broken_and_numeric_args_checked() {
    setup; mkdir -p "$(dirname "$TSV")/.lock"; touch -t "$OLD" "$(dirname "$TSV")/.lock"
    assert_contains "$(coord reserve "a title")" "RESULT: PASS cmd=reserve" || return 1
    [ ! -d "$(dirname "$TSV")/.lock" ] || { echo "  lock left behind" >&2; return 1; }
    assert_contains "$(coord reclaim x1)" "reason=usage" || return 1
    assert_contains "$(coord unregister '')" "reason=usage"
}

test_end_removes_only_this_repo_from_active_list() {
    setup; mkdir -p "$T/home"; printf '/other/repo/.git\n%s\n' "$COMMON" > "$T/home/coordinator-active"
    assert_contains "$(coord end)" "RESULT: PASS cmd=end" || return 1
    assert_eq "$(cat "$T/home/coordinator-active")" "/other/repo/.git" || return 1
    printf '%s\n' "$COMMON" > "$T/home/coordinator-active"; coord end >/dev/null
    [ ! -e "$T/home/coordinator-active" ] || { echo "  active list left behind" >&2; return 1; }
    assert_eq "$(find "$T/home" -name '.coordinator-active.*' | wc -l | tr -d ' ')" 0
}

test_reclaim_refuses_live_worktree() {
    setup; stream 092 RESEARCH; reg 092 "$OLD_EPOCH"
    git worktree add -q "$T/wt92" feature/92-feat-092
    find "$T/wt92" -path "$T/wt92/.git" -prune -o -type f -exec touch -t "$OLD" {} +
    (cd "$T/wt92" && exec sleep 30) & holder=$!
    sleep 1
    out="$(coord reclaim 092)"
    kill "$holder" 2>/dev/null; wait "$holder" 2>/dev/null
    assert_contains "$out" "RESULT: FAIL reason=not-stalled feature=092 state=running" || return 1
    assert_eq "$(git -C "$T/wt92" branch --show-current)" feature/92-feat-092
}

test_dispatch_refuses_over_cap() {
    setup; add_spec_main 061 TRIAGE; add_spec_main 062 TRIAGE; add_spec_main 063 TRIAGE
    coord dispatch 061 >/dev/null; coord dispatch 062 >/dev/null
    out="$(coord dispatch 063)"
    assert_contains "$out" "RESULT: FAIL reason=cap-reached" || return 1
    assert_contains "$(cat "$METRIC_LOG")" "action=cap_reached --field feature=063 --field count=2" || return 1
    assert_eq "$(awk -F'\t' '$1=="063"' "$TSV" | wc -l | tr -d ' ')" 0
}

test_dispatch_refuses_overlapping_plan_files() {
    setup
    stream 070 IMPLEMENT "$(files_plan skills/a/SKILL.md scripts/x.sh)"; reg 070 "$(date +%s)"
    stream 071 IMPLEMENT "$(files_plan scripts/x.sh README.md)"
    out="$(coord dispatch 071)"
    assert_contains "$out" "OVERLAP: scripts/x.sh (with 070)" || return 1
    assert_contains "$out" "RESULT: FAIL reason=overlap" || return 1
    assert_eq "$(awk -F'\t' '$1=="071"' "$TSV" | wc -l | tr -d ' ')" 0 || return 1
    assert_contains "$(cat "$METRIC_LOG")" "action=overlap_blocked"
}

test_dispatch_refuses_finished_stream() {
    setup; stream 080 DONE; pr 180 MERGED feature/80-feat-080 "$(git rev-parse feature/80-feat-080)"
    assert_contains "$(coord dispatch 080)" "RESULT: FAIL reason=finished"
}

test_dispatch_refuses_when_gh_offline() {
    setup; stream 082 DONE; pr 182 MERGED feature/82-feat-082 "$(git rev-parse feature/82-feat-082)"
    out="$(GH_STUB_AUTH=1 coord dispatch 082)"
    assert_contains "$out" "RESULT: FAIL reason=gh-offline" || return 1
    assert_eq "$(awk -F'\t' '$1=="082"' "$TSV" | wc -l | tr -d ' ')" 0
}

test_dispatch_refuses_unsafe_branch_name() {
    setup; add_spec_main 088 TRIAGE
    # shellcheck disable=SC2016  # the literal $(id) is the payload
    assert_contains "$(coord dispatch 088 --slug 'x;touch$(id)')" "RESULT: FAIL reason=bad-branch" || return 1
    assert_eq "$(awk -F'\t' '$1=="088"' "$TSV" | wc -l | tr -d ' ')" 0
}

test_answered_resume_skips_overlap() {
    setup
    stream 089 IMPLEMENT "$(files_plan scripts/y.sh)"; reg 089 "$(date +%s)"
    stream 090 PLAN "$(printf '%s\n\n## Pending decision\n\n- **stop:** merge\n- **ask:** merge?\n' "$(files_plan scripts/y.sh)")"; reg 090 "$OLD_EPOCH"
    assert_contains "$(coord dispatch 090 --answered)" "RESULT: PASS cmd=dispatch feature=090"
}

test_control_bytes_stripped_from_detail() {
    setup; stream 091 PLAN "$(printf '## Pending decision\n\n- **stop:** plan\n- **ask:** a\033[31mred\n')"; reg 091 "$OLD_EPOCH"
    out="$(coord reconcile)"
    assert_contains "$out" "a[31mred" || return 1
    assert_lacks "$out" "$(printf '\033')"
}

test_dispatch_parked_needs_answer() {
    setup; stream 081 PLAN "$(printf '## Pending decision\n\n- **stop:** plan\n- **ask:** ok?\n')"; reg 081 "$OLD_EPOCH"
    assert_contains "$(coord dispatch 081)" "RESULT: FAIL reason=parked" || return 1
    assert_contains "$(coord dispatch 081 --answered)" "RESULT: PASS cmd=dispatch feature=081" || return 1
    assert_contains "$(cat "$METRIC_LOG")" "action=resume --field feature=081"
}

test_answered_dispatch_holds_claim_and_counts_toward_cap() {
    setup; stream 083 PLAN "$(printf '## Pending decision\n\n- **stop:** plan\n- **ask:** ok?\n')"; reg 083 "$OLD_EPOCH"
    add_spec_main 084 TRIAGE; add_spec_main 085 TRIAGE
    coord dispatch 083 --answered >/dev/null
    assert_contains "$(coord dispatch 083 --answered)" "RESULT: FAIL reason=claimed" || return 1
    coord dispatch 084 >/dev/null
    assert_contains "$(coord dispatch 085)" "RESULT: FAIL reason=cap-reached"
}

test_untrusted_pending_text_is_sanitized() {
    setup; stream 086 PLAN "$(printf '## Pending decision\n\n- **stop:** Plan\tX|y\n- **ask:** a\tb|c\n')"; reg 086 "$OLD_EPOCH"
    out="$(coord reconcile)"
    assert_contains "$out" "parked(lany)" || return 1
    assert_eq "$(awk -F'\t' 'NF!=8' "$TSV" | wc -l | tr -d ' ')" 0 || return 1
    stream 087 "$(printf 'PLAN\tx|y')"; reg 087 "$OLD_EPOCH"
    out="$(coord reconcile)"
    assert_eq "$(printf '%s\n' "$out" | awk -F'\t' '$1=="087"{print NF"/"$3}')" "6/PLAN"
}

test_dispatch_refuses_claimed_branch() {
    setup; stream 082 RESEARCH
    git worktree add -q "$T/wt82" feature/82-feat-082
    out="$(cd "$T/wt82" && "$COORD" dispatch 082 2>&1)"   # our cwd makes the worktree live
    assert_contains "$out" "RESULT: FAIL reason=claimed"
}

# ---------- reclaim / overlap / reserve / ready / board ----------
test_reclaim_detaches_clean_dead_worktree() {
    setup; stream 090 RESEARCH; reg 090 "$OLD_EPOCH"
    git worktree add -q "$T/wt90" feature/90-feat-090
    find "$T/wt90" -path "$T/wt90/.git" -prune -o -type f -exec touch -t "$OLD" {} +
    sha="$(git rev-parse feature/90-feat-090)"
    assert_contains "$(coord reclaim 090)" "RESULT: PASS cmd=reclaim" || return 1
    assert_eq "$(git rev-parse feature/90-feat-090)" "$sha" || return 1
    assert_eq "$(git -C "$T/wt90" branch --show-current)" "" || return 1
    assert_contains "$(coord dispatch 090)" "RESULT: PASS cmd=dispatch" || return 1
    # Dirty tree: refused, untouched.
    setup; stream 091 RESEARCH; reg 091 "$OLD_EPOCH"
    git worktree add -q "$T/wt91" feature/91-feat-091
    printf 'x\n' > "$T/wt91/dirty.txt"
    find "$T/wt91" -path "$T/wt91/.git" -prune -o -type f -exec touch -t "$OLD" {} +
    assert_contains "$(coord reclaim 091)" "RESULT: FAIL reason=dirty" || return 1
    assert_eq "$(git -C "$T/wt91" branch --show-current)" feature/91-feat-091 && test -f "$T/wt91/dirty.txt"
}

test_overlap_readonly_hit_and_miss() {
    setup
    stream 100 IMPLEMENT "$(files_plan a/one.sh)"; reg 100 "$(date +%s)"
    stream 101 PLAN "$(files_plan a/one.sh)"; reg 101 "$(date +%s)"
    stream 102 PLAN "$(files_plan b/two.sh)"; reg 102 "$(date +%s)"
    before="$(cat "$TSV")"
    out="$(coord overlap 101)"; rc=$?
    assert_contains "$out" "OVERLAP: a/one.sh (with 100)" && assert_eq "$rc" 1 || return 1
    coord overlap 102 >/dev/null; assert_eq "$?" 0 || return 1
    assert_eq "$(cat "$TSV")" "$before"
}

test_overlap_ignores_uncommitted_plan() {
    setup
    stream 103 RESEARCH; reg 103 "$(date +%s)"
    git worktree add -q "$T/wt103" feature/103-feat-103
    files_plan c/shared.sh >> "$T/wt103/docs/exec-plans/active/103-feat-103.md"   # approved but NOT committed
    stream 104 PLAN "$(files_plan c/shared.sh)"; reg 104 "$(date +%s)"
    coord overlap 104 >/dev/null; rc=$?
    # The uncommitted plan cannot be seen — which is why a parked worker commits before it checks.
    assert_eq "$rc" 0
}

test_reserve_avoids_collision() {
    setup; add_spec_main 007 TRIAGE; reg 009 "$(date +%s)"
    a="$(coord reserve "first" | sed -n 's/.*number=\([0-9]*\).*/\1/p')"
    b="$(coord reserve "second" | sed -n 's/.*number=\([0-9]*\).*/\1/p')"
    assert_eq "$a" 010 && assert_eq "$b" 011
}

test_ready_orders_by_priority() {
    setup; add_spec_main 003 PLAN P2; add_spec_main 004 TRIAGE P1; add_spec_main 002 DONE P1; add_spec_main 005 RESEARCH P1
    out="$(coord ready | awk -F'\t' 'NR>1 && /^[0-9]/{print $1}' | tr '\n' ' ')"
    assert_eq "$out" "004 005 003 "
}

test_board_shared_and_untracked() {
    setup; stream 110 RESEARCH; reg 110 "$(date +%s)"
    git worktree add -q "$T/wt-other" -b other main
    coord board >/dev/null; a="$(sed 1,3d "$COMMON/hivesmith/coordinator/board.md")"
    (cd "$T/wt-other" && "$COORD" board >/dev/null 2>&1); b="$(sed 1,3d "$COMMON/hivesmith/coordinator/board.md")"
    assert_eq "$a" "$b" || return 1
    assert_contains "$a" "| 110 |" || return 1
    assert_eq "$(git status --porcelain)" "" && assert_eq "$(git -C "$T/wt-other" status --porcelain)" ""
}

# ---------- hook ----------
hook_event() { # tool [agent_id] [command]
    # shellcheck disable=SC2016  # a Python program in single quotes, by design
    python3 -c 'import json,sys; d={"hook_event_name":"PostToolUse","session_id":"sess-1","tool_name":sys.argv[1],"cwd":sys.argv[4],"tool_input":{"command":sys.argv[3]}}
if sys.argv[2]: d["agent_id"]=sys.argv[2]
print(json.dumps(d))' "$1" "${2:-}" "${3:-}" "$C"
}
test_hook_self_edit_warns_and_records() {
    setup; CLAUDE_CODE_SESSION_ID=sess-1 coord begin >/dev/null
    out="$(hook_event Write | bash "$HOOK")"; rc=$?
    assert_eq "$rc" 0 && assert_contains "$out" '"additionalContext"' || return 1
    assert_lacks "$out" "permissionDecision" || return 1
    assert_contains "$(cat "$METRIC_LOG")" "action=self_edit --field reason=write"
}

test_hook_silent_without_marker_or_for_subagent() {
    setup
    out="$(hook_event Write | bash "$HOOK")"; assert_eq "$out" "" || return 1
    CLAUDE_CODE_SESSION_ID=sess-1 coord begin >/dev/null; : > "$METRIC_LOG"
    out="$(hook_event Write agent-7 | bash "$HOOK")"; assert_eq "$out" "" || return 1
    coord end >/dev/null
    out="$(hook_event Write | bash "$HOOK")"; assert_eq "$out" "" || return 1
    assert_eq "$(cat "$METRIC_LOG")" ""
}

test_hook_bash_readonly_is_silent() {
    setup; CLAUDE_CODE_SESSION_ID=sess-1 coord begin >/dev/null; : > "$METRIC_LOG"
    for c in "git status" "cat a.txt" "ls -la 2>/dev/null" "gh pr list --json x >/dev/null 2>&1" "grep -n x f | head"; do
        out="$(hook_event Bash "" "$c" | bash "$HOOK")"; assert_eq "$out" "" || { echo "  for: $c" >&2; return 1; }
    done
    for c in "echo x > f" "sed -i '' s/a/b/ f" "git commit -m x" "tee out.txt"; do
        out="$(hook_event Bash "" "$c" | bash "$HOOK")"; assert_contains "$out" additionalContext || { echo "  for: $c" >&2; return 1; }
    done
}

test_hook_sessionstart_compact_prints_reconcile() {
    setup; stream 120 RESEARCH; reg 120 "$(date +%s)"; CLAUDE_CODE_SESSION_ID=sess-1 coord begin >/dev/null
    out="$(printf '{"hook_event_name":"SessionStart","session_id":"sess-1","source":"compact","cwd":"%s"}' "$C" | bash "$HOOK")"
    assert_contains "$out" "coordinator: state after compact" && assert_contains "$out" "120	dispatched"
}

test_hook_install_idempotent_status_uninstall() {
    setup; s="$T/settings.json"
    printf '{"hooks":{"PostToolUse":[{"matcher":"Edit","hooks":[{"type":"command","command":"other"}]}]},"x":1}\n' > "$s"
    orig="$(python3 -c 'import json,sys;print(json.dumps(json.load(open(sys.argv[1])),sort_keys=True))' "$s")"
    bash "$HOOK" --install --settings "$s" >/dev/null && bash "$HOOK" --install --settings "$s" >/dev/null
    n="$(grep -c 'hs-coordinator.* hook run' "$s")"; assert_eq "$n" 2 || return 1   # one PostToolUse + one SessionStart
    assert_contains "$(bash "$HOOK" --status --settings "$s")" "RESULT: PASS wired=2 of 2" || return 1
    bash "$HOOK" --uninstall --settings "$s" >/dev/null
    now="$(python3 -c 'import json,sys;print(json.dumps(json.load(open(sys.argv[1])),sort_keys=True))' "$s")"
    assert_eq "$now" "$orig" || return 1
    bash "$HOOK" --status --settings "$s" >/dev/null; assert_eq "$?" 1
}

test_begin_finds_hook_in_project_settings() {
    setup
    assert_contains "$(CLAUDE_CODE_SESSION_ID=sess-1 coord begin)" "hook: not installed" || return 1
    coord end >/dev/null
    mkdir -p "$C/.claude" && bash "$HOOK" --install --settings "$C/.claude/settings.json" >/dev/null
    assert_lacks "$(CLAUDE_CODE_SESSION_ID=sess-1 coord begin)" "hook: not installed"
}

TESTS="${*:-$(declare -F | awk '{print $3}' | grep '^test_')}"
for t in $TESTS; do run_test "$t" "$t"; done
printf '\n%d passed, %d failed\n' "$PASS" "$FAIL"
if [ "$FAIL" -ne 0 ]; then printf 'FAILED:%s\n' "$FAILED_TESTS"; exit 1; fi
