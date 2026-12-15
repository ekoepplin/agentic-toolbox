#!/bin/bash
# test-sandbox-driver — sandbox.sh's driver moves a ticket between the Opus
# sandbox and the build sandbox in the right order (#149): refine, grill, build
# and judge; a failed review carries the feedback to the build sandbox and
# continues there; a red build is re-refined once and rebuilt fresh; a
# second red build or a second failed review ends the run; a build sandbox
# that reaches Anthropic is refused before qwen runs. Stubs sbx and docker;
# no sandbox, no network. Runs on the Mac (bash 3.2).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"

printf '#!/bin/bash\nexit 0\n' > "$tmp/bin/docker"
# sandbox.sh reads the target's default branch to pin its clone (#176).
cat > "$tmp/bin/gh" <<'GHESTUB'
#!/bin/bash
case "$*" in
  "repo view"*) echo master ;;
  *) exit 0 ;;
esac
GHESTUB
chmod +x "$tmp/bin/gh"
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
  ph="$9"
  if [[ "$ph" == base ]]; then echo 0123456789abcdef; exit 0; fi
  # shellcheck disable=SC2046  # word-split the remaining sequence
  set -- $(cat "$STUB_SEQ_FILE")
  want="${1%%:*}"; rc="${1##*:}"
  [[ "$want" == "$ph" ]] || { log "UNEXPECTED $ph (wanted $want)"; exit 99; }
  shift; echo "$*" > "$STUB_SEQ_FILE"
  log "$ph in $sb${envs}"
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
    bash "$here/sandbox.sh" o/r 7 > "$tmp/$name.out" 2>&1 || rc=$?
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

scenario green 0 check:2 refine:0 grill:0 build:0 judge:0 -- \
  "check in $O" \
  "refine in $O" \
  "grill in $O" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=0" \
  "carry verify.log to $O" \
  "judge in $O RALPH_REVIEWS=0"

scenario review-fail-then-pass 0 check:2 refine:0 grill:0 build:0 judge:1 build:0 judge:0 -- \
  "check in $O" \
  "refine in $O" \
  "grill in $O" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=0" \
  "carry verify.log to $O" \
  "judge in $O RALPH_REVIEWS=0" \
  "carry feedback.md to $B" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=1" \
  "carry verify.log to $O" \
  "judge in $O RALPH_REVIEWS=1"

scenario two-review-fails 1 check:2 refine:0 grill:0 build:0 judge:1 build:0 judge:1 -- \
  "check in $O" \
  "refine in $O" \
  "grill in $O" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=0" \
  "carry verify.log to $O" \
  "judge in $O RALPH_REVIEWS=0" \
  "carry feedback.md to $B" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=1" \
  "carry verify.log to $O" \
  "judge in $O RALPH_REVIEWS=1"

scenario red-rerefine-green 0 check:2 refine:0 grill:0 build:1 rerefine:0 build:0 judge:0 -- \
  "check in $O" \
  "refine in $O" \
  "grill in $O" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=0" \
  "rerefine in $O" \
  "build in $B RALPH_ROUND=2 RALPH_FRESH=1 RALPH_CONTINUE=0" \
  "carry verify.log to $O" \
  "judge in $O RALPH_REVIEWS=0"

scenario red-twice 1 check:2 refine:0 grill:0 build:1 rerefine:0 build:1 -- \
  "check in $O" \
  "refine in $O" \
  "grill in $O" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=0" \
  "rerefine in $O" \
  "build in $B RALPH_ROUND=2 RALPH_FRESH=1 RALPH_CONTINUE=0"

scenario split 4 check:2 refine:0 grill:0 build:1 rerefine:4 -- \
  "check in $O" \
  "refine in $O" \
  "grill in $O" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=0" \
  "rerefine in $O"

scenario refine-refused 2 check:2 refine:2 -- \
  "check in $O" \
  "refine in $O"

scenario grill-assumptions 1 check:2 refine:0 grill:1 -- \
  "check in $O" \
  "refine in $O" \
  "grill in $O"

scenario judge-error 5 check:2 refine:0 grill:0 build:0 judge:5 -- \
  "check in $O" \
  "refine in $O" \
  "grill in $O" \
  "build in $B RALPH_ROUND=1 RALPH_FRESH=0 RALPH_CONTINUE=0" \
  "carry verify.log to $O" \
  "judge in $O RALPH_REVIEWS=0"

STUB_OPEN=1 scenario anthropic-reachable 2 -- 
grep -q "reaches api.anthropic.com" "$tmp/anthropic-reachable.out" \
  || { echo "anthropic-reachable: no refusal message"; cat "$tmp/anthropic-reachable.out"; fail=1; }

# The build sandbox is created with the deny list, the Opus sandbox without.
grep -q "create create --no-input --name $B shell .* --deny-network \*.anthropic.com" "$tmp/green.log" \
  || { echo "build sandbox not created with the deny list"; grep create "$tmp/green.log"; fail=1; }
if [[ "$(grep "create create --no-input --name $O shell" "$tmp/green.log")" == *deny-network* ]]; then
  echo "Opus sandbox created with a deny list"; fail=1
fi

if [[ $fail -ne 0 ]]; then echo "test-sandbox-driver: FAILED"; exit 1; fi
echo "test-sandbox-driver: ok"
