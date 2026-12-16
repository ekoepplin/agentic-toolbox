#!/bin/bash
# test-run-record — one JSON record per ralph run, and the table over the log
# (#95). Two halves:
#   record  run-record.sh appends one valid JSON line per run, comments the
#           same summary on the ticket as the bot, records a non-numeric field
#           as null, and — with no jq, no writable log or a failing comment —
#           reports on stderr and still exits 0 (recording never fails a run).
#   driver  sandbox.sh's driver records exactly once on every exit path, with
#           the counts the run left in its own log.
# Stubs gh, sbx, docker and pi; throwaway repos. No model, no sandbox, no
# network. Runs on the Mac (bash 3.2).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$(cd "$here/../.." && pwd)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/repo"
fails=0
bad() { echo "$1" >&2; fails=$((fails + 1)); }

# --- record half ----------------------------------------------------------------
export PATH="$tmp/bin:$PATH"
export GH_LOG="$tmp/comments" GH_CALLS="$tmp/calls"
: > "$GH_LOG"; : > "$GH_CALLS"
cat > "$tmp/bin/gh" <<STUB
#!/bin/bash
if [[ "\$1" == issue && "\$2" == comment ]]; then
  cat >> "$GH_LOG"
  echo "gh issue comment \$*" >> "$GH_CALLS"
  [[ -n "\${GH_COMMENT_FAIL:-}" ]] && exit 1
  exit 0
fi
exit 0
STUB
chmod +x "$tmp/bin/gh"

log="$tmp/runs.jsonl"
"$here/run-record.sh" record o/r 7 "$log" \
  repo=o/r issue=7 start=1000 duration_s=120 \
  refine_model=anthropic/claude-opus-5-5 build_model=vllm-hpzgx/qwen \
  review_model=anthropic/claude-opus-5-5 refine_attempts=1 iterations=2 \
  review_rounds=1 hidden=red exit=0 pr=https://github.com/o/r/pull/1 \
  || bad "record: exit code was not 0"

[[ "$(wc -l < "$log" | tr -d ' ')" == 1 ]] || bad "record: $log holds $(wc -l < "$log" | tr -d ' ') lines, want 1"
jq -e . "$log" >/dev/null 2>&1 || bad "record: the line is not valid JSON"
for kv in 'repo=o/r' 'issue=7' 'duration_s=120' 'iterations=2' 'review_rounds=1' 'exit=0'; do
  k="${kv%%=*}"; v="${kv#*=}"
  got="$(jq -r ".$k" "$log")"
  [[ "$got" == "$v" ]] || bad "record: .$k is '$got', want '$v'"
done
# Numbers stay numbers, strings stay strings.
[[ "$(jq -r '.iterations | type' "$log")" == number ]] || bad "record: iterations is not a JSON number"
[[ "$(jq -r '.pr | type' "$log")" == string ]] || bad "record: pr is not a JSON string"
# The ticket comment carries the same record as the bot.
grep -qF "datadidact" /dev/null 2>/dev/null || true
grep -q "issue comment 7 --repo o/r" "$GH_CALLS" || bad "record: no ticket comment"
grep -qF "$(tail -n1 "$log")" "$GH_LOG" || bad "record: the comment does not carry the record"

# A non-numeric numeric field is recorded as null, not as a string.
"$here/run-record.sh" record o/r 8 "$log" exit=2 iterations=abc >/dev/null 2>&1
[[ "$(jq -r '.iterations | type' "$log" | tail -n1)" == null ]] || bad "record: iterations=abc was not recorded as null"
[[ "$(jq -r '.exit' "$log" | tail -n1)" == 2 ]] || bad "record: exit=2 was not recorded"

# A failing comment and a missing jq are reported, never fatal.
GH_COMMENT_FAIL=1 "$here/run-record.sh" record o/r 9 "$log" exit=1 >/dev/null 2>&1 \
  || bad "record: a failing comment changed the exit code"
