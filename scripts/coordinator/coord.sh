#!/usr/bin/env bash
# coord.sh (installed as hs-coordinator) — the coordinator's state, reconcile, cap,
# overlap and board (#98). The coordinator skill is prose on top of this script;
# everything that has to stay correct over time lives here and is tested.
#
# Usage:
#   coord.sh begin                       mark this session as the coordinator, then reconcile
#   coord.sh end                         clear the coordinator marker
#   coord.sh ready                       active specs on the default branch, not registered, by priority
#   coord.sh reserve "<title>"           reserve the next spec number (no GitHub issue)
#   coord.sh dispatch <NNN> [--answered] [--slug <slug>]
#                                        claim/cap/overlap/finished checks, then register
#   coord.sh overlap <NNN>               read-only: does this stream's plan share a file with another?
#   coord.sh reconcile [--offline]       classify every stream from git + gh, fix the TSV, write the board
#   coord.sh board                       print the board (runs reconcile)
#   coord.sh reclaim <NNN>               detach a stalled stream's clean, dead worktree (moves no ref)
#   coord.sh unregister [<NNN>]          drop a merged/closed row; no argument prunes those older than 7 days
#   coord.sh hook install|status|uninstall [--settings PATH]
#   coord.sh hook run                    the hook entry point (reads the event JSON on stdin)
#
# Source of truth: a stream's stage, pending decision, ledger and gate verdict are read
# from COMMITTED content on its feature branch, and its PR from gh. The coordinator's own
# state is one TSV under <git-common-dir>/hivesmith/coordinator/ holding registrations,
# dispatch times and merge history. Only reconcile corrects it, and it prints a DRIFT: line
# for every correction. When gh fails, reconcile says so and changes nothing.
#
# Never deletes a worktree or a branch: cleanup is branch-sweep's job.
# Every command ends with RESULT: PASS|FAIL. Bash 3.2 compatible.
set -uo pipefail

SELF="${BASH_SOURCE[0]}"
while [ -L "$SELF" ]; do
    t="$(readlink "$SELF")"
    case "$t" in /*) SELF="$t" ;; *) SELF="$(dirname "$SELF")/$t" ;; esac
done
HERE="$(cd "$(dirname "$SELF")" && pwd -P)"

die() { printf 'RESULT: FAIL reason=%s%s\n' "$1" "${2:+ $2}"; exit "${3:-1}"; }
NOW="${HS_COORD_NOW:-$(date +%s)}"
HSHOME="${HIVESMITH_HOME:-$HOME/.hivesmith}"

CMD="${1:-}"; [ -n "$CMD" ] && shift

# ---------- hook commands do not need a repository ----------
if [ "$CMD" = hook ]; then
    sub="${1:-}"; [ -n "$sub" ] && shift
    case "$sub" in
        run) exec bash "$HERE/hook.sh" ;;
        install|status|uninstall) exec bash "$HERE/hook.sh" "--$sub" "$@" ;;
        *) die usage "usage: coord.sh hook install|status|uninstall|run" 2 ;;
    esac
fi

git rev-parse --git-dir >/dev/null 2>&1 || die not-a-git-repo
COMMON="$(cd "$(git rev-parse --git-common-dir)" && pwd -P)"
STATE_DIR="$COMMON/hivesmith/coordinator"
TSV="$STATE_DIR/streams.tsv"     # nnn branch status dispatched_at dispatches last_state merged_at via
BOARD="$STATE_DIR/board.md"
mkdir -p "$STATE_DIR" 2>/dev/null || true

# ---------- metrics (fail loudly, never || true) ----------
METRIC_FAIL=0
METRIC_NOTE=0
metric() { # action [field=value]...
    local tool="${HS_METRIC:-}"
    if [ -z "$tool" ]; then
        if [ -x "$HSHOME/bin/hs-metric" ]; then tool="$HSHOME/bin/hs-metric"
        elif [ -x "$HERE/../metrics/emit.sh" ]; then tool="$HERE/../metrics/emit.sh"
        fi
    fi
    if [ -z "$tool" ]; then
        if [ "$METRIC_NOTE" = 0 ]; then
            echo "metrics: hs-metric not installed (run install.sh); this run is NOT being recorded"
            METRIC_NOTE=1
        fi
        return 0
    fi
    local a="$1"; shift
    local args="--event coordinator --field action=$a" f
    for f in "$@"; do args="$args --field $f"; done
    # shellcheck disable=SC2086
    if ! HIVESMITH_SKILL=hs-coordinator "$tool" $args >/dev/null; then
        echo "metrics: rejected coordinator action=$a" >&2
        METRIC_FAIL=1
    fi
}

# ---------- default branch ----------
DEFAULT=""
if ref="$(git symbolic-ref -q refs/remotes/origin/HEAD 2>/dev/null)"; then DEFAULT="${ref#refs/remotes/origin/}"; fi
if [ -z "$DEFAULT" ]; then
    for cand in main master; do
        if git rev-parse -q --verify "refs/remotes/origin/$cand" >/dev/null || git rev-parse -q --verify "refs/heads/$cand" >/dev/null; then
            DEFAULT="$cand"; break
        fi
    done
fi
[ -n "$DEFAULT" ] || die no-default-branch
DEF_UP="refs/heads/$DEFAULT"
if git rev-parse -q --verify "refs/remotes/origin/$DEFAULT" >/dev/null; then DEF_UP="refs/remotes/origin/$DEFAULT"; fi

# ---------- config, read from the DEFAULT branch only ----------
cfg_get() { # key default
    local v
    v="$(git show "$DEF_UP:.hivesmith/config.toml" 2>/dev/null | awk -v k="$1" '
        /^[[:space:]]*\[/ { sec = ($0 ~ /^[[:space:]]*\[coordinator\][[:space:]]*$/); next }
        sec && $0 ~ "^[[:space:]]*" k "[[:space:]]*=" { sub(/^[^=]*=[[:space:]]*/, ""); sub(/[[:space:]]*(#.*)?$/, ""); print; exit }')"
    case "$v" in ''|*[!0-9]*) printf '%s' "$2" ;; *) printf '%s' "$v" ;; esac
}
MAX_IN_FLIGHT="$(cfg_get max_in_flight 2)"
STALL_S=$(( $(cfg_get stall_minutes 30) * 60 ))

