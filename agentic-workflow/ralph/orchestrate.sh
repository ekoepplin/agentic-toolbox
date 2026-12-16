#!/bin/bash
# orchestrate.sh — work a spec's open sub-issues to done without the owner
# (issue #108, decision 2026-12-06 in docs/harnesses/sandbox.md). The owner
# refined the goal with Opus once (grill → spec → tickets); one command then
# starts sandbox.sh per ticket and acts on its exit code. No model calls here:
# the tracker (GitHub issues) is the queue, sandbox.sh does the work.
#
#   orchestrate.sh <owner/repo> <spec-issue>
#
# Selection: the spec's open sub-issues (sub-issue list order, the /to-tickets
# map order), filtered to ready-for-agent with no open blocker. Everything
# else (needs-owner, ready-for-human, needs-triage, wontfix, blocked) is left
# alone and re-checked every round, so a merge unblocks the tickets behind it.
#
# Exit code of a ticket → action:
#   0  PR on stdout → merge gate (review verdict `pass` in the PR body, head
#      ralph/issue-N, no failing check) → merge with --admin --delete-branch;
#      the PR's `Closes #N` closes the ticket. Gate red → the owner.
#   1  the loop already labelled the ticket — record its reason, carry on.
#   2  refused or infra: with 429/rate limit in stderr, back off and restart
#      (max 2 restarts); otherwise skip.
#   3  green without a commit — restart once, then the owner.
#   4  a split ("split into #a #b" in the last comment, any exit code): the
#      children join the frontier; the parent closes with its last child.
#   5  hidden checks or review error → the owner.
#   other → skipped, named in the report.
#
# After merging a PR that touched agentic-workflow/ralph/ or sandbox/,
# `make sandbox-e2e` runs before the next ticket; red stops the run.
# `make check` runs before the first ticket as the baseline.
#
# Report: one Markdown block on stdout and in
# ~/.cache/ralph/orchestrate-<owner>-<repo>-<spec>.md — merged, handed to the
# owner, split parents, skipped, and whether the spec could close.
#
# Overrides: ORCH_SANDBOX (the sandbox.sh to call), ORCH_MAKE, ORCH_CACHE,
# ORCH_PARALLEL (default 2), ORCH_POLL (default 5 s), ORCH_BACKOFF (default
# 900 s). Portable to macOS's stock bash 3.2 (no wait -n, no declare -A).
set -uo pipefail

usage() { echo "Usage: $0 <owner/repo> <spec-issue>" >&2; exit 2; }
TARGET="${1:-}"; SPEC="${2:-}"
[[ "$TARGET" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && "$SPEC" =~ ^[0-9]+$ ]] || usage

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
# shellcheck source=/dev/null
source "$ROOT/agentic-workflow/ralph/lib.sh"   # ralph_review_verdict only
R="$TARGET"
ORCH_SANDBOX="${ORCH_SANDBOX:-$ROOT/agentic-workflow/ralph/sandbox.sh}"
ORCH_MAKE="${ORCH_MAKE:-make}"
ORCH_CACHE="${ORCH_CACHE:-$HOME/.cache/ralph}"
ORCH_PARALLEL="${ORCH_PARALLEL:-2}"
ORCH_POLL="${ORCH_POLL:-5}"
ORCH_BACKOFF="${ORCH_BACKOFF:-900}"

say() { echo "orchestrate: $*" >&2; }
w="$(mktemp -d)"
trap 'rm -rf "$w"' EXIT

# Report lines, collected as they happen: merged, owner, split parents, skipped.
rep_merged=""; rep_owner=""; rep_split=""; rep_skip=""
spec_state=open
stopped=0
queue=""; running=""; handled=""; splitp=""

# --- State helpers -----------------------------------------------------------

