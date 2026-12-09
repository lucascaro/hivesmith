#!/usr/bin/env bash
# Tests for emit.sh (hs-metric).
#
# The failure mode being guarded against is a metric stream you cannot trust:
# an event that was silently dropped, a field that drifted back into prose, or
# two concurrent worktrees interleaving halves of a line. A rejection that
# still appends is the worst of all, so every negative case also asserts the
# log did not grow.
#
# RESULT: PASS checks=<n>  /  RESULT: FAIL reason=<slug>
set -uo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TOOL="$HERE/emit.sh"
PASS=0; FAIL=0
ok()  { PASS=$((PASS+1)); printf '  ok    %s\n' "$1"; }
bad() { FAIL=$((FAIL+1)); printf '  FAIL  %s\n     -> %s\n' "$1" "$2"; }
eq()  { if [[ "$2" == "$3" ]]; then ok "$1"; else bad "$1" "wanted $2, got $3"; fi; }

# `timeout` is GNU coreutils and is absent from stock macOS, where AGENTS.md
# still tells developers to run this suite. The checks that need a time bound
# are exactly the ones that catch an infinite argument-parsing loop, so they
# are not skippable. perl ships on both platforms and preserves the real exit
# code, unlike a background-and-kill shim (which reports the watchdog's status,
# not the command's).
if command -v timeout >/dev/null 2>&1; then
  tmo() { timeout "$@"; }
elif command -v gtimeout >/dev/null 2>&1; then
  tmo() { gtimeout "$@"; }
else
  tmo() {
    local secs="$1"; shift
    # `exec` keeps the child's own exit status; SIGALRM surfaces as 142, which
    # is remapped to timeout's own 124 so callers need not care which ran.
    ( exec 2>/dev/null; perl -e 'alarm shift; exec @ARGV' "$secs" "$@" )
    local rc=$?
    [ "$rc" -eq 142 ] && return 124
    return "$rc"
  }
fi

HIVESMITH_HOME="$(mktemp -d)"; export HIVESMITH_HOME
trap 'rm -rf "$HIVESMITH_HOME"' EXIT
LOG="$HIVESMITH_HOME/telemetry/pipeline-events.jsonl"
lines() { [[ -f "$LOG" ]] && wc -l < "$LOG" | tr -d ' ' || echo 0; }

VALID=(--event second_opinion --field feature=069 --field verdict=revise
       --field confidence=8 --field must_fix_count=5 --field applied_count=5
       --field round=1 --field duration_s=94)

"$TOOL" "${VALID[@]}" >/dev/null 2>&1; eq test_valid_event_exits_0 0 $?
eq test_valid_event_appends_one_line 1 "$(lines)"
if python3 -c 'import json,sys; json.loads(open(sys.argv[1]).readline())' "$LOG" 2>/dev/null; then
  ok test_line_is_valid_json
else
  bad test_line_is_valid_json "first line does not parse"
fi
if python3 -c '
import json,sys
r = json.loads(open(sys.argv[1]).readline())
assert r["event"] == "second_opinion", r
assert r["confidence"] == 8 and isinstance(r["confidence"], int), r
assert r["ts"].endswith("Z"), r
' "$LOG" 2>/dev/null; then
  ok test_ints_are_typed_not_strings
else
  bad test_ints_are_typed_not_strings "confidence not an int, or ts not UTC"
fi

# --- rejections. Each asserts exit 64 AND that the log did not grow. --------
before="$(lines)"
reject() { # name  expected_rc  args...
  local name="$1" want="$2"; shift 2
  "$TOOL" "$@" >/dev/null 2>&1; local rc=$?
  if [[ "$rc" != "$want" ]]; then bad "$name" "wanted exit $want, got $rc"; return; fi
  if [[ "$(lines)" != "$before" ]]; then bad "$name" "log grew on a rejected event"; return; fi
  ok "$name"
}