# ---------- TSV helpers ----------
touch "$TSV" 2>/dev/null || die state-unwritable "path=$TSV"
pad() { printf '%03d' "$((10#$1))"; }
row() { awk -F'\t' -v n="$1" '$1==n' "$TSV"; }
col() { printf '%s\n' "$1" | cut -f"$2"; }
put_row() { # nnn branch status dispatched_at dispatches last_state merged_at via
    local tmp; tmp="$(mktemp "$STATE_DIR/.streams.XXXXXX")"
    awk -F'\t' -v n="$1" '$1!=n' "$TSV" > "$tmp"
    printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "$1" "$2" "$3" "$4" "$5" "$6" "$7" "$8" >> "$tmp"
    sort -t "$(printf '\t')" -k1,1 "$tmp" > "$tmp.s" && mv "$tmp.s" "$TSV"
    rm -f "$tmp"
}
# One writer at a time: mutating commands hold a mkdir lock for their whole run.
# ponytail: a lock older than 2 minutes is taken as left by a killed run and broken.
LOCK="$STATE_DIR/.lock"
lock() {
    local i=0
    until mkdir "$LOCK" 2>/dev/null; do
        # Break a stale lock by atomic rename, so only one waiter can win it.
        if [ -n "$(find "$LOCK" -maxdepth 0 -mmin +2 2>/dev/null)" ] && mv "$LOCK" "$LOCK.stale.$$" 2>/dev/null; then
            rm -rf "$LOCK.stale.$$"
        fi
        i=$((i + 1)); [ "$i" -lt 100 ] || die locked "path=$LOCK" 75
        sleep 0.1
    done
    trap 'rmdir "$LOCK" 2>/dev/null' EXIT
}
del_row() { local tmp; tmp="$(mktemp "$STATE_DIR/.streams.XXXXXX")"; awk -F'\t' -v n="$1" '$1!=n' "$TSV" > "$tmp" && mv "$tmp" "$TSV"; }