issue_state() { # n → "STATE labels-joined-by-comma"
  gh issue view "$1" --repo "$R" --json state,labels \
    --jq '.state + " " + ([.labels[].name]|join(","))'
}
last_comment() { # n → the ticket's last comment (empty when there is none)
  gh issue view "$1" --repo "$R" --json comments --jq '.comments[-1].body' 2>/dev/null || true
}
in_list() { case " ${2:-} " in *" $1 "*) return 0 ;; esac; return 1; }

append_queue() { # n... — add to the frontier, in order, no duplicates
  local n
  for n in "$@"; do
    in_list "$n" "$queue" || queue="$queue $n"
  done
}
mark_handled() { handled="$handled $1"; }
remove_running() {
  local out="" x
  for x in $running; do [[ "$x" == "$1" ]] || out="$out $x"; done
  running="$out"
}
n_running() { set -- $running; printf %s "$#"; }
restarts() { cat "$w/$1.restarts" 2>/dev/null || echo 0; }
bump_restarts() { echo $(( $(restarts "$1") + 1 )) > "$w/$1.restarts"; }

eligible() { # n → 0 when it may start now
  local n="$1" st state labels bad b
  in_list "$n" "$handled" && return 1
  in_list "$n" "$splitp" && return 1
  in_list "$n" "$running" && return 1
  in_list "$n" "$queue" || return 1
  st="$(issue_state "$n")" || return 1
  state="${st%% *}"; labels="${st#* }"
  [[ "$state" == OPEN ]] || return 1
  [[ ",$labels," == *,ready-for-agent,* ]] || return 1
  for bad in needs-owner ready-for-human needs-triage wontfix; do
    [[ ",$labels," != *,$bad,* ]] || return 1
  done
  b="$(gh api "repos/$R/issues/$n/dependencies/blocked_by" \
    --jq '.[]|select(.state=="open")|.number')" || return 1
  [[ -z "$b" ]] || return 1
  return 0
}

start() { # n — one sandbox.sh run per ticket; it prints the PR URL on rc 0
  local n="$1"
  say "starting $R#$n"
  "$ORCH_SANDBOX" "$R" "$n" > "$w/$n.out" 2> "$w/$n.err" &
  echo $! > "$w/$n.pid"
  running="$running $n"
}

# --- Actions -------------------------------------------------------------------

owner() { # n reason — label ready-for-human, record why
  local n="$1" reason="$2"
  say "#$n goes to the owner: $reason"
  gh issue edit "$n" --repo "$R" --add-label ready-for-human --remove-label ready-for-agent \
    || say "cannot relabel #$n — do it by hand"
  rep_owner="$rep_owner- #$n — $reason
"
  mark_handled "$n"
}

gate() { # pr n → 0 when the merge gate passes; else prints the reason, returns 1
  local pr="$1" n="$2" v head fails
  gh pr view "$pr" --repo "$R" --json body --jq .body > "$w/$n.prbody" 2>/dev/null
  v="$(ralph_review_verdict "$w/$n.prbody")"
  [[ "$v" == pass ]] || { echo "review verdict is '$v'"; return 1; }
  head="$(gh pr view "$pr" --repo "$R" --json headRefName --jq .headRefName)"
  [[ "$head" == "ralph/issue-$n" ]] || { echo "head is '$head', not ralph/issue-$n"; return 1; }
  fails="$(gh pr view "$pr" --repo "$R" --json statusCheckRollup \
    --jq '[.statusCheckRollup[]?|(.conclusion // .state // "")|ascii_upcase|select(test("FAIL|ERROR|CANCEL|TIMED_OUT|ACTION_REQUIRED"))]|length')"
  [[ "$fails" == 0 ]] || { echo "$fails check(s) failing"; return 1; }
  return 0
}