empty="$(mktemp -u "$tmp/nojq.XXXXXX")"
PATH="$empty" "$here/run-record.sh" record o/r 10 "$log" exit=0 2>"$tmp/nojq.err" \
  || bad "record: no jq changed the exit code"
grep -q "jq not found" "$tmp/nojq.err" || bad "record: no jq was not reported"
ro="$tmp/ro.jsonl"
"$here/run-record.sh" record o/r 11 "$ro" exit=0 >/dev/null 2>&1
"$here/run-record.sh" record o/r 12 "/nonexistent-dir/runs.jsonl" exit=0 2>"$tmp/ro.err" \
  || bad "record: an unwritable log changed the exit code"
grep -q "run-record:" "$tmp/ro.err" || bad "record: an unwritable log was not reported"

# The table over the log.
out="$("$here/run-record.sh" report "$log" 2>&1)" || bad "report: exit code was not 0"
for m in runs 'mean iterations' 'review-fail rate' 'per build model' 'per refine model' 'vllm-hpzgx/qwen'; do
  grep -qF "$m" <<<"$out" || bad "report: missing '$m'"
done
: > "$tmp/empty.jsonl"
"$here/run-record.sh" report "$tmp/empty.jsonl" >/dev/null 2>&1 \
  || bad "report: an empty log changed the exit code"

# Green means exit 0 *and* a PR. A run killed mid-phase leaves exit 0 behind
# with no PR, and counting it made the table overstate the green rate (#95).
"$here/run-record.sh" record o/r 13 "$log" exit=0 pr= >/dev/null 2>&1
out="$("$here/run-record.sh" report "$log" 2>&1 | tr '\t' ' ')"
# The log now holds four records, one of them green (issue 7). The record with
# exit 0 and no PR must not join it.
[[ "$(sed -n 2p <<<"$out")" == 4 ]] || bad "report: the run count is wrong ($(sed -n 2p <<<"$out"))"
[[ "$(sed -n 4p <<<"$out")" == "1 of 4 (25%)" ]] \
  || bad "report: exit 0 without a PR counted as green ($(sed -n 4p <<<"$out"))"

# column(1) is not in the DHI shell sandbox image, so a report that pipes into
# it fails there (#189). A PATH with no column must still print the raw TSV.
# The stub is an empty dir on PATH ahead of everything, with only the handful
# of commands the script needs linked into it — `column` is simply not there.
mkdir -p "$tmp/minbin"
for c in bash sh cat dirname sed tr grep mktemp rm jq awk printf; do
  p="$(command -v "$c" 2>/dev/null)" && ln -sf "$p" "$tmp/minbin/$c"
done
PATH="$tmp/minbin" command -v column > /dev/null 2>&1 \
  && bad "the minimal PATH still has column(1); this check would prove nothing"
rc=0
PATH="$tmp/minbin" "$here/run-record.sh" report "$log" > "$tmp/nocol.out" 2>&1 || rc=$?
grep -qE 'runs' "$tmp/nocol.out" \
  || bad "report: no column on PATH printed nothing (rc $rc, output: $(head -1 "$tmp/nocol.out"))"

# --- driver half ----------------------------------------------------------------
# The driver's phases are stubbed; the record it leaves must hold the counts
# the run left in its own log, and exactly one line per run.
cat > "$tmp/bin/docker" <<'STUB'
#!/bin/bash
exit 0
STUB
# sandbox.sh reads the target's default branch to pin its clone (#176).
cat > "$tmp/bin/gh" <<'GHESTUB'
#!/bin/bash
case "$*" in
  "repo view"*) echo master ;;
  *) exit 0 ;;
esac
GHESTUB
chmod +x "$tmp/bin/gh"
cat > "$tmp/bin/sbx" <<'STUB'
#!/bin/bash
log() { echo "$*" >> "$STUB_LOG"; }
case "$1" in
  ls) exit 0 ;;
  create|rm) exit 0 ;;
esac
shift
envs=""; stdin=0
while [[ "$1" == -* ]]; do
  case "$1" in
    -e) envs="$envs $2"; shift 2 ;;
    -i) stdin=1; shift ;;
    *) shift ;;
  esac