# ---------- branch / content helpers ----------
branch_ref() { # branch -> best ref, or empty
    if git rev-parse -q --verify "refs/heads/$1" >/dev/null; then printf 'refs/heads/%s' "$1"
    elif git rev-parse -q --verify "refs/remotes/origin/$1" >/dev/null; then printf 'refs/remotes/origin/%s' "$1"; fi
}
# Branch names reach the worker brief's `git switch`: allow only feature/<n>[-slug].
BRANCH_RE='^feature/[0-9]+(-[A-Za-z0-9._-]+)?$'
valid_branch() { [[ $1 =~ $BRANCH_RE ]]; }
find_branch() { # nnn -> existing feature/<n>-* branch name, or empty
    local n=$((10#$1)) b
    b="$(git for-each-ref --format='%(refname:short)' "refs/heads/feature/$n-*" "refs/heads/feature/$n" 2>/dev/null | grep -E "$BRANCH_RE" | sed -n 1p)"
    [ -n "$b" ] || b="$(git for-each-ref --format='%(refname:lstrip=3)' "refs/remotes/origin/feature/$n-*" "refs/remotes/origin/feature/$n" 2>/dev/null | grep -E "$BRANCH_RE" | sed -n 1p)"
    printf '%s' "$b"
}
file_on() { # ref dir nnn -> path of <dir>/<NNN>-*.md on ref
    git ls-tree --name-only "$1" "$2/" 2>/dev/null | grep -E "^$2/$3-[^/]*\.md$" | sed -n 1p
}
spec_on() { # ref nnn -> spec text
    local f; f="$(file_on "$1" docs/product-specs "$2")"; [ -n "$f" ] && git show "$1:$f" 2>/dev/null
}
plan_on() { # ref nnn -> plan text (active first, then completed)
    local f; f="$(file_on "$1" docs/exec-plans/active "$2")"
    [ -n "$f" ] || f="$(file_on "$1" docs/exec-plans/completed "$2")"
    [ -n "$f" ] && git show "$1:$f" 2>/dev/null
}
fm() { awk -v k="$1" 'NR==1&&/^---/{f=1;next} f&&/^---/{exit} f&&$0 ~ "^" k ":"{sub("^" k ":[[:space:]]*",""); print; exit}'; }
section() { # heading -> body lines of "## heading" (until the next ## heading)
    awk -v h="## $1" '$0==h{f=1;next} f&&/^## /{exit} f'
}
plan_files() { # plan text on stdin -> one path per line from Files to change + New files
    # shellcheck disable=SC2016  # the backticks are literal Markdown, not a command substitution
    awk '/^### (Files to change|New files)[[:space:]]*$/{f=1;next} /^#/{f=0} f' \
        | sed -nE 's/^[[:space:]]*([-*]|[0-9]+\.)[[:space:]]*`([^`]*)`.*/\2/p' \
        | grep -E '[/.]' | sort -u
}

# ---------- worktrees + liveness ----------
WT_LIST="$(git worktree list --porcelain 2>/dev/null | awk '/^worktree /{w=substr($0,10)} /^branch /{b=substr($0,8); sub("^refs/heads/","",b); print b "\t" w}')"
wt_of() { printf '%s\n' "$WT_LIST" | awk -F'\t' -v b="$1" '$1==b{print $2; exit}'; }
LIVE_OK=1; CWDS=""
if command -v lsof >/dev/null 2>&1; then
    CWDS="$(lsof -a -d cwd -Fn 2>/dev/null | sed -n 's/^n//p' || true)"
    [ -n "$CWDS" ] || LIVE_OK=0
elif [ -d /proc/self ]; then
    for p in /proc/[0-9]*/cwd; do c="$(readlink "$p" 2>/dev/null || true)"; [ -n "$c" ] && CWDS="$CWDS$c
"; done
    [ -n "$CWDS" ] || LIVE_OK=0
else
    LIVE_OK=0
fi
is_live() { local p; p="$(cd "$1" 2>/dev/null && pwd -P)" || return 1; printf '%s\n' "$CWDS" | awk -v p="$p" 'BEGIN{r=1} $0==p || index($0, p "/")==1 {r=0; exit} END{exit r}'; }
newest_mtime() { # dir -> epoch of the newest file outside .git, 0 if none
    # ponytail: one find per checked-out stream; fine for a handful of streams.
    if [ -n "$(find "$1" -path "$1/.git" -prune -o -type f -mmin "-$(( STALL_S / 60 ))" -print 2>/dev/null | sed -n 1p)" ]; then printf '%s' "$NOW"; else printf '0'; fi
}

# ---------- gh ----------
GH_STATE=offline; PRS=""   # TSV: number state head oid
gh_probe() {
    [ "${1:-}" = --offline ] && return 0
    if command -v gh >/dev/null 2>&1 && gh auth status >/dev/null 2>&1 \
        && PRS="$(gh pr list --state all --limit 1000 --json number,state,headRefName,headRefOid,isCrossRepository \
            --jq '.[] | select(.isCrossRepository | not) | [.number, .state, .headRefName, .headRefOid] | @tsv' 2>/dev/null)"; then
        GH_STATE=online
        git fetch --quiet origin 2>/dev/null || true
    fi
}
# Plan text comes from a worker branch: untrusted. Keep it to one TSV- and table-safe line.
# ponytail: [:print:] under C drops non-ASCII too; allow UTF-8 if titles need it.
clean() { printf '%s' "$1" | tr '\t\r\n|' '   /' | LC_ALL=C tr -cd '[:print:]' | cut -c1-200; }
pr_for() { printf '%s\n' "$PRS" | awk -F'\t' -v b="$1" '$3==b' | sort -t "$(printf '\t')" -k1,1nr | sed -n 1p; }

# ---------- classify one stream ----------
# Sets: C_STATE C_STAGE C_BRANCH C_PR C_DETAIL C_WT
classify() { # nnn
    local nnn="$1" r b ref spec plan pr prn prs proid wt age last d c tip tipc
    r="$(row "$nnn")"
    b="$(col "$r" 2)"; [ -n "$b" ] && [ "$b" != - ] || b="$(find_branch "$nnn")"
    C_BRANCH="${b:--}"; C_PR="-"; C_DETAIL=""; C_WT=""
    ref=""; [ -n "$b" ] && ref="$(branch_ref "$b")"
    spec=""; [ -n "$ref" ] && spec="$(spec_on "$ref" "$nnn")"
    [ -n "$spec" ] || spec="$(spec_on "$DEF_UP" "$nnn")"
    C_STAGE="$(printf '%s\n' "$spec" | fm stage | LC_ALL=C tr -cd '[:upper:]' | cut -c1-12)"; C_STAGE="${C_STAGE:--}"
    plan=""; [ -n "$ref" ] && plan="$(plan_on "$ref" "$nnn")"

    case "$(col "$r" 3)" in
        merged) C_STATE=merged; C_DETAIL="via=$(col "$r" 8)"; return ;;
        closed) C_STATE=closed; return ;;
        reserved) C_STATE=reserved; return ;;
    esac

    pr=""; [ -n "$b" ] && pr="$(pr_for "$b")"
    prn="$(col "$pr" 1)"; prs="$(col "$pr" 2)"; proid="$(col "$pr" 4)"
    [ -n "$prn" ] && C_PR="#$prn"
    if [ "$prs" = MERGED ]; then C_STATE=merged; return; fi
    if [ "$prs" = CLOSED ]; then C_STATE=closed; return; fi

    d="$(col "$r" 4)"; [ -n "$d" ] || d=0
    last="$d"
    if [ -n "$ref" ]; then c="$(git log -1 --format=%ct "$ref" 2>/dev/null || echo 0)"; [ "$c" -gt "$last" ] && last="$c"; fi
    wt=""; [ -n "$b" ] && wt="$(wt_of "$b")"
    C_WT="$wt"
    if [ -n "$wt" ]; then c="$(newest_mtime "$wt")"; [ "$c" -gt "$last" ] && last="$c"; fi
    age=$(( NOW - last ))

    if [ -n "$wt" ]; then
        if is_live "$wt"; then C_STATE=running
        elif [ "$LIVE_OK" = 0 ]; then C_STATE='running?'
        elif [ "$age" -lt "$STALL_S" ]; then C_STATE=running
        else C_STATE=stalled; C_DETAIL="checked out in $wt, no live process"
        fi
        return
    fi
    tipc=0; [ -n "$ref" ] && tipc="$(git log -1 --format=%ct "$ref" 2>/dev/null || echo 0)"
    if [ "$d" -ge "$tipc" ] && [ $(( NOW - d )) -lt "$STALL_S" ]; then C_STATE=dispatched; return; fi
    if grep -q '^## Pending decision[[:space:]]*$' <<<"$plan"; then
        local stop ask
        stop="$(printf '%s\n' "$plan" | section 'Pending decision' | sed -n 's/^- \*\*stop:\*\* *//p' | sed -n 1p)"
        ask="$(printf '%s\n' "$plan" | section 'Pending decision' | sed -n 's/^- \*\*ask:\*\* *//p' | sed -n 1p)"
        stop="$(printf '%s' "$stop" | tr -cd 'a-z0-9-' | cut -c1-40)"
        C_STATE="parked(${stop:-question})"; C_DETAIL="$(clean "$ask")"; return
    fi
    if [ "$prs" = OPEN ]; then
        local ledger verdict
        ledger="$(printf '%s\n' "$plan" | section 'PR convergence ledger' | grep 'action:' | tail -n 1)"
        verdict="$(printf '%s\n' "$plan" | section 'Gate verdict' | sed -n 's/.*verdict: *\([A-Z_]*\).*/\1/p' | tail -n 1)"
        case "$ledger" in *'action: escalated'*)
            C_STATE='parked(escalation)'; C_DETAIL="$(clean "$(printf '%s' "$ledger" | sed 's/.*action: *//')")"; return ;;
        esac
        case "$verdict" in FAIL|NEEDS_FOLLOWUP)
            if [ "$age" -lt "$STALL_S" ]; then C_STATE=running; else C_STATE='parked(gate)'; C_DETAIL="gate $verdict"; fi
            return ;;
        esac
        tip=""; [ -n "$proid" ] && tip="$(git log -1 --format=%s "$proid" 2>/dev/null || true)"
        [ -n "$tip" ] || { [ -n "$ref" ] && tip="$(git log -1 --format=%s "$ref" 2>/dev/null || true)"; }
        if { [ "$C_STAGE" = DONE ] || { [ "$C_STAGE" = GATE ] && [ "$verdict" = PASS ]; }; } \
            && case "$tip" in 'chore: gate pass'*) true ;; *) false ;; esac; then
            C_STATE=awaiting-merge; return
        fi
    fi
    if [ "$C_STAGE" = DONE ] && [ -z "$prs" ]; then C_STATE='done'; return; fi
    if [ "$age" -lt "$STALL_S" ]; then C_STATE=dispatched; return; fi
    C_STATE=stalled; C_DETAIL="no worker, no pending decision"
}
in_flight() { case "$1" in running|'running?'|dispatched) return 0 ;; esac; return 1; }
open_state() { case "$1" in merged|closed|done|reserved) return 1 ;; esac; return 0; }