reject test_unknown_event_fails_64 64 --event second-opinion --field feature=1
# The gate_verdict optional-field set stays closed: a typo must be rejected,
# not silently recorded as a new field. See feature 071.
reject test_gate_verdict_rejects_unknown_phase_typo 64 --event gate_verdict --field feature=071 --field verdict=PASS --field acceptance=PASS --field non_goals=PASS --field doc_accuracy=PASS --field phaze=1/3
reject test_missing_required_field_fails_64 64 --event second_opinion --field feature=069 --field verdict=revise
reject test_unknown_field_fails_64 64 --event stall --field feature=1 --field retry=gate-fail-rerun --field stage=GATE --field rationale=prose
reject test_non_integer_int_fails_64 64 --event second_opinion --field feature=1 --field verdict=approve --field confidence=high --field must_fix_count=1 --field applied_count=1 --field round=1 --field duration_s=1
# A zero-fix autofix run never reaches its checks step; it must still be
# recordable, and recordable as SKIP rather than a false PASS.
b4="$(lines)"
"$TOOL" --event autofix_applied --field feature=079 --field pr=81 --field safe=0 --field risky=1 --field deferred=0 --field checks=SKIP >/dev/null 2>&1; rc=$?
if [[ "$rc" == 0 && "$(lines)" == "$((b4+1))" ]]; then ok test_autofix_checks_skip_is_accepted; else bad test_autofix_checks_skip_is_accepted "rc=$rc lines=$(lines) before=$b4"; fi
before="$(lines)"
reject test_autofix_checks_rejects_unknown_value 64 --event autofix_applied --field feature=1 --field pr=1 --field safe=0 --field risky=0 --field deferred=0 --field checks=SKIPPED
reject test_bad_enum_fails_64 64 --event second_opinion --field feature=1 --field verdict=ok --field confidence=8 --field must_fix_count=1 --field applied_count=1 --field round=1 --field duration_s=1
reject test_out_of_range_confidence_fails_64 64 --event second_opinion --field feature=1 --field verdict=approve --field confidence=42 --field must_fix_count=1 --field applied_count=1 --field round=1 --field duration_s=1
reject test_malformed_field_fails_64 64 --event feature_done --field feature
reject test_duplicate_field_fails_64 64 --event feature_done --field feature=1 --field feature=2
reject test_backfill_source_without_flag_fails_64 64 --event feature_done --field feature=1 --backfill-source docs/x.md:1
reject test_backfilled_without_source_fails_64 64 --event feature_done --field feature=1 --backfilled
reject test_missing_event_is_usage_error 2 --field feature=1
reject test_unknown_argument_is_usage_error 2 --event feature_done --bogus

# A value-taking flag with NO value is a different branch from one with a WRONG
# value: `shift 2` on a one-argument tail shifts nothing, so an unguarded loop
# re-reads the same flag forever (and `--field` grows FIELDS until the process
# dies). `timeout` bounds it so a regression fails the suite instead of hanging
# CI. Reachable in practice: an empty shell variable collapses
# `--field "$X"` into a trailing `--field`.
no_value() { # name  args...
  local name="$1"; shift
  tmo 5 "$TOOL" "$@" >/dev/null 2>&1; local rc=$?
  if [[ "$rc" == 124 ]]; then bad "$name" "hung instead of exiting 2"; return; fi
  if [[ "$rc" != 2 ]]; then bad "$name" "wanted exit 2, got $rc"; return; fi
  if [[ "$(lines)" != "$before" ]]; then bad "$name" "log grew on a rejected event"; return; fi
  ok "$name"
}
no_value test_event_without_value_is_usage_error --event
no_value test_field_without_value_is_usage_error --event feature_done --field
no_value test_backfill_source_without_value_is_usage_error --event feature_done --field feature=1 --backfilled --backfill-source

