#!/bin/bash
# test-sandbox-create — two sandbox.sh calls for different tickets of a target
# that has no sandbox yet both get past creation (#146). Stubs sbx and docker.
# The stub `sbx create` loses a race once on purpose for the sandbox named by
# RACE_SB, as two concurrent starts do, and prints the real sbx message; the
# fix treats that as success. A second mode proves a real create failure still
# stops the run. Runs on the Mac (bash 3.2).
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
# sbx stub:
#   ls      empty until a sandbox is created, then every created one, running
#   create  records the sandbox; fails the first ask for $RACE_SB with the
#           message a real sbx gives on a lost create race (mode race), or
#           always fails (mode fail)
#   exec    reads the base commit for the base phase, reports the kit hash,
#           reports the build sandbox as blocked on api.anthropic.com
cat > "$tmp/bin/sbx" <<'STUB'
#!/bin/bash
[[ -f "$STUB_LOG" ]] || : > "$STUB_LOG"
echo "$*" >> "$STUB_LOG"
[[ -d "$STUB_CREATED" ]] || mkdir -p "$STUB_CREATED"
case "$1" in
  ls) for d in "$STUB_CREATED"/*.d; do
        [[ -e "$d" ]] || continue
        printf '%-34s shell   running (detached)\n' "$(basename "$d" .d)"
      done; exit 0 ;;
  create)
    n=""; prev=""
    for a in "$@"; do [[ "$prev" == "--name" ]] && n="$a"; prev="$a"; done
    [[ -f "$STUB_RAN" ]] && true
    if [[ "${STUB_MODE:-race}" == fail ]]; then echo "error: cannot create $n" >&2; exit 1; fi
    if [[ "$n" == "${RACE_SB:-}" && ! -f "$STUB_RAN" ]]; then
      touch "$STUB_RAN"; echo "error: sandbox \"$n\" already exists" >&2; exit 1
    fi
    mkdir "$STUB_CREATED/$n.d"; exit 0 ;;
  rm) rm -rf "${STUB_CREATED:?}/$3.d"; exit 0 ;;
esac
shift
while [[ "$1" == -* ]]; do shift; done
# body is the whole exec command, whatever the flag order before it
body="$*"
case "$body" in
  *"cat /home/agent/.ralph-kit"*) echo hash ;;
  *"api.anthropic.com"*) echo "Blocked by local rule for api.anthropic.com:443" ;;
  *"RALPH_PHASE"*) echo 0123456789abcdef ;;
esac
STUB
chmod +x "$tmp/bin/"*

fail=0
# call <issue> <home> — one driver in a fresh HOME, on the stubbed PATH.
call() {
  local out
  out="$(RALPH_SANDBOX_DRIVER=1 HOME="$tmp/h-$2" PATH="$tmp/bin:$PATH" \
    STUB_LOG="$tmp/log" STUB_CREATED="$tmp/created" STUB_RAN="$tmp/ran" \
    STUB_MODE="${STUB_MODE:-race}" RACE_SB="${RACE_SB:-}" \
    bash "$here/sandbox.sh" o/r "$1" 2>&1)" || echo "$out" | tail -1
  printf '%s\n' "$out"
}

rm -rf "$tmp/h-1" "$tmp/h-2" "$tmp/created" "$tmp/log" "$tmp/ran"
: > "$tmp/log"
export STUB_LOG="$tmp/log" STUB_CREATED="$tmp/created" STUB_RAN="$tmp/ran"
mkdir -p "$tmp/created"

# Race mode: the first create of the build sandbox fails; its run must still
# get past creation and reach the refine phase.
RACE_SB=ralph-o-r-build out="$(call 11 1)"
grep -q "Opus in ralph-o-r, qwen in ralph-o-r-build" <<<"$out" \
  || { echo "race: the second run stopped at creation"; printf '%s\n' "$out"; fail=1; }

# A real create failure still stops the run with a clear error and exit 2.
STUB_MODE=fail out="$(call 12 2)"
[[ "$out" == *"cannot create"* ]] || { echo "fail mode: no clear error"; printf '%s\n' "$out"; fail=1; }
rc=0; RALPH_SANDBOX_DRIVER=1 HOME="$tmp/h-3" PATH="$tmp/bin:$PATH" STUB_LOG="$tmp/log" \
  STUB_CREATED="$tmp/created" STUB_RAN="$tmp/ran" STUB_MODE=fail \
  bash "$here/sandbox.sh" o/r 13 >/dev/null 2>&1 || rc=$?
[[ $rc -eq 2 ]] || { echo "fail mode: exit $rc, want 2"; fail=1; }

if [[ $fail -ne 0 ]]; then echo "test-sandbox-create: FAILED"; exit 1; fi
echo "test-sandbox-create: ok"