# ---------- overlap ----------
OVERLAP_HIT=""
overlap_check() { # nnn -> sets OVERLAP_HIT to "path (with NNN)" lines
    local nnn="$1" b ref mine other ob oref theirs p
    OVERLAP_HIT=""
    b="$(col "$(row "$nnn")" 2)"; [ -n "$b" ] && [ "$b" != - ] || b="$(find_branch "$nnn")"
    ref=""; [ -n "$b" ] && ref="$(branch_ref "$b")"
    [ -n "$ref" ] || return 0
    mine="$(plan_on "$ref" "$nnn" | plan_files)"
    [ -n "$mine" ] || return 0
    # shellcheck disable=SC2013  # the TSV's first column is a 3-digit number, one word per row
    for other in $(awk -F'\t' -v n="$nnn" '$1!=n && $3=="active"{print $1}' "$TSV"); do
        ob="$(col "$(row "$other")" 2)"; [ -n "$ob" ] && [ "$ob" != - ] || continue
        oref="$(branch_ref "$ob")"; [ -n "$oref" ] || continue
        theirs="$(plan_on "$oref" "$other" | plan_files)"
        [ -n "$theirs" ] || continue
        while IFS= read -r p; do
            [ -n "$p" ] || continue
            if grep -qxF -- "$p" <<<"$theirs"; then OVERLAP_HIT="$OVERLAP_HIT$(clean "$p") (with $other)
"; fi
        done <<EOF
$mine
EOF
    done
}

