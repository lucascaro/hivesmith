#!/usr/bin/env bash
# sweep.sh — classify and clean up finished worktrees and branches (branch-sweep skill).
set -euo pipefail

# Usage:
#   sweep.sh scan [--offline]              classify everything, write the plan, print the report
#   sweep.sh show <reason> [--offline]     list the safe items for one reason (reads the plan)
#   sweep.sh apply [--offline] [--approve <id>]...
#                                          re-scan, then remove every unchanged safe item plus
#                                          each approved ambiguous item; never touches stash
#
# Buckets: safe (removed on one confirmation), ambiguous (per-item approval; removing
# it would lose something), keep (never offered), report (listed, never removed).
# Every delete is a compare-and-swap against the sha the scan classified.
# Bash 3.2 compatible: no associative arrays, no mapfile, no empty "${arr[@]}".

die() { printf 'branch-sweep: %s\n' "$*" >&2; exit 2; }

# Regenerable ignored directories. A path component that matches one of these, at any
# depth, is safe to delete with its worktree. Any other ignored file is listed.
REGEN_RE='(^|/)(node_modules|dist|build|\.next|target|\.venv|__pycache__|coverage|graphify-out)(/|$)'
PR_LIMIT=1000

CMD="${1:-}"; [ -n "$CMD" ] && shift
OFFLINE=0
APPROVE=""
SHOW_REASON=""
while [ $# -gt 0 ]; do
    case "$1" in
        --offline) OFFLINE=1 ;;
        --approve) [ $# -ge 2 ] || die "--approve needs an item id"; APPROVE="${APPROVE}$2
"; shift ;;
        -*) die "unknown flag: $1" ;;
        *) [ "$CMD" = show ] && [ -z "$SHOW_REASON" ] || die "unexpected argument: $1"; SHOW_REASON="$1" ;;
    esac
    shift
done
case "$CMD" in scan|show|apply) ;; *) die "usage: sweep.sh scan|show <reason>|apply [--offline] [--approve <id>]..." ;; esac

git rev-parse --git-dir >/dev/null 2>&1 || die "not inside a git repository"
COMMON="$(cd "$(git rev-parse --git-common-dir)" && pwd -P)"
OBJECTS="$COMMON/objects"
PLAN_DIR="$COMMON/branch-sweep"
PLAN="$PLAN_DIR/plan.tsv"
CUR_WT="$(cd "$(git rev-parse --show-toplevel)" && pwd -P)"
TOP="$(git rev-parse --show-toplevel)"
cd "$TOP"

SCRATCH="$(mktemp -d)"
trap 'rm -rf "$SCRATCH"' EXIT
mkdir -p "$SCRATCH/objects"

# ---------- default branch ----------
DEFAULT=""
if ref="$(git symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)"; then
    DEFAULT="${ref#refs/remotes/origin/}"
fi
if [ -z "$DEFAULT" ]; then
    for cand in main master; do
        if git rev-parse -q --verify "refs/remotes/origin/$cand" >/dev/null || git rev-parse -q --verify "refs/heads/$cand" >/dev/null; then
            DEFAULT="$cand"; break
        fi
    done
fi
[ -n "$DEFAULT" ] || die "cannot determine the default branch"

# ---------- online check + remote state ----------
GH_STATE="offline"
PRS=""            # TSV: number state head oid cross login is_bot
REMOTE_HEADS=""   # TSV: sha name   (live on origin)
if [ "$OFFLINE" -eq 0 ] && git remote get-url origin >/dev/null 2>&1 \
    && command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1 \
    && git fetch --quiet origin 2>/dev/null \
    && REMOTE_HEADS="$(git ls-remote --heads origin 2>/dev/null | sed 's#refs/heads/##')" \
    && PRS="$(gh pr list --state all --limit "$PR_LIMIT" \
        --json number,state,headRefName,headRefOid,isCrossRepository,author,baseRefName \
        --jq '.[] | [.number, .state, .headRefName, .headRefOid, .isCrossRepository, .author.login, .author.is_bot, .baseRefName] | @tsv' 2>/dev/null)"; then
    GH_STATE="online"