# The one enum value that carries a space. It is documented in
# skills/review-loop/SKILL.md, so it must actually be emittable — a value that
# only survives when the caller quotes it is a trap the schema should catch.
accept() { # name  args...
  local name="$1"; shift
  local n0; n0="$(lines)"
  "$TOOL" "$@" >/dev/null 2>&1; local rc=$?
  if [[ "$rc" != 0 ]]; then bad "$name" "wanted exit 0, got $rc"; return; fi
  if [[ "$(lines)" == "$n0" ]]; then bad "$name" "accepted but appended nothing"; return; fi
  ok "$name"
}
accept test_auto_approved_valid --event auto_approved --field feature=099 --field stop=merge --field record=merge-docs --field pr=110
accept test_plan_approved_via_record --event plan_approved --field feature=099 --field rounds=1 --field via=record
accept test_gate_verdict_decision_records_optional --event gate_verdict --field feature=099 --field verdict=PASS --field acceptance=PASS --field non_goals=PASS --field doc_accuracy=PASS --field decision_records=PASS
before="$(lines)"
reject test_auto_approved_bad_stop_rejected 64 --event auto_approved --field feature=099 --field stop=deploy --field record=x
reject test_auto_approved_requires_record 64 --event auto_approved --field feature=099 --field stop=plan
reject test_gate_verdict_decision_records_bad_value_rejected 64 --event gate_verdict --field feature=099 --field verdict=PASS --field acceptance=PASS --field non_goals=PASS --field doc_accuracy=PASS --field decision_records=OK
accept test_action_enum_with_a_space_is_accepted \
  --event review_iteration --field feature=069 --field pr=70 --field iter=1 \
  --field verdict=REQUEST_CHANGES --field findings_count=3 --field threads_open=0 \
  --field 'action=autofix+push (conflict)'

# --- phased gate verdicts ---------------------------------------------------
# A non-final phase PASS must be distinguishable from a full PASS in telemetry,
# so gate_verdict carries an optional `phase`. See feature 071.
accept test_gate_verdict_accepts_phase \
  --event gate_verdict --field feature=071 --field verdict=PASS \
  --field acceptance=PASS --field non_goals=PASS --field doc_accuracy=PASS \
  --field phase=1/3
before="$(lines)"

# Each event's verdict enum is distinct — review_iteration must not accept the
# second-opinion vocabulary just because the field has the same name.
reject test_enums_are_per_event 64 --event review_iteration --field feature=1 --field pr=2 --field iter=1 --field verdict=approve --field findings_count=0 --field threads_open=0 --field action=stop

# --- spec-less PRs ------------------------------------------------------------
# /review-loop and /autofix run on any PR, including one with no spec. Their
# events take an optional `feature` so the run is recorded instead of dropped
# or tagged with an invented id. `pr` stays required: it is the only key left.
accept test_review_iteration_without_feature_is_accepted \
  --event review_iteration --field pr=110 --field iter=1 --field verdict=APPROVE \
  --field findings_count=0 --field threads_open=0 --field action=stop
accept test_autofix_applied_without_feature_is_accepted \
  --event autofix_applied --field pr=110 --field safe=3 --field risky=0 \
  --field deferred=0 --field threads_open=0 --field checks=PASS
accept test_stall_without_feature_is_accepted \
  --event stall --field pr=110 --field stage=REVIEW --field retry=review-loop-guard \
  --field reason=identical-findings
before="$(lines)"
reject test_autofix_applied_still_requires_pr 64 \
  --event autofix_applied --field safe=1 --field risky=0 --field deferred=0
reject test_review_iteration_still_requires_pr 64 \
  --event review_iteration --field iter=1 --field verdict=APPROVE \
  --field findings_count=0 --field threads_open=0 --field action=stop
# A backfilled review_iteration may omit `pr`; it must not also lose `feature`,
# or the row has no key at all. Backfill reads plan files, so it always has one.
reject test_backfilled_review_iteration_requires_feature 64 \
  --backfilled --backfill-source docs/x.md:1 --event review_iteration \
  --field iter=1 --field verdict=APPROVE --field action=stop

# --- PR queue events --------------------------------------------------------
# /pr-queue triages contributor PRs, which have no spec behind them. Its two
# events are keyed by `pr` and carry no `feature` — see the SCHEMA comment in
# emit.sh. Feature 078.
accept test_pr_triaged_minimal_is_accepted \
  --event pr_triaged --field pr=412 --field premise=SPECULATIVE \
  --field recommendation=HOLD_FOR_AUTHOR