# ---------- reconcile ----------
reconcile() { # [--offline]
    gh_probe "${1:-}"
    local drift=0 out="" nnn r st via b n prn
    # Adopt open PRs on feature/<n>-* that the TSV does not know.
    if [ "$GH_STATE" = online ]; then
        while IFS="$(printf '\t')" read -r prn st b _; do
            [ "$st" = OPEN ] || continue
            n="$(printf '%s' "$b" | sed -n 's#^feature/\([0-9][0-9]*\)\(-.*\)\{0,1\}$#\1#p')"
            { [ -n "$n" ] && valid_branch "$b"; } || continue
            nnn="$(pad "$n")"
            [ -z "$(row "$nnn")" ] || continue
            put_row "$nnn" "$b" active 0 0 - - -
            echo "DRIFT: adopted $nnn (open PR #$prn on $b)"; metric drift "feature=$nnn" reason=adopted; drift=$((drift+1))
        done <<EOF
$PRS
EOF
    fi
    # shellcheck disable=SC2013  # 3-digit numbers, one word per row
    for nnn in $(cut -f1 "$TSV"); do
        r="$(row "$nnn")"
        classify "$nnn"
        st="$(col "$r" 3)"
        if [ "$GH_STATE" = online ] && [ "$st" = active ]; then
            if [ "$C_STATE" = merged ]; then
                via=operator
                prn="${C_PR#\#}"
                if [ -n "$prn" ] && [ "$prn" != - ]; then case "$(gh pr view "$prn" --json comments --jq '.comments[] | select(.authorAssociation == "OWNER" or .authorAssociation == "MEMBER" or .authorAssociation == "COLLABORATOR") | .body' 2>/dev/null)" in *'Auto-merged under docs/decisions/'*) via=record ;; esac; fi
                put_row "$nnn" "$(col "$r" 2)" merged "$(col "$r" 4)" "$(col "$r" 5)" merged "$NOW" "$via"
                echo "DRIFT: merged $nnn via=$via"; metric drift "feature=$nnn" reason=merged; drift=$((drift+1))
                C_DETAIL="via=$via"
            elif [ "$C_STATE" = closed ]; then
                put_row "$nnn" "$(col "$r" 2)" closed "$(col "$r" 4)" "$(col "$r" 5)" closed "$NOW" -
                echo "DRIFT: closed $nnn"; metric drift "feature=$nnn" reason=closed; drift=$((drift+1))
            elif [ "$C_STATE" != "$(col "$r" 6)" ]; then
                if [ "$C_STATE" = stalled ]; then metric stall "feature=$nnn" reason=no-activity; fi
                put_row "$nnn" "$(col "$r" 2)" active "$(col "$r" 4)" "$(col "$r" 5)" "$C_STATE" "$(col "$r" 7)" "$(col "$r" 8)"
            fi
        fi
        out="$out$nnn	$C_STATE	$C_STAGE	$C_BRANCH	$C_PR	$C_DETAIL
