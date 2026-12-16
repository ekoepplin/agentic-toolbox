#!/bin/bash
# test-orchestrate — proves orchestrate.sh (#108) against fake gh, make and
# sandbox.sh, all offline: frontier selection (open sub-issues, ready-for-agent,
# no open blocker), the exit-code → action mapping, the merge gate (review
# verdict, head branch, failing checks), the harness-change sandbox-e2e gate,
# split handling and the report. State lives in files under $D/st; every gh,
# make and sandbox call is appended to $D/gh.log in order.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"
ORCH="$PWD/orchestrate.sh"

fails=0
fail() { echo "test-orchestrate: FAIL: $*" >&2; fails=$((fails + 1)); }

D=""
setup() { # fresh case dir with the three stubs
  D="$(mktemp -d)"
  mkdir -p "$D/st/open" "$D/st/labels" "$D/st/blk" "$D/st/comment" "$D/st/starts" "$D/st/rc" "$D/st/subs" "$D/st/pr" "$D/cache"
  cat > "$D/gh" <<'STUB'
#!/bin/bash
echo "gh $*" >> "$GH_LOG"
json=""; prev=""
for a in "$@"; do [ "$prev" = --json ] && json="$a"; prev="$a"; done
case "$1:$2" in
  api:*)
    case "$2" in
      */sub_issues)
        s="${2#*/issues/}"; s="${s%%/*}"
        cat "$ST/subs/$s" 2>/dev/null ;;
      */dependencies/blocked_by)
        n="${2#*/issues/}"; n="${n%%/*}"
        if [ -f "$ST/blk/$n" ]; then
          while read -r b; do
            [ -n "$b" ] && [ -e "$ST/open/$b" ] && echo "$b"
          done < "$ST/blk/$n"
        fi ;;
    esac ;;
  issue:view)
    n="$3"
    case "$json" in
      "state,labels")
        st=OPEN; [ -e "$ST/open/$n" ] || st=CLOSED
        printf '%s %s\n' "$st" "$(cat "$ST/labels/$n" 2>/dev/null)" ;;
      comments)
        cat "$ST/comment/$n" 2>/dev/null; echo ;;
    esac ;;
  pr:view)
    n="${3##*/pull/}"
    case "$json" in
      body) cat "$ST/pr/$n/body" 2>/dev/null ;;
      headRefName) cat "$ST/pr/$n/head" 2>/dev/null ;;
      statusCheckRollup) cat "$ST/pr/$n/fail" 2>/dev/null || echo 0 ;;
      files) cat "$ST/pr/$n/files" 2>/dev/null ;;
    esac ;;
  pr:merge)
    [ -z "${MERGE_RC:-}" ] || exit "$MERGE_RC"
    rm -f "$ST/open/${3##*/pull/}" ;;
  issue:close)
    rm -f "$ST/open/$3" ;;
esac
exit 0
STUB
  cat > "$D/make" <<'STUB'
#!/bin/bash
echo "make $*" >> "$GH_LOG"
[ "$1" = sandbox-e2e ] && exit "${MAKE_E2E_RC:-0}"
exit 0
STUB
  cat > "$D/sandbox.sh" <<'STUB'
#!/bin/bash
n="$2"
echo "start $n" >> "$GH_LOG"
mkdir -p "$ST/starts"
k=$(( $(cat "$ST/starts/$n" 2>/dev/null || echo 0) + 1 ))
echo "$k" > "$ST/starts/$n"
[ "$k" -le 10 ] || exit 9   # a runaway restart loop must fail the test, not hang it
codes="$(cat "$ST/rc/$n" 2>/dev/null || echo 0)"
code="$(echo $codes | awk -v k="$k" '{ printf "%s", (k <= NF) ? $k : $NF }')"
case "$code" in
  0) echo "https://github.com/o/r/pull/$n"; exit 0 ;;
  2) echo "gh: 429 Too Many Requests" >&2; exit 2 ;;
  1) exit 1 ;;
  *) exit "$code" ;;
esac
STUB
  chmod +x "$D/gh" "$D/make" "$D/sandbox.sh"
  : > "$D/gh.log"
}
issue() { # n [labels] — open, or ready-for-agent with labels
  touch "$D/st/open/$1"
  echo "${2:-ready-for-agent}" > "$D/st/labels/$1"
}
closed() { rm -f "$D/st/open/$1"; }
blk() { echo "$2" > "$D/st/blk/$1"; }          # candidate blockers, one per line
subs() { printf '%s\n' "$2" > "$D/st/subs/$1"; } # sub-issue numbers of a spec
rc() { echo "$2" > "$D/st/rc/$1"; }
comment() { printf '%s\n' "$2" > "$D/st/comment/$1"; }
mkpr() { # n [verdict] [head] [failing-checks]
  mkdir -p "$D/st/pr/$1"
  printf 'RALPH-REVIEW: %s\n' "${2:-pass}" > "$D/st/pr/$1/body"
  echo "${3:-ralph/issue-$1}" > "$D/st/pr/$1/head"
  echo "${4:-0}" > "$D/st/pr/$1/fail"
  : > "$D/st/pr/$1/files"
}
addfile() { echo "$2" >> "$D/st/pr/$1/files"; }