merge_and_maybe_stop() { # pr n — merge, record; sandbox-e2e when the PR touched the harness
  local pr="$1" n="$2" why files
  if ! why="$(gate "$pr" "$n")"; then
    owner "$n" "merge gate: $why"
    return
  fi
  gh pr merge "$pr" --repo "$R" --merge --admin --delete-branch \
    || { rep_skip="$rep_skip- skipped #$n (merge failed)
"; mark_handled "$n"; return; }
  say "merged $pr"
  rep_merged="$rep_merged- merged $pr → #$n
"
  mark_handled "$n"
  files="$(gh pr view "$pr" --repo "$R" --json files --jq '.files[].path' 2>/dev/null)" || files=""
  if printf '%s\n' "$files" | grep -qE '^(agentic-workflow/ralph/|sandbox/)'; then
    say "#$n touched the harness — make sandbox-e2e before the next ticket"
    if ! (cd "$ROOT" && "$ORCH_MAKE" sandbox-e2e); then
      rep_skip="$rep_skip- stopped: sandbox-e2e failed after $pr
"
      stopped=1
    fi
  fi
}

handle() { # n rc — act on one finished sandbox.sh run
  local n="$1" rc="$2" last url children
  last="$(last_comment "$n")"
  if printf '%s\n' "$last" | grep -q 'split into'; then
    children="$(printf '%s\n' "$last" | grep -oE '#[0-9]+' | tr -d '#')"
    if [[ -z "$children" ]]; then
      rep_skip="$rep_skip- skipped #$n (split comment names no child)
"; mark_handled "$n"; return
    fi
    printf '%s\n' $children > "$w/split-$n.children"
    splitp="$splitp $n"
    rep_split="$rep_split- split parent #$n → $(printf '#%s ' $children)
"
    say "#$n split — $(printf '#%s' $children) join the frontier"
    append_queue $children
    return
  fi
  case "$rc" in
    0)
      url="$(grep -oE 'https://github.com/[^ ]+/pull/[0-9]+' "$w/$n.out" 2>/dev/null | tail -n1)"
      if [[ -z "$url" ]]; then
        rep_skip="$rep_skip- skipped #$n (exit 0 without a PR URL)
"; mark_handled "$n"; return
      fi
      merge_and_maybe_stop "$url" "$n" ;;
    1)
      # The loop labelled the ticket itself; record its reason and carry on.
      rep_owner="$rep_owner- #$n — $(printf '%s\n' "$last" | head -n1)
"
      mark_handled "$n" ;;
    2)
      if grep -qiE '429|rate.?limit' "$w/$n.err" 2>/dev/null \
        && [[ "$(restarts "$n")" -lt 2 ]]; then
        say "#$n hit a rate limit — backing off ${ORCH_BACKOFF}s, restart $(($(restarts "$n") + 1))/2"
        bump_restarts "$n"; sleep "$ORCH_BACKOFF"; start "$n"
      else
        rep_skip="$rep_skip- skipped #$n (exit 2, rate limit not recoverable)
"; mark_handled "$n"
      fi ;;
    3)
      if [[ ! -f "$w/$n.restart3" ]]; then
        touch "$w/$n.restart3"
        say "#$n green without a commit — restarting once"
        start "$n"
      else
        owner "$n" "green without a commit"
      fi ;;
    5)
      owner "$n" "review or hidden checks error" ;;
    *)
      rep_skip="$rep_skip- skipped #$n (exit $rc)
"; mark_handled "$n" ;;
  esac
}

drain() { # wait for the running tickets, without handling or merging
  local n pid
  for n in $running; do
    pid="$(cat "$w/$n.pid" 2>/dev/null)" || continue
    while [[ -n "$pid" ]] && kill -0 "$pid" 2>/dev/null; do sleep "$ORCH_POLL"; done
    wait "$pid" 2>/dev/null || true
    remove_running "$n"
  done
}

close_split_parents() { # a split parent closes with its last child
  local n c st all next=""
  for n in $splitp; do
    [[ -s "$w/split-$n.children" ]] || { next="$next $n"; continue; }
    all=1
    for c in $(cat "$w/split-$n.children"); do
      st="$(issue_state "$c")" || { all=0; break; }
      [[ "${st%% *}" == CLOSED ]] || { all=0; break; }
    done
    if [[ $all -eq 1 ]]; then
      say "all children of split parent #$n are closed — closing it"
      gh issue close "$n" --repo "$R" || say "cannot close #$n — close it by hand"
    else
      next="$next $n"
    fi
  done
  splitp="$next"
}

