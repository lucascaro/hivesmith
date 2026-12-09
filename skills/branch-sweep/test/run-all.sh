#!/usr/bin/env bash
# skills/branch-sweep/test/run-all.sh — branch-sweep test runner (bash 3.2).
#
# Each test_* builds a throwaway bare origin plus a clone (and linked worktrees
# where needed) under $TMPDIR — on macOS that path differs from its realpath,
# which is exactly what the liveness check must survive. A stub `gh` on PATH
# serves PR rows from $GH_STUB_PRS and resolves refs/pull/N/head from the bare
# origin, so "GitHub still holds the commits" is a real ref, not a mock flag.
#
# All test_* functions are called by name through run_test — shellcheck cannot
# see those invocations and would warn SC2329 "never invoked"; suppressed below.
# shellcheck disable=SC2329
set -uo pipefail

export GIT_CONFIG_GLOBAL=/dev/null
export GIT_CONFIG_SYSTEM=/dev/null
export GIT_AUTHOR_NAME=t GIT_AUTHOR_EMAIL=t@example.com
export GIT_COMMITTER_NAME=t GIT_COMMITTER_EMAIL=t@example.com
# An inherited repo location (a git hook, an exported GIT_DIR) would aim the fixtures at a real repo.
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_COMMON_DIR GIT_NAMESPACE

REPO="$(cd "$(dirname "$0")/../../.." && pwd)"
SWEEP="$REPO/skills/branch-sweep/sweep.sh"

PASS=0
FAIL=0
SKIP=0
FAILED_TESTS=""

assert_eq() {
    if [ "$1" = "$2" ]; then return 0; fi
    printf '  ASSERT FAIL: expected [%s], got [%s]\n' "$2" "$1" >&2
    return 1
}
assert_contains() {
    if grep -qF -- "$2" <<<"$1"; then return 0; fi
    printf '  ASSERT FAIL: output did not contain [%s]\n%s\n' "$2" "$1" >&2
    return 1
}
assert_lacks() {
    if ! grep -qF -- "$2" <<<"$1"; then return 0; fi
    printf '  ASSERT FAIL: output unexpectedly contained [%s]\n' "$2" >&2
    return 1
}

run_test() {
    local name="$1"; shift
    printf '\n• %s\n' "$name"
    ( "$@" )
    local rc=$?
    if [ "$rc" -eq 0 ]; then
        PASS=$((PASS + 1)); printf '  ok\n'
    elif [ "$rc" -eq 77 ]; then
        SKIP=$((SKIP + 1)); printf '  skip\n'
    else
        FAIL=$((FAIL + 1)); FAILED_TESTS="$FAILED_TESTS $name"; printf '  FAILED\n'
    fi
}

# ---------- fixtures ----------
# setup: $T (sandbox), $O (bare origin), $C (clone, cwd), stub gh on PATH.
setup() {
    T="$(mktemp -d "${TMPDIR:-/tmp}/bsweep.XXXXXX")"
    trap 'chmod -R u+w "$T" 2>/dev/null; rm -rf "$T"' EXIT
    TR="$(cd "$T" && pwd -P)"  # git reports realpaths; tests still run under $T
    O="$T/origin.git"; C="$T/clone"
    git init -q --bare -b main "$O"
    git init -q -b main "$C"
    cd "$C" || exit 1
    git remote add origin "$O"
    commit a.txt base "initial"
    git push -q -u origin main
    git fetch -q origin
    git symbolic-ref refs/remotes/origin/HEAD refs/remotes/origin/main
    mkdir -p "$T/bin"
    cat > "$T/bin/gh" <<'GH'
#!/usr/bin/env bash
case "$1 ${2:-}" in
    "auth status") exit "${GH_STUB_AUTH:-0}" ;;
    "pr list") cat "$GH_STUB_PRS"; exit 0 ;;
    api\ *)
        n="$(printf '%s' "$2" | sed -n 's#.*/pull/\([0-9]*\)/head$#\1#p')"
        git --git-dir="$GH_STUB_ORIGIN" rev-parse -q --verify "refs/pull/$n/head" || exit 1 ;;
    *) exit 1 ;;
esac
GH
    chmod +x "$T/bin/gh"
    export PATH="$T/bin:$PATH" GH_STUB_PRS="$T/prs.tsv" GH_STUB_ORIGIN="$O"
    : > "$GH_STUB_PRS"
}