"
    done
    [ "$GH_STATE" = online ] || echo "gh: offline — nothing cleared or changed; states without PR data are partial"
    printf 'NNN\tSTATE\tSTAGE\tBRANCH\tPR\tDETAIL\n%s' "$out"
    write_board "$out"
    RECONCILE_DRIFT=$drift
}

write_board() { # rows
    local tmp; tmp="$(mktemp "$STATE_DIR/.board.XXXXXX")"
    {
        echo "# Coordinator board"
        echo
        echo "Generated $(date -u -r "$NOW" +%Y-%m-%dT%H:%M:%SZ 2>/dev/null || date -u -d "@$NOW" +%Y-%m-%dT%H:%M:%SZ) from git and gh (gh: $GH_STATE). Local only, never committed."
        echo
        echo "| Stream | State | Stage | Branch | PR | Detail |"
        echo "|---|---|---|---|---|---|"
        printf '%s' "$1" | awk -F'\t' -v now="$NOW" -v tsv="$TSV" '
            BEGIN { while ((getline l < tsv) > 0) { split(l, a, "\t"); m[a[1]] = a[7] } }
            NF { if (($2=="merged"||$2=="closed") && m[$1] != "-" && m[$1] != "" && now - m[$1] > 7*86400) next
                 printf "| %s | %s | %s | %s | %s | %s |\n", $1, $2, $3, $4, $5, $6 }'
    } > "$tmp"
    mv "$tmp" "$BOARD"
}

# ---------- commands ----------
case "$CMD" in begin|reserve|dispatch|reconcile|board|status|reclaim|unregister) lock ;; esac
case "$CMD" in
begin)
    if [ -n "${CLAUDE_CODE_SESSION_ID:-}" ]; then
        printf '%s\n' "$CLAUDE_CODE_SESSION_ID" > "$STATE_DIR/session"
        mkdir -p "$HSHOME" && printf '%s\n' "$COMMON" >> "$HSHOME/coordinator-active"
        echo "session: marked (self-edit hook active where installed)"
    else
        echo "session: no CLAUDE_CODE_SESSION_ID — self-edit rule unenforced on this host"
    fi
    # The hook may live in user settings or in this repository's project
    # settings; either one is installed.
    hooked=0; top="$(git rev-parse --show-toplevel)"
    for st in "$HOME/.claude/settings.json" "$top/.claude/settings.json" "$top/.claude/settings.local.json"; do
        [ -f "$st" ] && bash "$HERE/hook.sh" --status --quiet --settings "$st" >/dev/null 2>&1 && { hooked=1; break; }
    done
    if [ "$hooked" = 0 ]; then
        echo "hook: not installed — self-edit edits are not measured (install: hs-coordinator hook install)"
    fi
    reconcile
    [ "$METRIC_FAIL" = 0 ] || die metric-rejected
    echo "RESULT: PASS cmd=begin max_in_flight=$MAX_IN_FLIGHT stall_minutes=$((STALL_S/60))"
    ;;
end)
    rm -f "$STATE_DIR/session"
    if [ -f "$HSHOME/coordinator-active" ]; then
        # ponytail: a begin in another repo racing this rewrite can lose its line; it is re-added on its next begin.
        tmp="$(mktemp "$HSHOME/.coordinator-active.XXXXXX")"
        grep -vxF -- "$COMMON" "$HSHOME/coordinator-active" > "$tmp" || true
        if [ -s "$tmp" ]; then mv "$tmp" "$HSHOME/coordinator-active"
        else rm -f "$HSHOME/coordinator-active" "$tmp"; fi
    fi
    echo "RESULT: PASS cmd=end"
    ;;