PARALLEL=2; E2E_RC=0; RC=0; MERGE_RC=""
# A looping orchestrate.sh must fail this test, not hang whatever runs it: an
# unfinished build of #108 spun inside the build sandbox for 75 minutes
# (169,172 identical `starting` lines) until it was killed by hand. A watchdog
# kills the run after ORCH_TEST_LIMIT seconds (no GNU timeout on a bare Mac).
ORCH_TEST_LIMIT="${ORCH_TEST_LIMIT:-60}"
run_orch() { # <spec> — runs orchestrate.sh; result in $RC, output in $D/out
  local pid dog
  RC=0
  env GH_LOG="$D/gh.log" ST="$D/st" PATH="$D:$PATH" \
    ORCH_SANDBOX="$D/sandbox.sh" ORCH_CACHE="$D/cache" \
    ORCH_POLL=0 ORCH_BACKOFF=0 ORCH_PARALLEL="$PARALLEL" \
    MAKE_E2E_RC="$E2E_RC" MERGE_RC="$MERGE_RC" \
    bash "$ORCH" o/r "$1" > "$D/out" 2> "$D/err" &
  pid=$!
  # Mark first, then kill: once the run dies, wait returns and stops this dog.
  # The dog takes its sleep down with it and holds no output fd, or a pipe on
  # this test would stay open until the sleep ran out.
  (
    sleep "$ORCH_TEST_LIMIT" & s=$!
    trap 'kill "$s" 2>/dev/null; exit 0' TERM
    wait "$s"
    kill -0 "$pid" 2>/dev/null && touch "$D/hung" && kill -9 "$pid" 2>/dev/null
  ) > /dev/null 2>&1 &
  dog=$!
  wait "$pid" || RC=$?
  kill "$dog" 2>/dev/null || true
  wait "$dog" 2>/dev/null || true
  if [[ -e "$D/hung" ]]; then
    fail "orchestrate.sh o/r $1 still running after ${ORCH_TEST_LIMIT}s — killed (a restart loop?)"
    rm -f "$D/hung"
  fi
}
ln() { grep -nF -e "$1" "$D/gh.log" | head -n1 | cut -d: -f1; }   # first line no.
count() { grep -cF -e "$1" "$D/gh.log" || true; }
report() { cat "$D/cache/orchestrate-o-r-$1.md"; }

[[ -f "$ORCH" ]] || { echo "test-orchestrate: FAIL: $ORCH missing" >&2; exit 1; }

# (a) A, B blocked by A, C independent: three merges in blocker order, spec closed.
setup
issue 1; issue 2; issue 3; blk 2 1; subs 10 "1
2
3"
mkpr 1; mkpr 2; mkpr 3
run_orch 10
[[ $RC -eq 0 ]] || fail "a: exit $RC, want 0"
[[ "$(count 'gh pr merge ')" -eq 3 ]] || fail "a: $(count 'gh pr merge ') merges, want 3"
[[ "$(count 'gh issue close 10 ')" -ge 1 ]] || fail "a: spec #10 not closed"
[[ -n "$(ln 'gh pr merge https://github.com/o/r/pull/1 ')" ]] || fail "a: PR 1 not merged"
[[ "$(ln 'gh pr merge https://github.com/o/r/pull/1 ')" -lt "$(ln 'start 2')" ]] \
  || fail "a: B started before A merged"
report 10 | grep -q 'merged https://github.com/o/r/pull/1' || fail "a: report lacks the merge"

# (b) one ticket handed to the owner (exit 1): others merge, report names it.
setup
issue 1; issue 2; subs 10 "1
2"
mkpr 1; rc 2 1; comment 2 "stuck on the merge gate wording
more detail here"
run_orch 10
[[ $RC -eq 0 ]] || fail "b: exit $RC, want 0"
[[ "$(count 'gh pr merge ')" -eq 1 ]] || fail "b: $(count 'gh pr merge ') merges, want 1"
report 10 | grep -q '#2' || fail "b: report does not name #2"
report 10 | sed -n '/^## Handed to the owner/,/^## /p' | grep -q '#2' \
  || fail "b: #2 not under 'Handed to the owner'"

# (c) merge gate: verdict fail, a failing check, a wrong head — never merged,
# the ticket goes to the owner.
setup
issue 1; issue 2; issue 3; subs 10 "1
2
3"
mkpr 1 fail
mkpr 2 pass ralph/issue-2 1
mkpr 3 pass ralph/issue-99
run_orch 10
[[ $RC -eq 0 ]] || fail "c: exit $RC, want 0"
[[ "$(count 'gh pr merge ')" -eq 0 ]] || fail "c: $(count 'gh pr merge ') merges, want 0"
[[ "$(count '--add-label ready-for-human')" -eq 3 ]] \
  || fail "c: $(count '--add-label ready-for-human') owner handoffs, want 3"