fi
PR_TRUNCATED=0
if [ "$GH_STATE" = online ] && [ -n "$PRS" ] && [ "$(printf '%s\n' "$PRS" | wc -l | tr -d ' ')" -ge "$PR_LIMIT" ]; then
    # ponytail: one capped PR listing. Past the cap, local branches fall back to the squash check and remote ones stay ambiguous (no-pr-evidence); missed PRs only ever fail safe.
    PR_TRUNCATED=1
fi

DEF_REFS=""
for r in "refs/remotes/origin/$DEFAULT" "refs/heads/$DEFAULT"; do
    if git rev-parse -q --verify "$r" >/dev/null; then DEF_REFS="$DEF_REFS $r"; fi
done
[ -n "$DEF_REFS" ] || die "default branch $DEFAULT has no ref"
# shellcheck disable=SC2086
DEF_UP="$(set -- $DEF_REFS; printf '%s' "$1")"

# Per-repo additions: .hivesmith/config.toml on the DEFAULT branch, never the checked-out
# one, so an untrusted branch cannot widen what gets deleted without asking.
#   [branch-sweep]
#   regenerable = [".rendered", ".plans"]
# Each entry is one path-component name. Anything outside [A-Za-z0-9._-] is rejected.
CONFIG="$DEF_UP:.hivesmith/config.toml"
if cfg="$(git show "$CONFIG" 2>/dev/null)"; then
    extra="$(printf '%s\n' "$cfg" | awk '
        /^[[:space:]]*\[/ { sec = ($0 ~ /^[[:space:]]*\[branch-sweep\][[:space:]]*$/) ; next }
        sec && /^[[:space:]]*regenerable[[:space:]]*=/ { sub(/^[^=]*=/, ""); print }
    ' | grep -oE '"[^"]*"' | tr -d '"' || true)"
    # One entry per line, read verbatim: no word splitting, no glob expansion.
    while IFS= read -r name; do
        [ -n "$extra" ] || break
        case "$name" in *[!A-Za-z0-9._-]*|'') die "invalid [branch-sweep] regenerable entry in $CONFIG: $name" ;; esac
        REGEN_RE="${REGEN_RE%%)(/|\$)}|$(printf '%s' "$name" | sed 's/\./\\./g'))(/|\$)"
    done <<EOF
$extra
EOF
fi

# ---------- spec-done notes (read from the default branch) ----------
DONE_BRANCHES="$(git grep -h '^- \*\*Branch:\*\*' "$DEF_UP" -- 'docs/exec-plans/completed/*.md' 2>/dev/null \
    | sed -e 's/^[^:]*:\*\* *//' -e 's/`//g' -e 's/ .*//' || true)"
DONE_PRS=""
for f in $(git grep -l '^stage: DONE' "$DEF_UP" -- 'docs/product-specs/*.md' 2>/dev/null | sed "s#^$DEF_UP:##" || true); do
    n="$(git show "$DEF_UP:$f" 2>/dev/null | sed -n 's/^pr: *\([0-9][0-9]*\).*/\1/p' | sed -n 1p)"
    if [ -n "$n" ]; then DONE_PRS="$DONE_PRS $n "; fi
done

# ---------- liveness: canonical cwd of every visible process ----------
LIVE_OK=1
CWDS=""
if command -v lsof >/dev/null 2>&1; then
    CWDS="$(lsof -a -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' || true)"
    [ -n "$CWDS" ] || LIVE_OK=0
elif [ -d /proc/self ]; then
    for p in /proc/[0-9]*/cwd; do
        c="$(readlink "$p" 2>/dev/null || true)"
        if [ -n "$c" ]; then CWDS="$CWDS$c
"; fi
    done
    [ -n "$CWDS" ] || LIVE_OK=0
else
    LIVE_OK=0
fi

is_live() { # $1 = canonical worktree path
    printf '%s\n' "$CWDS" | awk -v p="$1" 'BEGIN{r=1} $0==p || index($0, p "/")==1 {r=0; exit} END{exit r}'
}

# ---------- helpers ----------
clean() { printf '%s' "$*" | tr '\t\n' '  ' | sed 's/  *$//'; }

REMOTE_ITEM=0            # 1 while classifying an origin branch
UNIQ_REFS="$DEF_REFS"   # what counts as "in the default branch"; origin's only, for remote items
unique_count() { # tip -> commits not reachable from the default branch
    # shellcheck disable=SC2086
    git rev-list --count "$1" --not $UNIQ_REFS
}