ready)
    printf 'NNN\tPRIORITY\tSTAGE\tTITLE\n'
    for f in $(git ls-tree --name-only "$DEF_UP" docs/product-specs/ 2>/dev/null | grep -E '^docs/product-specs/[0-9]{3}-[^/]*\.md$'); do
        nnn="$(basename "$f" | cut -c1-3)"
        r="$(row "$nnn")"
        case "$(col "$r" 3)" in active|merged|closed) continue ;; esac
        t="$(git show "$DEF_UP:$f" 2>/dev/null)"
        st="$(printf '%s\n' "$t" | fm stage)"
        case "$st" in TRIAGE|RESEARCH|PLAN|IMPLEMENT|REVIEW|GATE) ;; *) continue ;; esac
        pr="$(printf '%s\n' "$t" | fm priority)"; [ -n "$pr" ] || pr=P9
        printf '%s\t%s\t%s\t%s\n' "$nnn" "$(clean "$pr")" "$(clean "$st")" "$(clean "$(printf '%s\n' "$t" | fm title)")"
    done | sort -t "$(printf '\t')" -k2,2 -k1,1
    echo "RESULT: PASS cmd=ready"
    ;;
reserve)
    [ $# -ge 1 ] || die usage "usage: coord.sh reserve \"<title>\"" 2
    max=0
    # shellcheck disable=SC2013  # 3-digit numbers, one word per row
    for n in $(git ls-tree -r --name-only "$DEF_UP" docs/product-specs docs/exec-plans 2>/dev/null | sed -n 's#.*/\([0-9][0-9][0-9]\)-[^/]*\.md$#\1#p') $(cut -f1 "$TSV"); do
        [ "$((10#$n))" -gt "$max" ] && max=$((10#$n))
    done
    nnn="$(pad $((max + 1)))"
    put_row "$nnn" - reserved "$NOW" 0 reserved - -
    echo "RESULT: PASS cmd=reserve number=$nnn"
    ;;
dispatch)
    [ $# -ge 1 ] || die usage "usage: coord.sh dispatch <NNN> [--answered] [--slug <slug>]" 2
    case "$1" in ''|*[!0-9]*) die usage "NNN must be numeric" 2 ;; esac
    nnn="$(pad "$1")"; shift
    answered=0; slug=""
    while [ $# -gt 0 ]; do case "$1" in --answered) answered=1 ;; --slug) slug="${2:-}"; shift ;; *) die usage "unknown flag $1" 2 ;; esac; shift; done
    gh_probe
    # A finished or awaiting-merge stream only shows through gh; never dispatch blind.
    [ "$GH_STATE" = online ] || die gh-offline "feature=$nnn (gh unavailable; run gh auth status)"
    classify "$nnn"
    case "$C_STATE" in
        merged|closed|done) die finished "feature=$nnn state=$C_STATE" ;;
        parked*) [ "$answered" = 1 ] || die parked "feature=$nnn state=$C_STATE ask=\"$C_DETAIL\"" ;;
        awaiting-merge) [ "$answered" = 1 ] || die awaiting-merge "feature=$nnn" ;;
        running|'running?'|dispatched) die claimed "feature=$nnn state=$C_STATE" ;;
        stalled) [ -z "$C_WT" ] || die claimed "feature=$nnn checked out in $C_WT (run: coord.sh reclaim $nnn)" ;;
    esac
    b="$C_BRANCH"
    if [ "$b" = - ] || [ -z "$b" ]; then
        if [ -z "$slug" ]; then
            f="$(file_on "$DEF_UP" docs/product-specs "$nnn")"
            slug="$(basename "${f:-x}" .md | sed "s/^$nnn-//")"
            [ -n "$f" ] || slug=""
        fi
        b="feature/$((10#$nnn))${slug:+-$slug}"
    fi
    # Not registered, but the branch is checked out in a live worktree: someone else's claim.
    wt="$(wt_of "$b")"
    if [ -z "$(row "$nnn")" ] && [ -n "$wt" ] && { is_live "$wt" || [ "$LIVE_OK" = 0 ]; }; then die claimed "feature=$nnn branch $b checked out in $wt"; fi
    n_in=0
    # shellcheck disable=SC2013  # 3-digit numbers, one word per row
    for o in $(awk -F'\t' -v n="$nnn" '$1!=n && $3=="active"{print $1}' "$TSV"); do
        classify "$o"; if in_flight "$C_STATE"; then n_in=$((n_in+1)); fi
    done
    if [ "$n_in" -ge "$MAX_IN_FLIGHT" ]; then
        metric cap_reached "feature=$nnn" "count=$n_in"
        die cap-reached "feature=$nnn in_flight=$n_in max_in_flight=$MAX_IN_FLIGHT"
    fi
    r="$(row "$nnn")"; dn="$(col "$r" 5)"; [ -n "$dn" ] || dn=0
    old_b="$(col "$r" 2)"; old_st="$(col "$r" 3)"; old_d="$(col "$r" 4)"; old_ls="$(col "$r" 6)"
    valid_branch "$b" || die bad-branch "feature=$nnn branch=$(clean "$b")"
    put_row "$nnn" "$b" active "$NOW" "$((dn+1))" dispatched - -
    # An answered resume skips this: a stream parked at stop: overlap may be waiting on this
    # one, and a re-plan is re-checked at plan approval (feature-loop step 34).
    OVERLAP_HIT=""; [ "$answered" = 1 ] || overlap_check "$nnn"
    # Undo the registration when the dispatch does not go ahead: no worker will run.
    unregister_attempt() { if [ -n "$r" ]; then put_row "$nnn" "$old_b" "$old_st" "$old_d" "$dn" "$old_ls" "$(col "$r" 7)" "$(col "$r" 8)"; else del_row "$nnn"; fi; }
    if [ -n "$OVERLAP_HIT" ]; then
        unregister_attempt
        printf '%s' "$OVERLAP_HIT" | sed 's/^/OVERLAP: /'
        metric overlap_blocked "feature=$nnn"
        die overlap "feature=$nnn"
    fi
    if [ "$answered" = 1 ]; then metric resume "feature=$nnn"; else metric dispatch "feature=$nnn"; fi
    # shellcheck disable=SC2013  # 3-digit numbers, one word per row
    write_board "$(for o in $(cut -f1 "$TSV"); do classify "$o"; printf '%s\t%s\t%s\t%s\t%s\t%s\n' "$o" "$C_STATE" "$C_STAGE" "$C_BRANCH" "$C_PR" "$C_DETAIL"; done)"
    [ "$METRIC_FAIL" = 0 ] || { unregister_attempt; die metric-rejected "feature=$nnn"; }
    echo "RESULT: PASS cmd=dispatch feature=$nnn branch=$b base=${DEF_UP#refs/remotes/} answered=$answered"
    ;;