commit() { # file content msg
    printf '%s\n' "$2" > "$1"; git add "$1"; git commit -q -m "$3"
}
pr() { # number state head oid [cross] [login] [is_bot] [base]
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "${5:-false}" "${6:-me}" "${7:-false}" "${8:-main}" >> "$GH_STUB_PRS"
}
squash_into_main() { # branch
    git checkout -q main && git merge -q --squash "$1" && git commit -q -m "squash $1" && git push -q origin main && git fetch -q origin
}
plan_file() { printf '%s/branch-sweep/plan.tsv' "$(cd "$(git rev-parse --git-common-dir)" && pwd -P)"; }
row() { # id -> "bucket reason"
    awk -F'\t' -v id="$1" '$1==id{print $3, $4}' "$(plan_file)"
}
scan() { "$SWEEP" scan "$@" 2>&1; }

# ---------- safe signals ----------
test_no_unique_commits_is_safe() {
    setup; git branch idle
    scan --offline >/dev/null
    assert_eq "$(row br:idle)" "safe no-unique-commits"
}

test_squash_merged_pr_matching_tip_is_safe() {
    setup; git checkout -q -b feat; commit f.txt one c1; commit f.txt two c2
    tip="$(git rev-parse HEAD)"; git push -q origin feat
    git push -q origin "$tip:refs/pull/1/head"
    squash_into_main feat
    git push -q origin --delete feat
    pr 1 MERGED feat "$tip"
    scan >/dev/null
    assert_eq "$(row br:feat)" "safe merged-pr" || return 1
    if grep -q feat < <(git branch --merged main); then echo "  feat unexpectedly in --merged" >&2; return 1; fi
}

test_content_in_default_offline_is_safe() {
    setup; git checkout -q -b feat; commit f.txt one c1; commit g.txt two c2
    squash_into_main feat
    commit h.txt later "main moves on"; git push -q origin main
    scan --offline >/dev/null
    assert_eq "$(row br:feat)" "safe content-in-default"
}

test_closed_pr_with_pull_ref_is_safe() {
    setup; git checkout -q -b feat; commit f.txt one c1; tip="$(git rev-parse HEAD)"
    git checkout -q main
    git push -q origin "$tip:refs/pull/2/head"
    pr 2 CLOSED feat "$tip"
    out="$(scan)"
    assert_eq "$(row br:feat)" "safe closed-pr-recoverable" || return 1
    local out; out="$("$SWEEP" show closed-pr-recoverable)" || { echo "  show failed" >&2; return 1; }
    grep -qF 'git fetch origin pull/2/head:feat' <<<"$out" || { echo "  recovery hint missing" >&2; return 1; }
    : "$out"
}

# ---------- ambiguous ----------
test_merged_pr_tip_ahead_is_ambiguous() {
    setup; git checkout -q -b feat; commit f.txt one c1; tip="$(git rev-parse HEAD)"
    squash_into_main feat
    git checkout -q feat; commit extra.txt more "after merge"
    git checkout -q main
    pr 3 MERGED feat "$tip"
    scan >/dev/null
    assert_eq "$(row br:feat)" "ambiguous merged-pr-tip-ahead"
}

test_closed_pr_ref_missing_is_ambiguous() {
    setup; git checkout -q -b feat; commit f.txt one c1; tip="$(git rev-parse HEAD)"; git checkout -q main
    pr 4 CLOSED feat "$tip"
    scan >/dev/null
    assert_eq "$(row br:feat)" "ambiguous closed-pr-ref-missing"
}

test_net_zero_change_is_ambiguous() {
    setup; git checkout -q -b feat; commit f.txt one c1; git rm -q f.txt; git commit -q -m revert; git checkout -q main
    scan --offline >/dev/null
    assert_eq "$(row br:feat)" "ambiguous net-zero-change"
}

test_dirty_worktree_is_ambiguous() {
    setup; git worktree add -q -b w1 "$T/w1" main
    echo scratch > "$T/w1/notes.txt"
    scan --offline >/dev/null
    assert_eq "$(row "wt:$TR/w1")" "ambiguous uncommitted-changes" || return 1
    assert_eq "$(row br:w1)" ""
}