accept test_pr_triaged_full_is_accepted \
  --event pr_triaged --field pr=412 --field premise=SPECULATIVE \
  --field recommendation=HOLD_FOR_AUTHOR --field real_lines=50 \
  --field reported_lines=7631 --field mechanical=crlf-conversion \
  --field ci_class=MECHANICAL --field base_behind=4 --field is_fork=true
# A feature, docs or dependency PR has no bug to reproduce. Without this value
# the "SPECULATIVE defaults to hold" rule would hold every non-bug PR.
accept test_pr_triaged_accepts_not_a_bug \
  --event pr_triaged --field pr=414 --field premise=NOT_A_BUG \
  --field recommendation=MERGE
before="$(lines)"

# The load-bearing case: `feature` must be rejected outright. Queue throughput
# and feature throughput share a stream but must never share a denominator, and
# once contributor PRs are counted as features nothing downstream can separate
# them again.
reject test_pr_triaged_rejects_feature_field 64 --event pr_triaged --field pr=1 --field premise=PLAUSIBLE --field recommendation=MERGE --field feature=078
reject test_pr_triaged_rejects_unknown_premise 64 --event pr_triaged --field pr=1 --field premise=MAYBE --field recommendation=MERGE
reject test_pr_triaged_rejects_unknown_ci_class 64 --event pr_triaged --field pr=1 --field premise=PLAUSIBLE --field recommendation=MERGE --field ci_class=RED

accept test_pr_landed_minimal_is_accepted \
  --event pr_landed --field pr=405 --field disposition=merged --field sha=f867293
accept test_pr_landed_accepts_hold_reason \
  --event pr_landed --field pr=413 --field disposition=held \
  --field hold_reason=speculative-premise
# The merge-queue path: gh pr merge enqueues rather than merges, so there is no
# SHA to record. `sha` is optional precisely so this call site need not invent one.
accept test_pr_landed_accepts_enqueued \
  --event pr_landed --field pr=406 --field disposition=enqueued
# The stacked-cascade path: a held or closed base PR removes its dependents from
# the run without any outward-facing write.
accept test_pr_landed_accepts_skipped \
  --event pr_landed --field pr=413 --field disposition=skipped \
  --field hold_reason=base-pr-held
before="$(lines)"

reject test_pr_landed_rejects_unknown_disposition 64 --event pr_landed --field pr=1 --field disposition=landed
reject test_pr_landed_rejects_feature_field 64 --event pr_landed --field pr=1 --field disposition=merged --field feature=078

# --- review-loop cost + autofix hardening (feature 086) ---------------------
# Durations and origin counts are measured, never estimated, so the schema's
# job is to make an impossible value unrecordable: a negative duration, a
# partial origin split, or a split that does not add up to findings_count.
RI=(--event review_iteration --field feature=086 --field pr=90 --field iter=2
    --field verdict=REQUEST_CHANGES --field threads_open=0 --field action=autofix+push)
accept test_review_iteration_accepts_cost_fields "${RI[@]}" --field findings_count=4 \
  --field review_s=120 --field autofix_s=300 --field ci_wait_s=600 \
  --field escalation_wait_s=7200 --field worker_tokens=85000 \
  --field origin_in_fix=2 --field origin_near_fix=1 --field origin_carried=0 --field origin_new=1
accept test_review_iteration_accepts_without_cost_fields "${RI[@]}" --field findings_count=4
accept test_autofix_accepts_hardening_counts --event autofix_applied --field feature=086 \
  --field pr=90 --field safe=0 --field risky=2 --field deferred=0 \
  --field risky_with_test=1 --field risky_without_test=1
# `risky` also counts user-resolved conflict hunks, which are not hardened.
accept test_autofix_accepts_hardening_below_risky --event autofix_applied --field feature=086 \
  --field pr=90 --field safe=0 --field risky=3 --field deferred=0 \
  --field risky_with_test=1 --field risky_without_test=1
before="$(lines)"

reject test_review_iteration_rejects_negative_duration 64 "${RI[@]}" --field findings_count=0 --field review_s=-1
reject test_review_iteration_rejects_non_int_origin 64 "${RI[@]}" --field findings_count=4 \
  --field origin_in_fix=2 --field origin_near_fix=1 --field origin_carried=0 --field origin_new=two