net_zero() { # tip -> 0 when the tip's tree equals the merge-base tree
    local mb
    mb="$(git merge-base "$DEF_UP" "$1" 2>/dev/null)" || return 1
    [ "$(git rev-parse "$1^{tree}")" = "$(git rev-parse "$mb^{tree}")" ]
}

content_in_default() { # tip -> 0 when the branch's net change is patch-equivalent in default
    local mb tree c
    mb="$(git merge-base "$DEF_UP" "$1" 2>/dev/null)" || return 1
    tree="$(git rev-parse "$1^{tree}")"
    # ponytail: one patch-id pass over default per branch; fine for hundreds of branches.
    c="$(GIT_OBJECT_DIRECTORY="$SCRATCH/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES="$OBJECTS" \
        GIT_AUTHOR_NAME=branch-sweep GIT_AUTHOR_EMAIL=branch-sweep@localhost \
        GIT_COMMITTER_NAME=branch-sweep GIT_COMMITTER_EMAIL=branch-sweep@localhost \
        git commit-tree "$tree" -p "$mb" -m branch-sweep-squash 2>/dev/null)" || return 1
    GIT_OBJECT_DIRECTORY="$SCRATCH/objects" GIT_ALTERNATE_OBJECT_DIRECTORIES="$OBJECTS" \
        git cherry "$DEF_UP" "$c" 2>/dev/null | grep -q '^-'
}

pull_ref() { # PR number -> sha of refs/pull/N/head on GitHub, empty when gone
    gh api "repos/{owner}/{repo}/git/ref/pull/$1/head" --jq .object.sha 2>/dev/null || true
}

prs_for() { # branch name -> same-repo PR rows for that head
    [ -n "$PRS" ] || return 0
    printf '%s\n' "$PRS" | awk -F'\t' -v b="$1" '$3==b && $5=="false"'
}

spec_note() { # name, tip -> "spec-done" or ""
    local n
    if [ -n "$DONE_BRANCHES" ] && printf '%s\n' "$DONE_BRANCHES" | grep -qxF "$1"; then echo spec-done; return; fi
    for n in $(prs_for "$1" | awk -F'\t' '$2=="MERGED"{print $1}'); do
        case "$DONE_PRS" in *" $n "*) echo spec-done; return ;; esac
    done
}

has_upstream() { # branch -> 0 when it was ever pushed (upstream config or tracking ref)
    git config --get "branch.$1.merge" >/dev/null 2>&1 || git rev-parse -q --verify "refs/remotes/origin/$1" >/dev/null
}

# classify_commits <tip> <branch-name or ""> -> "bucket<TAB>reason<TAB>detail"
classify_commits() {
    local tip="$1" name="$2" rows uniq n state oid ref amb
    rows=""
    [ -n "$name" ] && rows="$(prs_for "$name")"
    if [ -n "$rows" ]; then
        n="$(printf '%s\n' "$rows" | awk -F'\t' '$2=="OPEN"{print $1; exit}')"
        if [ -n "$n" ]; then printf 'keep\topen-pr\t#%s\n' "$n"; return; fi
    fi
    if [ -n "$name" ] && [ -n "$PRS" ]; then
        # A branch that an open (stacked) PR targets is still in use.
        n="$(printf '%s\n' "$PRS" | awk -F'\t' -v b="$name" '$2=="OPEN" && $8==b {print $1; exit}')"
        if [ -n "$n" ]; then printf 'keep\tbase-of-open-pr\t#%s targets it\n' "$n"; return; fi
    fi
    if [ "$REMOTE_ITEM" -eq 1 ] && [ -n "$PRS" ]; then
        # A branch that any PR ever targeted is an integration branch (develop, release-*):
        # its name matters on origin even when its content is already in the default branch.
        n="$(printf '%s\n' "$PRS" | awk -F'\t' -v b="$name" '$8==b {print $1; exit}')"
        if [ -n "$n" ]; then printf 'ambiguous\tintegration-branch\tPR #%s targeted it\n' "$n"; return; fi
    fi
    uniq="$(unique_count "$tip")"
    if [ "$uniq" -eq 0 ]; then printf 'safe\tno-unique-commits\t\n'; return; fi
    if [ -n "$rows" ]; then
        while IFS="$(printf '\t')" read -r n state _ oid _; do
            if [ "$state" = MERGED ] && [ "$oid" = "$tip" ]; then
                printf 'safe\tmerged-pr\t#%s\n' "$n"; return
            fi
        done <<EOF
$rows
EOF
    fi
    if net_zero "$tip"; then printf 'ambiguous\tnet-zero-change\t%s commits whose combined change is empty (reverted work)\n' "$uniq"; return; fi
    if content_in_default "$tip"; then printf 'safe\tcontent-in-default\t\n'; return; fi
    if [ -n "$rows" ]; then
        amb=""
        while IFS="$(printf '\t')" read -r n state _ oid _; do
            if [ "$state" = CLOSED ]; then
                ref="$(pull_ref "$n")"
                if [ "$ref" = "$tip" ]; then
                    printf 'safe\tclosed-pr-recoverable\t#%s (recover: git fetch origin pull/%s/head:%s)\n' "$n" "$n" "$name"; return
                fi
                if [ -z "$amb" ]; then amb="$(printf 'ambiguous\tclosed-pr-ref-missing\t#%s: %s commits not held by GitHub' "$n" "$uniq")"; fi
            elif [ "$state" = MERGED ] && git merge-base --is-ancestor "$oid" "$tip" 2>/dev/null; then
                amb="$(printf 'ambiguous\tmerged-pr-tip-ahead\t#%s: %s commits after the merged head' "$n" "$(git rev-list --count "$oid..$tip")")"
            fi
        done <<EOF
$rows
EOF
        if [ -n "$amb" ]; then printf '%s\n' "$amb"; return; fi
    fi
    if [ "$GH_STATE" = offline ] && [ -n "$name" ] && has_upstream "$name"; then
        printf 'ambiguous\toffline-pr-unknown\t%s unique commits; PR state unknown offline\n' "$uniq"; return
    fi
    printf 'keep\tunmerged\t%s unique commits\n' "$uniq"
}