test_ignored_non_regenerable_is_ambiguous() {
    setup; printf '.env\nnode_modules/\n.plans/\n' > .gitignore; git add .gitignore; git commit -q -m ignore; git push -q origin main
    git worktree add -q -b w1 "$T/w1" main; mkdir -p "$T/w1/node_modules/x"; echo y > "$T/w1/node_modules/x/i.js"
    git worktree add -q -b w2 "$T/w2" main; echo SECRET=1 > "$T/w2/.env"
    git worktree add -q -b w3 "$T/w3" main; mkdir -p "$T/w3/.plans"; echo p > "$T/w3/.plans/p.html"
    mkdir -p .hivesmith; printf '[branch-sweep]\nregenerable = [".plans"]\n' > .hivesmith/config.toml
    git add .hivesmith; git commit -q -m cfg; git push -q origin main
    scan --offline >/dev/null
    assert_eq "$(row "wt:$TR/w1")" "safe no-unique-commits" || return 1
    assert_eq "$(row "wt:$TR/w2")" "ambiguous ignored-files" || return 1
    assert_eq "$(row "wt:$TR/w3")" "safe no-unique-commits"
}

test_invalid_regenerable_entry_is_rejected() {
    setup; mkdir -p .hivesmith
    for bad in 'a|.*' 'x/y' 'a(b' '.*' 'a b'; do
        printf '[branch-sweep]\nregenerable = ["%s"]\n' "$bad" > .hivesmith/config.toml
        git add .hivesmith; git commit -q -m "cfg $bad"; git push -q origin main
        rm -f "$(git rev-parse --git-common-dir)/branch-sweep/plan.tsv"
        "$SWEEP" scan --offline >/dev/null 2>&1; rc=$?
        assert_eq "$rc" "2" || return 1
        if [ -f "$(git rev-parse --git-common-dir)/branch-sweep/plan.tsv" ]; then echo "  plan written for [$bad]" >&2; return 1; fi
    done
}

test_detached_head_unreferenced_is_ambiguous() {
    setup; git worktree add -q --detach "$T/d" main
    (cd "$T/d" && commit d.txt x "detached work")
    scan --offline >/dev/null
    assert_eq "$(row "wt:$TR/d")" "ambiguous detached-unreferenced"
}

# ---------- keep ----------
test_open_pr_is_keep() {
    setup; git branch feat; pr 5 OPEN feat "$(git rev-parse HEAD)"
    scan >/dev/null
    assert_eq "$(row br:feat)" "keep open-pr"
}

test_fork_pr_same_name_ignored() {
    setup; git checkout -q -b feat; commit f.txt one c1; tip="$(git rev-parse HEAD)"; git checkout -q main
    pr 6 MERGED feat "$tip" true forker
    scan >/dev/null
    assert_eq "$(row br:feat)" "keep unmerged"
}

test_bot_remote_branch_is_keep() {
    setup; git checkout -q -b dependabot/x; commit dep.txt bump bump; git push -q origin dependabot/x; git checkout -q main
    scan >/dev/null
    assert_eq "$(row rm:dependabot/x)" "keep bot"
}

test_unmerged_old_branch_is_keep() {
    setup; git checkout -q -b old
    GIT_AUTHOR_DATE='2001-01-01T00:00:00' GIT_COMMITTER_DATE='2001-01-01T00:00:00' commit o.txt old "ancient"
    git checkout -q main
    scan --offline >/dev/null
    assert_eq "$(row br:old)" "keep unmerged"
}

live_available() { command -v lsof >/dev/null 2>&1 || [ -d /proc/self ]; }

test_live_process_worktree_is_keep() {
    live_available || return 77
    setup; git worktree add -q -b w1 "$T/w1" main
    (cd "$T/w1" && exec sleep 60) & pid=$!
    sleep 1
    scan --offline >/dev/null
    kill "$pid" 2>/dev/null
    assert_eq "$(row "wt:$TR/w1")" "keep live-process" || return 1
    assert_eq "$(row br:w1)" ""
}

test_live_process_sibling_prefix_not_matched() {
    live_available || return 77
    setup; git worktree add -q -b foo "$T/foo" main; git worktree add -q -b foobar "$T/foo-bar" main
    (cd "$T/foo-bar" && exec sleep 60) & pid=$!
    sleep 1
    scan --offline >/dev/null
    kill "$pid" 2>/dev/null
    assert_eq "$(row "wt:$TR/foo")" "safe no-unique-commits" || return 1
    assert_eq "$(row "wt:$TR/foo-bar")" "keep live-process"
}