close_spec() { # the spec closes when no sub-issue is open
  local subs n st
  subs="$(gh api "repos/$R/issues/$SPEC/sub_issues" --jq '.[].number' 2>/dev/null)" || return
  [[ -n "$(printf '%s' "$subs" | tr -d '[:space:]')" ]] || return
  for n in $subs; do
    st="$(issue_state "$n")" || continue
    [[ "${st%% *}" == OPEN ]] && return
  done
  gh issue close "$SPEC" --repo "$R" || say "cannot close spec #$SPEC — close it by hand"
  spec_state=closed
}

report() {
  local body f="$ORCH_CACHE/orchestrate-${TARGET/\//-}-$SPEC.md"
  body="# orchestrate: $TARGET spec #$SPEC
- generated: $(date +%FT%T)

## Merged
$( [[ -n "$rep_merged" ]] && printf '%s' "$rep_merged" || echo "- (none)")

## Handed to the owner
$( [[ -n "$rep_owner" ]] && printf '%s' "$rep_owner" || echo "- (none)")

## Split parents
$( [[ -n "$rep_split" ]] && printf '%s' "$rep_split" || echo "- (none)")

## Skipped
$( [[ -n "$rep_skip" ]] && printf '%s' "$rep_skip" || echo "- (none)")

## Spec
$(case "$spec_state" in
     closed) echo "- spec #$SPEC: closed — every sub-issue is closed" ;;
     open)   echo "- spec #$SPEC: still open" ;;
     *)      echo "- spec #$SPEC: not evaluated (stopped)" ;;
   esac)"
  printf '%s\n' "$body"
  if mkdir -p "$ORCH_CACHE" 2>/dev/null && printf '%s\n' "$body" > "$f" 2>/dev/null; then
    say "report written to $f"
  else
    say "cannot write the report to $f"
  fi
}

# --- Main ----------------------------------------------------------------------

[[ -x "$ORCH_SANDBOX" ]] || { echo "orchestrate: $ORCH_SANDBOX is not executable" >&2; exit 2; }
if ! (cd "$ROOT" && "$ORCH_MAKE" check); then
  say "$ORCH_MAKE check is red in $ROOT — not orchestrating"
  exit 2
fi

queue="$(printf '%s\n' "$(gh api "repos/$R/issues/$SPEC/sub_issues" --jq '.[].number' \
  || { echo "orchestrate: cannot read #$SPEC's sub-issues of $R" >&2; exit 2; })" | tr '\n' ' ')"
say "orchestrate: $R spec #$SPEC, sub-issues:$queue"

while :; do
  if [[ $stopped -eq 0 ]]; then
    run="$(n_running)"
    for n in $queue; do
      (( run < ORCH_PARALLEL )) || break
      if eligible "$n"; then start "$n"; run=$((run + 1)); fi
    done
  fi
  for n in $running; do
    pid="$(cat "$w/$n.pid" 2>/dev/null)" || continue
    kill -0 "$pid" 2>/dev/null && continue
    wait "$pid"; rc=$?
    remove_running "$n"
    if [[ $stopped -eq 0 ]]; then
      handle "$n" "$rc"
    else
      say "#$n finished (exit $rc) — the run is stopped, not acting on it"
      mark_handled "$n"
    fi
  done
  if [[ $stopped -eq 1 ]]; then drain; break; fi
  close_split_parents
  if [[ -z "$running" ]]; then
    any=0
    for n in $queue; do eligible "$n" && { any=1; break; }; done
    [[ $any -eq 1 ]] || break
  fi
  sleep "$ORCH_POLL"
done

if [[ $stopped -eq 0 ]]; then
  close_split_parents
  close_spec
fi

report
exit "$stopped"