done
sb="$1"; shift
case "$*" in
  *"api.anthropic.com"*) echo "Blocked by local rule for api.anthropic.com:443"; exit 0 ;;
  "sh -c echo "*|"cat /home/agent/.ralph-kit") exit 0 ;;
esac
if [[ "$3" == *RALPH_PHASE* ]]; then
  ph="$9"
  if [[ "$ph" == base ]]; then echo 0123456789abcdef; exit 0; fi
  # Each phase prints what the real phase would print, so the driver's counts
  # have something to read.
  case "$ph" in
    build) [[ -n "${DRIVER_MODEL:-}" ]] && echo "ralph-pi: backend=vllm model=$DRIVER_MODEL issue=#7"
           # A run killed mid-build: the phase never ends on its own.
           [[ -n "${DRIVER_HANG:-}" ]] && { echo "── build hanging" >&2; exec sleep 60; }
           echo "ralph-pi: Verify + scope gate green after iter ${DRIVER_ITERS:-1}" ;;
    judge) [[ -n "${DRIVER_RED:-}" ]] && echo "ralph-pi: hidden checks red on abc1234"
           echo "ralph-pi: PR https://github.com/o/r/pull/9" ;;
  esac
  log "── $ph in $sb${envs}"
  set -- $(cat "$STUB_SEQ_FILE")
  want="${1%%:*}"; rc="${1##*:}"
  [[ "$want" == "$ph" ]] || exit 99
  shift; echo "$*" > "$STUB_SEQ_FILE"
  exit "$rc"
fi
if [[ $stdin -eq 1 ]]; then cat > /dev/null; else echo content; fi
STUB
chmod +x "$tmp/bin/"*

# The driver is driven as a detached run, as on the Mac: the front end starts
# it with setsid, waits, and reads the exit code and the PR back. That is also
# how the record gets made — by the driver's EXIT trap, once per run.
driver() { # <name> <expected exit> <phase:rc ...> -- <expected record fields>
  local name="$1" want="$2" seq="" rc=0 pr log runs
  shift 2
  while [[ "$1" != -- ]]; do seq="$seq $1"; shift; done
  shift
  runs="$tmp/home-$name/.cache/ralph-sandbox"
  mkdir -p "$runs"
  echo "$seq" > "$tmp/$name.seq"
  # Exactly as the front end runs it: stdout and stderr both go to the run's
  # log, which is where record_counts reads the counts back from.
  RALPH_SANDBOX_DRIVER=1 STUB_LOG="$runs/$name.sbxlog" STUB_SEQ_FILE="$tmp/$name.seq" \
    HOME="$tmp/home-$name" PATH="$tmp/bin:$PATH" \
    "$root/agentic-workflow/ralph/sandbox.sh" o/r 7 > "$runs/o-r-7.log" 2>&1 || rc=$?
  [[ "$rc" == "$want" ]] || bad "driver $name: exit $rc, want $want ($(tail -n3 "$tmp/$name.out" | tr '\n' ' '))"
  local rlog="$tmp/home-$name/.cache/ralph/runs.jsonl"
  local n
  n="$(wc -l < "$rlog" 2>/dev/null | tr -d ' ')"
  [[ "$n" == 1 ]] || { bad "driver $name: $rlog holds ${n:-0} records, want 1"; return; }
  jq -e . "$rlog" >/dev/null 2>&1 || { bad "driver $name: the record is not valid JSON"; return; }
  for kv in "$@"; do
    local k="${kv%%=*}" v="${kv#*=}" g
    g="$(jq -r ".$k" "$rlog")"
    [[ "$g" == "$v" ]] || bad "driver $name: .$k is '$g', want '$v'"
  done
  # The PR URL ends up in the run's log, where the front end reads it back
  # and prints it on stdout.
  if [[ "$want" == 0 ]]; then
    grep -qF "https://github.com/o/r/pull/9" "$runs/o-r-7.log" \
      || bad "driver $name: no PR URL in the run's log"
  fi
}