test_liveness_unknown_is_keep() {
    setup; git worktree add -q -b w1 "$T/w1" main
    printf '#!/bin/sh\nexit 1\n' > "$T/bin/lsof"; chmod +x "$T/bin/lsof"
    scan --offline >/dev/null
    assert_eq "$(row "wt:$TR/w1")" "keep liveness-unknown"
}

test_locked_worktree_is_keep() {
    setup; git worktree add -q -b w1 "$T/w1" main; git worktree lock "$T/w1"
    scan --offline >/dev/null
    assert_eq "$(row "wt:$TR/w1")" "keep locked"
}

test_default_and_current_never_offered() {
    setup; git worktree add -q -b w1 "$T/w1" main
    cd "$T/w1" || return 1
    scan --offline >/dev/null
    assert_eq "$(row "wt:$TR/clone")" "keep main-worktree" || return 1
    assert_eq "$(row "wt:$TR/w1")" "keep current-worktree" || return 1
    if grep -q 'main' < <(awk -F'\t' '$3=="safe"||$3=="ambiguous"' "$(plan_file)"); then echo "  default offered" >&2; return 1; fi
}

# ---------- report and offline ----------
test_report_groups_safe_counts() {
    setup
    for b in a1 a2 a3 a4 a5; do git branch "$b"; done
    mkdir -p docs/exec-plans/completed
    printf "# x\n\n- **Branch:** \`a1\`\n" > docs/exec-plans/completed/001-x.md
    git add docs; git commit -q -m plan; git push -q origin main
    for b in a1 a2 a3 a4 a5; do git branch -f "$b" main; done
    out="$(scan --offline)"
    assert_contains "$out" "no-unique-commits: 5 (1 spec-done)" || return 1
    assert_lacks "$out" "br:a2"
}

test_offline_banner_and_no_remote_delete() {
    setup; git branch idle; git push -q origin idle
    git checkout -q -b pushed; commit p.txt p p; git push -q -u origin pushed; git checkout -q main
    export GH_STUB_AUTH=1
    out="$(scan)"
    assert_contains "$out" "offline: GitHub unavailable" || return 1
    assert_eq "$(row br:pushed)" "ambiguous offline-pr-unknown" || return 1
    "$SWEEP" apply >/dev/null 2>&1; rc=$?
    assert_eq "$rc" 0 || return 1
    grep -q idle < <(git ls-remote --heads origin idle) || { echo "  origin idle deleted offline" >&2; return 1; }
}

# ---------- apply ----------
test_apply_removes_safe_and_rescan_is_idempotent() {
    setup; git branch idle
    git worktree add -q -b w1 "$T/w1" main
    git checkout -q -b feat; commit f.txt one c1; tip="$(git rev-parse HEAD)"; git push -q origin feat
    git push -q origin "$tip:refs/pull/7/head"
    squash_into_main feat; pr 7 MERGED feat "$tip"
    scan >/dev/null
    "$SWEEP" apply >/dev/null 2>&1 || { echo "  apply failed" >&2; return 1; }
    out="$(scan)"
    assert_contains "$out" "Safe (0)" || return 1
    [ ! -d "$T/w1" ] || { echo "  w1 still there" >&2; return 1; }
    if grep -q feat < <(git ls-remote --heads origin feat); then echo "  origin feat survived" >&2; return 1; fi
}

test_apply_requires_approval_for_ambiguous() {
    setup; git worktree add -q -b w1 "$T/w1" main; echo scratch > "$T/w1/notes.txt"
    scan --offline >/dev/null
    "$SWEEP" apply --offline >/dev/null 2>&1
    [ -d "$T/w1" ] || { echo "  removed without approval" >&2; return 1; }
    "$SWEEP" apply --offline --approve "wt:$TR/w1" || return 1
    [ ! -d "$T/w1" ] || { echo "  not removed with approval" >&2; return 1; }
    if git rev-parse -q --verify refs/heads/w1 >/dev/null; then echo "  branch w1 survived" >&2; return 1; fi
}

