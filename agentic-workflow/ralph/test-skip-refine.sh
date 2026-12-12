#!/bin/bash
# test-skip-refine — sandbox.sh skips refine when the ticket already carries a
# usable plan (#99): the driver runs the check phase first and goes straight
# to the build sandbox when the plan is usable (check exits 0), refining only
# when the plan is missing or unusable (check exits 2); --refine always runs
# refine and never reaches pi-afk.sh. Stubs sbx and docker; no sandbox, no
# network. Runs on the Mac (bash 3.2).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"

printf '#!/bin/bash\nexit 0\n' > "$tmp/bin/docker"
# sbx: no sandbox exists at first (so both are created); phases take their
# exit code from $STUB_SEQ ("phase:rc ..."), in order; every call is logged.
cat > "$tmp/bin/sbx" <<'STUB'
#!/bin/bash
log() { echo "$*" >> "$STUB_LOG"; }
case "$1" in
  ls) exit 0 ;;
  create) log "create $*"; exit 0 ;;
  rm) log "rm $*"; exit 0 ;;
esac
shift  # exec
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
  *"api.anthropic.com"*) [[ -n "${STUB_OPEN:-}" ]] && echo '{"data":[]}' || echo "Blocked by local rule for api.anthropic.com:443"; exit 0 ;;
  "sh -c echo "*|"cat /home/agent/.ralph-kit") exit 0 ;;
esac
if [[ "$3" == *RALPH_PHASE* ]]; then
  ph="$9"; extra="${*:10}"
  if [[ "$ph" == base ]]; then echo 0123456789abcdef; exit 0; fi
  # shellcheck disable=SC2046  # word-split the remaining sequence
  set -- $(cat "$STUB_SEQ_FILE")
  want="${1%%:*}"; rc="${1##*:}"
  [[ "$want" == "$ph" ]] || { log "UNEXPECTED $ph (wanted $want)"; exit 99; }
  shift; echo "$*" > "$STUB_SEQ_FILE"
  log "$ph in $sb${envs}${extra:+ args:$extra}"
  exit "$rc"
fi
if [[ $stdin -eq 1 ]]; then cat > /dev/null; log "carry ${!#} to $sb"; else echo content; fi
STUB
chmod +x "$tmp/bin/"*

fail=0
O=ralph-o-r; B=ralph-o-r-build
# scenario <name> <expected exit> <phase:rc ...> -- <expected log lines...>
scenario() {
  local name="$1" want="$2" seq="" rc=0
  shift 2
  while [[ "$1" != -- ]]; do seq="$seq $1"; shift; done
  shift
  export STUB_LOG="$tmp/$name.log" STUB_SEQ_FILE="$tmp/$name.seq"
  : > "$STUB_LOG"; echo "$seq" > "$STUB_SEQ_FILE"
  RALPH_SANDBOX_DRIVER=1 HOME="$tmp/home-$name" PATH="$tmp/bin:$PATH" \
    bash "$here/sandbox.sh" o/r 7 ${SCEN_ARGS:-} > "$tmp/$name.out" 2>&1 || rc=$?
  local got
  got="$(grep -v -e '^create' -e '^rm' "$STUB_LOG" || true)"
  if [[ "$rc" != "$want" ]]; then
    echo "$name: exit $rc, want $want"; fail=1
  fi
  local expected
  expected="$(printf '%s\n' "$@")"
  if [[ "$got" != "$expected" ]]; then
    printf '%s: calls differ\n--- want\n%s\n--- got\n%s\n' "$name" "$expected" "$got"; fail=1
  fi
}

# A usable plan (check exits 0): no refine, straight to the build sandbox.
scenario skip 0 check:0 build:0 judge:0 -- \
  "check in $O" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=0" \
  "carry verify.log to $O" \
  "judge in $O RALPH_REVIEWS=0"
grep -q "skipped refine" "$tmp/skip.out" \
  || { echo "skip: no 'skipped refine' message"; cat "$tmp/skip.out"; fail=1; }

# No usable plan (check exits 2): refine runs as today.
scenario no-plan 0 check:2 refine:0 build:0 judge:0 -- \
  "check in $O" \
  "refine in $O" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=0" \
  "carry verify.log to $O" \
  "judge in $O RALPH_REVIEWS=0"

# --refine forces refine and never reaches pi-afk.sh (no check phase).
SCEN_ARGS="--refine 2" scenario force 0 refine:0 build:0 judge:0 -- \
  "refine in $O args:2" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=0 args:2" \
  "carry verify.log to $O" \
  "judge in $O RALPH_REVIEWS=0 args:2"

if [[ $fail -ne 0 ]]; then echo "test-skip-refine: FAILED"; exit 1; fi
echo "test-skip-refine: ok"