overlap)
    [ $# -ge 1 ] || die usage "usage: coord.sh overlap <NNN>" 2
    case "$1" in *[!0-9]*) die usage "NNN must be numeric" 2 ;; esac
    [ -r "$TSV" ] || die unreadable "path=$TSV"
    overlap_check "$(pad "$1")"
    if [ -n "$OVERLAP_HIT" ]; then printf '%s' "$OVERLAP_HIT" | sed 's/^/OVERLAP: /'; echo "RESULT: FAIL reason=overlap feature=$(pad "$1")"; exit 1; fi
    echo "RESULT: PASS cmd=overlap feature=$(pad "$1")"
    ;;
reconcile|board|status)
    off=""; [ "${1:-}" = --offline ] && off=--offline
    if [ "$CMD" = board ]; then reconcile $off >/dev/null; cat "$BOARD"; else reconcile $off; fi
    [ "$METRIC_FAIL" = 0 ] || die metric-rejected
    echo "RESULT: PASS cmd=$CMD gh=$GH_STATE drift=${RECONCILE_DRIFT:-0}"
    ;;
reclaim)
    [ $# -ge 1 ] || die usage "usage: coord.sh reclaim <NNN>" 2
    case "$1" in ''|*[!0-9]*) die usage "NNN must be numeric" 2 ;; esac
    nnn="$(pad "$1")"
    gh_probe
    classify "$nnn"
    [ "$C_STATE" = stalled ] && [ -n "$C_WT" ] || die not-stalled "feature=$nnn state=$C_STATE"
    is_live "$C_WT" && die live "worktree=$C_WT"
    [ -z "$(git -C "$C_WT" status --porcelain 2>/dev/null)" ] || die dirty "worktree=$C_WT (an operator decision: parked(dead-claim))"
    git -C "$C_WT" switch --quiet --detach || die detach-failed "worktree=$C_WT"
    echo "RESULT: PASS cmd=reclaim feature=$nnn worktree=$C_WT detached=yes"
    ;;
unregister)
    if [ $# -ge 1 ]; then
        case "$1" in ''|*[!0-9]*) die usage "NNN must be numeric" 2 ;; esac
        nnn="$(pad "$1")"
        case "$(col "$(row "$nnn")" 3)" in merged|closed|reserved) del_row "$nnn" ;; '') die not-registered "feature=$nnn" ;; *) die still-active "feature=$nnn" ;; esac
        echo "RESULT: PASS cmd=unregister feature=$nnn"
    else
        n0="$(wc -l < "$TSV" | tr -d ' ')"
        tmp="$(mktemp "$STATE_DIR/.streams.XXXXXX")"
        awk -F'\t' -v now="$NOW" '!(($3=="merged"||$3=="closed") && $7!="-" && now-$7 > 7*86400)' "$TSV" > "$tmp" && mv "$tmp" "$TSV"
        echo "RESULT: PASS cmd=unregister pruned=$(( n0 - $(wc -l < "$TSV" | tr -d ' ') ))"
    fi
    ;;
*)
    sed -n '2,24p' "$SELF"
    die usage "" 2
    ;;
esac