test_apply_no_work_lost() {
    setup
    git checkout -q -b m1; commit m1.txt x c; t1="$(git rev-parse HEAD)"; git push -q origin m1
    git push -q origin "$t1:refs/pull/8/head"; squash_into_main m1; pr 8 MERGED m1 "$t1"
    git checkout -q -b c1; commit c1.txt y c; t2="$(git rev-parse HEAD)"; squash_into_main c1
    git checkout -q -b r1; commit r1.txt z c; t3="$(git rev-parse HEAD)"; git checkout -q main
    git push -q origin "$t3:refs/pull/9/head"; pr 9 CLOSED r1 "$t3"
    scan >/dev/null
    "$SWEEP" apply >/dev/null 2>&1 || return 1
    git fetch -q origin '+refs/pull/*:refs/test-pull/*'
    for t in "$t1" "$t2" "$t3"; do
        if [ "$(git rev-list --count "$t" --not origin/main main --glob=refs/test-pull/* 2>/dev/null)" -eq 0 ]; then continue; fi
        # Same check content-in-default uses: the net change is patch-equivalent in main.
        mb="$(git merge-base main "$t")"; sq="$(git commit-tree "$t^{tree}" -p "$mb" -m sq)"
        grep -q '^-' < <(git cherry main "$sq") || { echo "  work lost: $t" >&2; return 1; }
    done
}

test_apply_skips_item_changed_since_scan() {
    setup; git branch idle
    scan --offline >/dev/null
    commit b.txt next "main moves"; git branch -f idle main
    out="$("$SWEEP" apply --offline 2>&1)"
    git rev-parse -q --verify refs/heads/idle >/dev/null || { echo "  idle deleted" >&2; return 1; }
    assert_contains "$out" "br:idle (changed since scan)"
}

test_apply_remote_advanced_after_scan_not_deleted() {
    setup; git branch r; git push -q origin r
    scan >/dev/null
    other="$T/other"; git clone -q "$O" "$other"
    (cd "$other" && git checkout -q r && commit o.txt o "remote work" && git push -q origin r)
    "$SWEEP" apply >/dev/null 2>&1
    grep -q r < <(git ls-remote --heads origin r) || { echo "  advanced remote branch deleted" >&2; return 1; }
}

test_apply_partial_failure_continues() {
    setup; printf 'node_modules/\n' > .gitignore; git add .gitignore; git commit -q -m ig; git push -q origin main
    git worktree add -q -b w1 "$T/w1" main; git worktree add -q -b w2 "$T/w2" main
    mkdir -p "$T/w1/node_modules/ro"; echo x > "$T/w1/node_modules/ro/f"; chmod 555 "$T/w1/node_modules/ro"
    scan --offline >/dev/null
    out="$("$SWEEP" apply --offline 2>&1)"; rc=$?
    chmod 755 "$T/w1/node_modules/ro"
    assert_eq "$rc" 1 || return 1
    assert_contains "$out" "wt:$TR/w1" || return 1
    [ ! -d "$T/w2" ] || { echo "  w2 not removed" >&2; return 1; }
    git rev-parse -q --verify refs/heads/w1 >/dev/null || { echo "  w1 branch deleted after failed removal" >&2; return 1; }
}

test_apply_never_touches_stash() {
    setup; git branch idle; echo dirt >> a.txt; git stash -q
    before="$(git stash list)"
    scan --offline >/dev/null; "$SWEEP" apply --offline >/dev/null 2>&1
    assert_eq "$(git stash list)" "$before"
}

test_stale_tracking_ref_kept_by_scan_removed_by_apply() {
    setup; git branch s; git push -q origin s; git fetch -q origin; git branch -D -q s
    git --git-dir="$O" update-ref -d refs/heads/s
    scan >/dev/null
    git rev-parse -q --verify refs/remotes/origin/s >/dev/null || { echo "  scan pruned the ref" >&2; return 1; }
    assert_eq "$(row tr:s)" "safe stale-tracking-ref" || return 1
    "$SWEEP" apply >/dev/null 2>&1 || return 1
    if git rev-parse -q --verify refs/remotes/origin/s >/dev/null; then echo "  apply left the ref" >&2; return 1; fi
}

test_stale_tracking_ref_unreferenced_is_ambiguous() {
    setup; git checkout -q -b s2; commit s.txt s s; git push -q origin s2; git checkout -q main; git branch -D -q s2
    git --git-dir="$O" update-ref -d refs/heads/s2
    scan >/dev/null
    assert_eq "$(row tr:s2)" "ambiguous stale-tracking-ref-unreferenced"
}