# ---------- scan ----------
OUT=""
emit() { # id kind bucket reason tip note detail — empty fields become "-", because
    # tab is IFS whitespace and `read` would collapse an empty column.
    OUT="$OUT$(clean "$1")	$2	$3	$4	${5:--}	${6:--}	$(d="$(clean "$7")"; printf '%s' "${d:--}")
"
}

scan() {
    local wt="" head="" branch="" locked=0 prunable=0 idx=0 checked_out="" line
    OUT=""
    flush_wt() {
        [ -n "$wt" ] || return 0
        local canon bucket reason detail res note="" dirty ign
        canon="$(cd "$wt" 2>/dev/null && pwd -P || printf '%s' "$wt")"
        if [ "$idx" -eq 1 ]; then emit "wt:$wt" worktree keep main-worktree "$head" "" "$branch"; return; fi
        if [ "$canon" = "$CUR_WT" ]; then emit "wt:$wt" worktree keep current-worktree "$head" "" "$branch"; return; fi
        if [ "$locked" -eq 1 ]; then emit "wt:$wt" worktree keep locked "$head" "" "$branch"; return; fi
        # A prunable entry's directory is missing or moved: nothing can be live in it, and
        # there is no working tree to inspect. Its commits are classified like any other.
        if [ "$prunable" -eq 0 ] && [ "$LIVE_OK" -eq 0 ]; then emit "wt:$wt" worktree keep liveness-unknown "$head" "" "cannot list process cwds"; return; fi
        if [ "$prunable" -eq 0 ] && is_live "$canon"; then emit "wt:$wt" worktree keep live-process "$head" "" "a process has its cwd here"; return; fi
        if [ "$branch" = "$DEFAULT" ]; then emit "wt:$wt" worktree keep default-branch "$head" "" "$branch"; return; fi
        if [ -n "$branch" ]; then
            res="$(classify_commits "$head" "$branch")"
        else
            # shellcheck disable=SC2086
            if [ "$(git rev-list --count "$head" --not $DEF_REFS --branches --remotes)" -eq 0 ]; then
                res="$(printf 'safe\tdetached-reachable\t')"
            else
                res="$(classify_commits "$head" "")"
                case "$res" in keep*) res="$(printf 'ambiguous\tdetached-unreferenced\t%s commits reachable from no branch or remote%s' "$(git rev-list --count "$head" --not $DEF_REFS --branches --remotes)" "$([ "$prunable" -eq 1 ] && printf '; directory missing or moved: recover with git worktree repair <new-path> or git branch <name> %s' "$head")")" ;; esac
            fi
        fi
        bucket="${res%%	*}"; res="${res#*	}"; reason="${res%%	*}"; detail="${res#*	}"
        if [ "$prunable" -eq 1 ]; then
            detail="directory missing or moved${detail:+; $detail}"
        elif [ "$bucket" != keep ]; then
            dirty="$(git -C "$wt" status --porcelain --untracked-files=all 2>/dev/null | sed 's/^...//' || true)"
            if [ -n "$dirty" ]; then
                bucket=ambiguous; reason=uncommitted-changes
                detail="$(printf '%s\n' "$dirty" | wc -l | tr -d ' ') files: $(printf '%s\n' "$dirty" | sed -n '1,5p' | tr '\n' ' ')"
            else
                ign="$(git -C "$wt" status --porcelain --ignored --untracked-files=all 2>/dev/null | sed -n 's/^!! //p' | grep -Ev "$REGEN_RE" || true)"
                if [ -n "$ign" ]; then
                    bucket=ambiguous; reason=ignored-files
                    detail="$(printf '%s\n' "$ign" | wc -l | tr -d ' ') non-regenerable ignored: $(printf '%s\n' "$ign" | sed -n '1,5p' | tr '\n' ' ')"
                fi
            fi
        fi
        if [ "$bucket" = safe ] && [ -n "$branch" ]; then note="$(spec_note "$branch")"; fi
        emit "wt:$wt" worktree "$bucket" "$reason" "$head" "$note" "branch=$branch $detail"
    }
    while IFS= read -r line; do
        case "$line" in
            "worktree "*) flush_wt; idx=$((idx + 1)); wt="${line#worktree }"; head=""; branch=""; locked=0; prunable=0 ;;
            "HEAD "*) head="${line#HEAD }" ;;
            "branch "*) branch="${line#branch refs/heads/}"; checked_out="$checked_out$branch