# (d) a needs-owner sub-issue is never started.
setup
issue 1; issue 2; issue 4 "ready-for-agent,needs-owner"; subs 10 "1
2
4"
mkpr 1; mkpr 2
run_orch 10
[[ "$(count 'start 4')" -eq 0 ]] || fail "d: #4 was started"
[[ "$(count 'gh pr merge ')" -eq 2 ]] || fail "d: $(count 'gh pr merge ') merges, want 2"

# (e) a PR touching the harness runs make sandbox-e2e before the next ticket.
setup
PARALLEL=1
issue 1; issue 2; subs 10 "1
2"
mkpr 1; addfile 1 agentic-workflow/ralph/x.sh; mkpr 2
run_orch 10
[[ "$(ln 'start 1')" -lt "$(ln 'gh pr merge https://github.com/o/r/pull/1 ')" ]] \
  || fail "e: PR 1 merged before its start"
[[ "$(ln 'gh pr merge https://github.com/o/r/pull/1 ')" -lt "$(ln 'make sandbox-e2e')" ]] \
  || fail "e: no sandbox-e2e after the harness merge"
[[ "$(ln 'make sandbox-e2e')" -lt "$(ln 'start 2')" ]] || fail "e: ticket 2 started before sandbox-e2e"
# ... and red sandbox-e2e stops the run: nothing more starts, exit 1, reported.
setup
PARALLEL=1; E2E_RC=1
issue 1; issue 2; subs 10 "1
2"
mkpr 1; addfile 1 sandbox/ralph/mixin.sh; mkpr 2
run_orch 10
[[ $RC -eq 1 ]] || fail "e-red: exit $RC, want 1"
[[ "$(count 'start 2')" -eq 0 ]] || fail "e-red: #2 started after the red sandbox-e2e"
report 10 | grep -qi 'stopped' || fail "e-red: report does not say stopped"
PARALLEL=2; E2E_RC=0

# (f) a split (rc 4, "split into #41 #42") puts the children in the frontier,
# the parent closes when its children are closed.
setup
issue 5; subs 10 5
rc 5 4; comment 5 "refine: over the plan size limit — split into #41 #42"
issue 41; issue 42; mkpr 41; mkpr 42
run_orch 10
[[ "$(count 'start 41')" -ge 1 && "$(count 'start 42')" -ge 1 ]] || fail "f: children not started"
[[ "$(count 'gh pr merge ')" -eq 2 ]] || fail "f: $(count 'gh pr merge ') merges, want 2"
[[ "$(count 'gh issue close 5 ')" -ge 1 ]] || fail "f: split parent #5 not closed"
report 10 | sed -n '/^## Split parents/,/^## /p' | grep -q '#5' \
  || fail "f: #5 not under 'Split parents'"

# (g) exit codes: 3 restarts once then owner · 7 is skipped · 2 with a 429
# restarts and merges.
setup
issue 1; subs 10 1; rc 1 3
run_orch 10
[[ "$(count 'start 1')" -eq 2 ]] || fail "g-3: $(count 'start 1') starts, want 2 (one restart)"
[[ "$(count '--add-label ready-for-human')" -eq 1 ]] || fail "g-3: not handed to the owner after the second 3"
[[ "$(count 'gh pr merge ')" -eq 0 ]] || fail "g-3: merged without a PR"

setup
issue 1; subs 10 1; rc 1 7
run_orch 10
report 10 | grep -q 'skipped #1 (exit 7)' || fail "g-7: #1 not named as skipped"

setup
issue 1; subs 10 1; rc 1 "2 0"; mkpr 1
run_orch 10
[[ "$(count 'start 1')" -eq 2 ]] || fail "g-2: $(count 'start 1') starts, want 2 (one restart)"
[[ "$(count 'gh pr merge ')" -eq 1 ]] || fail "g-2: not merged after the restart"

# (g-merge) a failing gh pr merge marks the ticket handled: no restart loop.
setup
MERGE_RC=1
issue 1; subs 10 1; mkpr 1
run_orch 10
[[ "$(count 'start 1')" -eq 1 ]] || fail "g-merge: $(count 'start 1') starts, want 1 (no restart after a failed merge)"
[[ "$(count 'gh pr merge ')" -eq 1 ]] || fail "g-merge: $(count 'gh pr merge ') merges, want 1"
report 10 | grep -q 'skipped #1 (merge failed)' || fail "g-merge: #1 not named as skipped"
MERGE_RC=""

[[ $fails -eq 0 ]] || { echo "test-orchestrate: $fails failed" >&2; exit 1; }
echo "test-orchestrate: ok"