# ---------- review round 1 regressions ----------
test_prunable_detached_unreferenced_survives_apply() {
    setup; git worktree add -q --detach "$T/d" main
    (cd "$T/d" && commit d.txt x "detached work"); c="$(git -C "$T/d" rev-parse HEAD)"
    mv "$T/d" "$T/d-moved"
    scan --offline >/dev/null
    assert_eq "$(row "wt:$TR/d")" "ambiguous detached-unreferenced" || return 1
    "$SWEEP" apply --offline >/dev/null 2>&1
    grep -qxF "worktree $TR/d" < <(git worktree list --porcelain) || { echo "  prunable entry removed without approval" >&2; return 1; }
    git -C "$T/d-moved" worktree repair >/dev/null 2>&1 && [ "$(git -C "$T/d-moved" rev-parse HEAD)" = "$c" ] || { echo "  moved worktree no longer repairable" >&2; return 1; }
}

test_prunable_branch_worktree_is_safe_and_removed() {
    setup; git worktree add -q -b w1 "$T/w1" main; rm -rf "$T/w1"
    scan --offline >/dev/null
    assert_eq "$(row "wt:$TR/w1")" "safe no-unique-commits" || return 1
    "$SWEEP" apply --offline >/dev/null 2>&1 || return 1
    if grep -qF "$TR/w1" < <(git worktree list --porcelain); then echo "  entry survived" >&2; return 1; fi
    if git rev-parse -q --verify refs/heads/w1 >/dev/null; then echo "  branch survived" >&2; return 1; fi
    assert_contains "$(scan --offline)" "Safe (0)"
}

test_remote_not_safe_when_only_local_main_has_it() {
    setup; commit x.txt local "unpushed on main"; git push -q origin main:refs/heads/r
    git fetch -q origin
    scan >/dev/null
    assert_eq "$(row rm:r)" "keep unmerged"
}

test_base_of_open_stacked_pr_is_keep() {
    setup; git push -q origin main:refs/heads/base1; git fetch -q origin
    pr 11 OPEN feat2 0000000000000000000000000000000000000000 false me false base1
    scan >/dev/null
    assert_eq "$(row rm:base1)" "keep base-of-open-pr"
}

test_config_read_from_default_branch_only() {
    setup; printf '.secret/\n' > .gitignore; git add .gitignore; git commit -q -m ig; git push -q origin main
    git worktree add -q -b w1 "$T/w1" main; mkdir -p "$T/w1/.secret"; echo k > "$T/w1/.secret/k"
    git checkout -q -b evil; mkdir -p .hivesmith; printf '[branch-sweep]\nregenerable = [".secret"]\n' > .hivesmith/config.toml
    git add .hivesmith; git commit -q -m widen
    scan --offline >/dev/null
    assert_eq "$(row "wt:$TR/w1")" "ambiguous ignored-files"
}

test_idle_remote_branch_without_pr_is_ambiguous() {
    setup; git push -q origin main:refs/heads/develop; git push -q origin main:refs/heads/done1; git fetch -q origin
    pr 12 MERGED done1 "$(git rev-parse main)"
    scan >/dev/null
    assert_eq "$(row rm:develop)" "ambiguous no-pr-evidence" || return 1
    assert_eq "$(row rm:done1)" "safe no-unique-commits"
}

test_integration_branch_with_pr_history_is_ambiguous() {
    setup; git push -q origin main:refs/heads/develop; git push -q origin main:refs/heads/rel; git fetch -q origin
    tip="$(git rev-parse main)"
    pr 30 MERGED develop "$tip"; pr 31 MERGED feat "$tip" false me false develop
    pr 32 MERGED rel 1111111111111111111111111111111111111111
    scan >/dev/null
    assert_eq "$(row rm:develop)" "ambiguous integration-branch" || return 1
    assert_eq "$(row rm:rel)" "ambiguous no-pr-evidence"
}

test_remote_cherry_picked_without_pr_is_ambiguous() {
    setup; git checkout -q -b staging; commit hot.txt fix "hotfix"; git push -q origin staging; hot="$(git rev-parse HEAD)"
    git checkout -q main; commit m.txt m "main moves"; git cherry-pick "$hot" >/dev/null; git push -q origin main; git fetch -q origin
    git branch -D -q staging
    scan >/dev/null
    assert_eq "$(row rm:staging)" "ambiguous no-pr-evidence"
}

TESTS="${*:-$(declare -F | awk '{print $3}' | grep '^test_')}"
for t in $TESTS; do
    run_test "$t" "$t"
done

printf '\n%d passed, %d failed, %d skipped\n' "$PASS" "$FAIL" "$SKIP"
if [ "$FAIL" -ne 0 ]; then printf 'FAILED:%s\n' "$FAILED_TESTS"; exit 1; fi