" ;;
            locked*) locked=1 ;;
            prunable*) prunable=1 ;;
            bare) wt="" ;;
        esac
    done <<EOF
$(git worktree list --porcelain)
EOF
    flush_wt

    # Local branches not checked out anywhere.
    local b tip res bucket reason detail note
    while IFS=' ' read -r b tip; do
        [ -n "$b" ] || continue
        printf '%s' "$checked_out" | grep -qxF "$b" && continue
        if [ "$b" = "$DEFAULT" ]; then emit "br:$b" branch keep default-branch "$tip" "" ""; continue; fi
        res="$(classify_commits "$tip" "$b")"
        bucket="${res%%	*}"; res="${res#*	}"; reason="${res%%	*}"; detail="${res#*	}"; note=""
        if [ "$bucket" = safe ]; then note="$(spec_note "$b")"; fi
        emit "br:$b" branch "$bucket" "$reason" "$tip" "$note" "$detail"
    done <<EOF
$(git for-each-ref refs/heads --format='%(refname:short) %(objectname)')
EOF

    if [ "$GH_STATE" = online ]; then
        # Remote branches, using the sha origin reports right now.
        local bot
        while IFS="$(printf '\t')" read -r tip b; do
            [ -n "$b" ] || continue
            [ "$b" = "$DEFAULT" ] && continue
            bot="$(printf '%s\n' "$PRS" | awk -F'\t' -v b="$b" '$3==b && $7=="true"{print $6; exit}')"
            case "$b" in dependabot/*|renovate/*) bot="${bot:-bot}" ;; esac
            if [ -n "$bot" ]; then emit "rm:$b" remote keep bot "$tip" "" "$bot"; continue; fi
            if ! git cat-file -e "$tip^{commit}" 2>/dev/null; then emit "rm:$b" remote keep unfetched "$tip" "" "origin sha not available locally"; continue; fi
            # Deleting on origin: only origin's default branch proves the commits survive there.
            if git rev-parse -q --verify "refs/remotes/origin/$DEFAULT" >/dev/null; then UNIQ_REFS="refs/remotes/origin/$DEFAULT"; fi
            REMOTE_ITEM=1
            res="$(classify_commits "$tip" "$b")"
            REMOTE_ITEM=0; UNIQ_REFS="$DEF_REFS"
            # On origin a branch name can matter on its own (staging, release-*), so every safe
            # verdict needs PR evidence for this exact tip: a merged or closed PR whose head is it.
            case "$res" in safe*)
                if [ -z "$(prs_for "$b" | awk -F'\t' -v t="$tip" '($2=="MERGED"||$2=="CLOSED") && $4==t')" ]; then
                    res="$(printf 'ambiguous\tno-pr-evidence\t%s, but no merged or closed PR has this tip as its head' "$(printf '%s' "$res" | cut -f2)")"
                fi ;;
            esac
            bucket="${res%%	*}"; res="${res#*	}"; reason="${res%%	*}"; detail="${res#*	}"; note=""
            if [ "$bucket" = safe ]; then note="$(spec_note "$b")"; fi
            emit "rm:$b" remote "$bucket" "$reason" "$tip" "$note" "$detail"
        done <<EOF
$REMOTE_HEADS
EOF
        # Stale tracking refs: present locally, gone on origin. Never pruned by scan.
        while IFS=' ' read -r b tip; do
            [ -n "$b" ] || continue
            b="${b#refs/remotes/origin/}"
            [ "$b" = HEAD ] && continue
            printf '%s\n' "$REMOTE_HEADS" | awk -F'\t' -v b="$b" '$2==b{f=1} END{exit !f}' && continue
            # shellcheck disable=SC2086
            if [ "$(git rev-list --count "$tip" --not $DEF_REFS --branches)" -eq 0 ]; then
                emit "tr:$b" tracking safe stale-tracking-ref "$tip" "" "contained in default or a local branch"; continue
            fi
            res="$(classify_commits "$tip" "$b")"
            case "$res" in
                safe*) emit "tr:$b" tracking safe stale-tracking-ref "$tip" "" "${res##*	}" ;;
                *) emit "tr:$b" tracking ambiguous stale-tracking-ref-unreferenced "$tip" "" "commits held by no branch, PR ref or default" ;;
            esac
        done <<EOF
$(git for-each-ref refs/remotes/origin --format='%(refname) %(objectname)')
EOF
    fi

    # Stash entries: report only, never touched.
    local sref age subj
    while IFS="$(printf '\t')" read -r sref age subj; do
        [ -n "$sref" ] || continue
        emit "st:$sref" stash report stash "$(git rev-parse -q --verify "$sref" 2>/dev/null || true)" "" "$age — $subj"
    done <<EOF
$(git stash list --format='%gd%x09%cr%x09%gs' 2>/dev/null || true)
EOF
}

write_plan() {
    mkdir -p "$PLAN_DIR"
    printf '%s' "$OUT" > "$PLAN.tmp" && mv "$PLAN.tmp" "$PLAN"
}

report() {
    local f="$1"
    printf 'branch-sweep: default branch %s' "$DEFAULT"
    if [ "$GH_STATE" = offline ]; then printf ' — offline: GitHub unavailable; PR checks skipped, remote branches not classified, no remote deletes'; fi
    printf '\n'
    if [ "$PR_TRUNCATED" -eq 1 ]; then printf 'warning: PR list hit the %s limit; older PRs are not seen: local branches fall back to the squash check, remote ones stay ambiguous\n' "$PR_LIMIT"; fi
    printf '\nSafe (%s) — removed on one confirmation:\n' "$(awk -F'\t' '$3=="safe"' "$f" | wc -l | tr -d ' ')"
    awk -F'\t' '$3=="safe"{c[$4]++; if($6!="-")d[$4]++} END{for(r in c){printf "  %s: %d", r, c[r]; if(d[r])printf " (%d spec-done)", d[r]; printf "\n"}}' "$f" | sort
    printf '\nAmbiguous (%s) — each needs its own OK:\n' "$(awk -F'\t' '$3=="ambiguous"' "$f" | wc -l | tr -d ' ')"
    awk -F'\t' '$3=="ambiguous"{printf "  %s  [%s] %s\n", $1, $4, $7}' "$f"
    printf '\nKeep (%s) — never offered:\n' "$(awk -F'\t' '$3=="keep"' "$f" | wc -l | tr -d ' ')"
    awk -F'\t' '$3=="keep"{printf "  %s  [%s] %s\n", $1, $4, $7}' "$f"
    if awk -F'\t' '$3=="report"{f=1} END{exit !f}' "$f"; then
        printf '\nReport only (never removed by this skill):\n'
        awk -F'\t' '$3=="report"{printf "  %s  [%s] %s\n", $1, $4, $7}' "$f"
    fi
    if awk -F'\t' '$2=="worktree" && ($3=="safe" || $3=="ambiguous"){f=1} END{exit !f}' "$f"; then
        printf '\nNote: worktrees removed outside Hive may leave stale idle-session entries in Hive.\n'
    fi
}

case "$CMD" in
    scan)
        scan; write_plan; report "$PLAN" ;;
    show)
        [ -f "$PLAN" ] || die "no plan; run: sweep.sh scan"
        [ -n "$SHOW_REASON" ] || die "usage: sweep.sh show <reason>"
        awk -F'\t' -v r="$SHOW_REASON" '$3=="safe" && $4==r {printf "%s  %.12s  %s %s\n", $1, $5, $6, $7}' "$PLAN" ;;
    apply)
        [ -f "$PLAN" ] || die "no plan; run: sweep.sh scan first"
        cp "$PLAN" "$SCRATCH/old.tsv"
        scan; write_plan
        removed=0; failed=""; skipped=""
        # Eligible = safe, or ambiguous and approved; and byte-identical to the scanned row.
        set +e
        while IFS="$(printf '\t')" read -r id kind bucket reason tip note detail; do
            [ -n "$id" ] || continue
            want=0
            [ "$bucket" = safe ] && want=1
            [ "$bucket" = ambiguous ] && printf '%s' "$APPROVE" | grep -qxF "$id" && want=1
            [ "$want" -eq 1 ] || continue
            if ! grep -qxF "$id	$kind	$bucket	$reason	$tip	$note	$detail" "$SCRATCH/old.tsv"; then
                skipped="$skipped  $id (changed since scan)
"; continue
            fi
            case "$kind" in
                worktree)
                    path="${id#wt:}"; br="${detail#branch=}"; br="${br%% *}"
                    force=""; [ "$bucket" = ambiguous ] && force="--force"
                    # shellcheck disable=SC2086
                    if ! err="$(git worktree remove $force "$path" 2>&1)"; then
                        failed="$failed  $id: $(clean "$err")
"; continue
                    fi
                    removed=$((removed + 1))
                    if [ -n "$br" ]; then
                        if git worktree list --porcelain | grep -qxF "branch refs/heads/$br"; then
                            failed="$failed  br:$br: still checked out elsewhere
"
                        elif err="$(git update-ref -d "refs/heads/$br" "$tip" 2>&1)"; then
                            git config --remove-section "branch.$br" 2>/dev/null
                        else
                            failed="$failed  br:$br: $(clean "$err")
"
                        fi
                    fi ;;
                branch)
                    br="${id#br:}"
                    if git worktree list --porcelain | grep -qxF "branch refs/heads/$br"; then
                        failed="$failed  $id: checked out in a worktree
"
                    elif err="$(git update-ref -d "refs/heads/$br" "$tip" 2>&1)"; then
                        git config --remove-section "branch.$br" 2>/dev/null; removed=$((removed + 1))
                    else
                        failed="$failed  $id: $(clean "$err")
"
                    fi ;;
                remote)
                    br="${id#rm:}"
                    if [ "$GH_STATE" != online ]; then skipped="$skipped  $id (offline)
"; continue; fi
                    if err="$(git push --quiet --force-with-lease="refs/heads/$br:$tip" origin ":refs/heads/$br" 2>&1)"; then
                        removed=$((removed + 1))
                    else
                        failed="$failed  $id: $(clean "$err")
"
                    fi ;;
                tracking)
                    br="${id#tr:}"
                    if err="$(git update-ref -d "refs/remotes/origin/$br" "$tip" 2>&1)"; then
                        removed=$((removed + 1))
                    else
                        failed="$failed  $id: $(clean "$err")
"
                    fi ;;
            esac
        done < "$PLAN"
        # No blanket `git worktree prune`: prunable entries are items, removed only when
        # confirmed. gc's own worktree pruning is disabled for the same reason.
        git -c gc.worktreePruneExpire=never gc --auto --quiet
        set -e
        printf 'branch-sweep: removed %s item(s)\n' "$removed"
        [ -n "$skipped" ] && printf 'Skipped:\n%s' "$skipped"
        if [ -n "$failed" ]; then printf 'Failed:\n%s' "$failed"; exit 1; fi
        exit 0 ;;
esac
