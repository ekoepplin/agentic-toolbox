#!/bin/bash
# test-refine-retry — refine.sh retries a failed model call (429, pi error)
# without spending a plan attempt and stops with exit 2, never labelling the
# ticket; a real answer without a verdict still spends an attempt (#131).
# Stubs pi, gh and `git fetch`; a throwaway target repo. No network.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/target"

cat > "$tmp/bin/gh" <<'STUB'
#!/bin/bash
echo "$*" >> "$STUB_LOG"
STUB_ARGS="$*"
case "$STUB_ARGS" in
  "repo view"*) echo master ;;
  "issue view 11 "*|*"issue view 11 "*) printf 'Parent: #7\n## Acceptance criteria\n\n- [ ] the child works\n' ;;
  "issue view"*"--jq .title"*) echo "Ticket" ;;
  "issue view"*"--jq .body"*) printf '## Acceptance criteria\n\n- [ ] works\n' ;;
  "issue view"*) echo "" ;;
  "api"*) echo "[]" ;;
  *"--jq .id"*) n="${STUB_ARGS##*issues/}"; n="${n%%/*}"; echo $((1000 + n)) ;;
esac
STUB
# pi: the first $PI_FAILS calls fail like a 429, then it answers $PI_ANSWER.
cat > "$tmp/bin/pi" <<'STUB'
#!/bin/bash
n=$(( $(cat "$PI_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$PI_COUNT"
if [[ $n -le $PI_FAILS ]]; then
  echo '429 {"type":"error","error":{"type":"rate_limit_error"}}' >&2; exit 1
fi
echo "$PI_ANSWER"
STUB
cat > "$tmp/bin/git" <<STUB
#!/bin/bash
for a in "\$@"; do [[ "\$a" == fetch ]] && exit 0; done
exec $(command -v git) "\$@"
STUB
chmod +x "$tmp/bin/"*

cd "$tmp/target"
git init -q -b master
git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git remote add origin https://github.com/o/r.git
git update-ref refs/remotes/origin/master HEAD

export PATH="$tmp/bin:$PATH" STUB_LOG="$tmp/gh.log" PI_COUNT="$tmp/pi.count"
export RALPH_BACKOFF_SECONDS=0 RALPH_INFRA_RETRIES=2
unset BOT_GIT_USER PI_GIT_USER

run() { # <pi fails> <pi answer> -> sets rc, pi calls, labelled
  : > "$STUB_LOG"; rm -f "$PI_COUNT"
  rc=0
  PI_FAILS="$1" PI_ANSWER="$2" HOME="$tmp" "$here/refine.sh" 7 > "$tmp/out" 2>&1 || rc=$?
  calls="$(cat "$PI_COUNT")"
  labelled=no
  if grep -q 'ready-for-human' "$STUB_LOG"; then labelled=yes; fi
}
fails=0
expect() { [[ "$1" == "$2" ]] || { echo "$3: got $1, want $2" >&2; tail -20 "$tmp/out" >&2; fails=$((fails + 1)); }; }

run 99 ""                       # model call keeps failing
expect "$rc/$calls/$labelled" "2/3/no" "429 every time"

run 1 "RALPH-REFINE: human needs a decision"   # one 429, then a verdict
expect "$rc/$calls/$labelled" "1/2/yes" "429 once, then a verdict"

run 1 "I looked at the code; the plan is unclear."   # answers without a verdict: 3 attempts
expect "$rc/$calls/$labelled" "1/4/yes" "429 once, then real answers without a verdict"

# A split parent is a container: it loses `ready-for-agent` and gains
# `needs-triage`, so the next run does not refine it again (#186).
run 1 "RALPH-REFINE: split 11"
expect "$rc" "0" "a split ends the run 0"
expect "$(grep -c -- '--add-label needs-triage --remove-label ready-for-agent' "$STUB_LOG")" "1" "the split parent is relabelled"
expect "$(grep -c 'issue edit 11' "$STUB_LOG")" "0" "a split child is never relabelled"

# The relabelling is best-effort: when it fails, the run still ends 0.
cat > "$tmp/bin/gh" <<'STUB'
#!/bin/bash
echo "$*" >> "$STUB_LOG"
case "$*" in
  "issue edit"*) echo "gh: no such label" >&2; exit 1 ;;
  "repo view"*) echo master ;;
  "issue view 11 "*) printf 'Parent: #7\n## Acceptance criteria\n\n- [ ] the child works\n' ;;
  "issue view"*"--jq .body"*) printf '## Acceptance criteria\n\n- [ ] works\n' ;;
  "issue view"*) echo "" ;;
  "api"*) echo "[]" ;;
  *"--jq .id"*) n="${2##*/}"; echo $((1000 + n)) ;;
esac
STUB
chmod +x "$tmp/bin/gh"
run 1 "RALPH-REFINE: split 11"
expect "$rc" "0" "a failing label call does not change the exit code"
grep -q 'still carries ready-for-agent' "$tmp/out" \
  || { echo "a failed label call is not logged to stderr" >&2; fails=$((fails + 1)); }

[[ $fails -eq 0 ]] || { echo "test-refine-retry: $fails failed" >&2; exit 1; }
echo "test-refine-retry: ok"