reject test_review_iteration_rejects_negative_origin 64 "${RI[@]}" --field findings_count=4 \
  --field origin_in_fix=5 --field origin_near_fix=0 --field origin_carried=0 --field origin_new=-1
reject test_review_iteration_rejects_partial_origin 64 "${RI[@]}" --field findings_count=4 --field origin_in_fix=4
reject test_review_iteration_rejects_origin_sum_mismatch 64 "${RI[@]}" --field findings_count=4 \
  --field origin_in_fix=1 --field origin_near_fix=1 --field origin_carried=0 --field origin_new=1
reject test_autofix_rejects_hardening_over_risky 64 --event autofix_applied --field feature=086 \
  --field pr=90 --field safe=0 --field risky=2 --field deferred=0 \
  --field risky_with_test=2 --field risky_without_test=1
reject test_autofix_rejects_partial_hardening 64 --event autofix_applied --field feature=086 \
  --field pr=90 --field safe=0 --field risky=2 --field deferred=0 --field risky_with_test=1
# A backfilled row may omit findings_count; the group check must still exit 64
# with a message rather than crash on the missing key.
err="$("$TOOL" --backfilled --backfill-source docs/x.md:1 --event review_iteration \
  --field feature=086 --field iter=2 --field verdict=COMMENT --field action=stop \
  --field origin_in_fix=1 --field origin_near_fix=0 --field origin_carried=0 --field origin_new=0 2>&1 >/dev/null)"; rc=$?
if [[ "$rc" == 64 && "$err" != *Traceback* && "$(lines)" == "$before" ]]; then
  ok test_review_iteration_rejects_origin_without_findings_count_backfilled
else
  bad test_review_iteration_rejects_origin_without_findings_count_backfilled "rc=$rc err=$err"
fi

# --- backfill marking -------------------------------------------------------
out="$("$TOOL" --event gate_verdict --field feature=011 --field verdict=PASS \
        --field acceptance=PASS --field non_goals=PASS --field doc_accuracy=PASS \
        --backfilled --backfill-source 'docs/exec-plans/completed/011-x.md:461' --dry-run 2>&1)"
if grep -q '"backfilled": true' <<<"$out" && grep -q '011-x.md:461' <<<"$out"; then
  ok test_backfilled_rows_are_marked
else
  bad test_backfilled_rows_are_marked "$out"
fi
eq test_dry_run_writes_nothing "$before" "$(lines)"

# --- isolation --------------------------------------------------------------
if [[ -f "$HIVESMITH_HOME/telemetry/agent-events.jsonl" ]]; then
  bad test_does_not_write_agent_events_jsonl "hs-metric wrote to the hook stream"
else
  ok test_does_not_write_agent_events_jsonl
fi

ALT="$(mktemp -d)"
HIVESMITH_HOME="$ALT" "$TOOL" --event feature_done --field feature=1 >/dev/null 2>&1
if [[ -f "$ALT/telemetry/pipeline-events.jsonl" ]]; then
  ok test_respects_hivesmith_home
else
  bad test_respects_hivesmith_home "no log under the overridden home"
fi
rm -rf "$ALT"

# --- concurrency ------------------------------------------------------------
: > "$LOG"
for i in $(seq 1 20); do
  "$TOOL" --event stage_transition --field "feature=$i" --field from=PLAN --field to=IMPLEMENT >/dev/null 2>&1 &
done
wait
eq test_concurrent_writers_produce_20_lines 20 "$(lines)"
if python3 -c '
import json,sys
for ln in open(sys.argv[1]):
    json.loads(ln)
' "$LOG" 2>/dev/null; then
  ok test_concurrent_lines_are_all_intact
else
  bad test_concurrent_lines_are_all_intact "interleaved write corrupted a line"
fi

echo
if [[ "$FAIL" -gt 0 ]]; then
  echo "RESULT: FAIL reason=checks-failed failed=$FAIL passed=$PASS"
  exit 1
fi
echo "RESULT: PASS checks=$PASS"