DRIVER_ITERS=3 driver green 0 refine:0 grill:0 build:0 judge:0 -- \
  repo=o/r issue=7 exit=0 iterations=3 review_rounds=0 hidden=green \
  pr=https://github.com/o/r/pull/9 refine_attempts=1
DRIVER_ITERS=3 driver hidden-red 1 refine:0 grill:0 build:0 judge:1 build:0 judge:1 -- \
  exit=1 iterations=3 review_rounds=1 hidden=green
driver refine-refused 2 refine:2 -- \
  exit=2 iterations=0 review_rounds=0 hidden=unknown
driver judge-error 5 refine:0 grill:0 build:0 judge:5 -- \
  exit=5 review_rounds=0 hidden=green
# After a re-refine the branch starts over, so the iterations recorded are
# the ones the last build took (the stub reports 1 for it).
DRIVER_ITERS=3 driver rerefine 0 refine:0 grill:0 build:1 rerefine:0 build:0 judge:0 -- \
  exit=0 refine_attempts=2 review_rounds=0 hidden=green
# A split found by the re-refine ends the run before that refine counts: the
# ticket was refined once.
driver split 4 refine:0 grill:0 build:1 rerefine:4 -- \
  exit=4 refine_attempts=1 review_rounds=0 hidden=unknown
# The hidden checks' red line comes from the build sandbox's pi-afk.sh, which
# the stub prints in the judge phase.
DRIVER_ITERS=3 DRIVER_RED=1 driver hidden-red-line 0 refine:0 grill:0 build:0 judge:0 -- \
  exit=0 hidden=red iterations=3

# The build model is the one pi-once.sh resolved inside the build sandbox and
# printed, not the driver's guess: `qwen` there could be any vLLM default, and
# the per-model table exists to tell `qwen` from `qwen:high`.
DRIVER_MODEL=vllm-hpzgx/qwen:high driver model-from-log 0 refine:0 grill:0 build:0 judge:0 -- \
  exit=0 build_model=vllm-hpzgx/qwen:high
# No build ran, so no model line: the driver's own guess stays.
driver model-fallback 2 refine:2 -- exit=2 build_model=qwen

# A run killed by TERM records 143, not the exit status of whatever command ran
# last (it was 0 on #108). And it is recorded at once, not when the phase ends.
name=killed; runs="$tmp/home-$name/.cache/ralph-sandbox"; mkdir -p "$runs"
echo "refine:0 grill:0 build:0 judge:0" > "$tmp/$name.seq"
DRIVER_HANG=1 RALPH_SANDBOX_DRIVER=1 STUB_LOG="$runs/$name.sbxlog" STUB_SEQ_FILE="$tmp/$name.seq" \
  HOME="$tmp/home-$name" PATH="$tmp/bin:$PATH" \
  "$root/agentic-workflow/ralph/sandbox.sh" o/r 7 > "$runs/o-r-7.log" 2>&1 &
dpid=$!
for _ in $(seq 1 100); do grep -q 'build hanging' "$runs/o-r-7.log" 2>/dev/null && break; sleep 0.1; done
kill -TERM "$dpid"
t0=$SECONDS; rc=0; wait "$dpid" || rc=$?
pkill -f 'sleep 60' 2>/dev/null || true
(( SECONDS - t0 < 10 )) || bad "killed: the driver took $((SECONDS - t0)) s to stop after TERM"
[[ "$rc" == 143 ]] || bad "killed: driver exit $rc, want 143"
rlog="$tmp/home-$name/.cache/ralph/runs.jsonl"
[[ "$(wc -l < "$rlog" 2>/dev/null | tr -d ' ')" == 1 ]] || bad "killed: want exactly 1 record"
[[ "$(jq -r .exit "$rlog" 2>/dev/null)" == 143 ]] || bad "killed: .exit is '$(jq -r .exit "$rlog" 2>/dev/null)', want 143"

if (( fails )); then
  echo "test-run-record: FAILED"
  exit 1
fi
echo "test-run-record: ok"
