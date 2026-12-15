#!/bin/bash
# test-hidden-fail — when the Opus call for the hidden checks cannot produce
# a usable answer (#175), the judge distinguishes the two failures: a failed
# model call (pi non-zero, e.g. a 429) is an infra error — exit 2, retryable —
# while a well-formed call whose answer lacks a valid `## Hidden checks`
# section stays a review error — exit 5. Either way the raw Opus answer and
# pi stderr are kept in $STATE/hidden.raw (Opus sandbox only) and the exit
# message names that file. Stubs pi, gh and `git fetch`/`push`; a throwaway
# target repo. No model, no sandbox, no network. Arg: fail | bad.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case="${1:-}"
[[ "$case" == fail || "$case" == bad ]] \
  || { echo "usage: $0 fail|bad" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/target"

cat > "$tmp/bin/gh" <<'STUB'
#!/bin/bash
case "$*" in
  "repo view"*) echo master ;;
  "api user"*) echo bot ;;
  "api repos/"*) echo true ;;
  "issue view"*"--jq .body"*) cat "$GH_BODY" ;;
  "issue view"*) echo "" ;;
esac
STUB
# pi: logs every call; the hidden-check prompt (prompt-hidden.md) either
# fails as a model call (fail: 429 on stderr, non-zero exit) or answers
# without the section (bad).
cat > "$tmp/bin/pi" <<'STUB'
#!/bin/bash
in="$(cat)"
echo call >> "$PI_LOG"
if [[ "$in" == *"write hidden checks"* ]]; then
  case "$PI_CASE" in
    fail) echo '429 {"type":"error","error":{"type":"rate_limit_error"}}' >&2; exit 1 ;;
    bad) echo 'no section here'; exit 0 ;;
  esac
fi
STUB
cat > "$tmp/bin/git" <<STUB
#!/bin/bash
for a in "\$@"; do [[ "\$a" == fetch || "\$a" == push ]] && exit 0; done
exec $(command -v git) "\$@"
STUB
chmod +x "$tmp/bin/"*

cd "$tmp/target"
git init -q -b master
git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git remote add origin https://github.com/o/r.git
git update-ref refs/remotes/origin/master HEAD
base="$(git rev-parse HEAD)"
git checkout -q -b ralph/issue-7
echo draft > notes.md
git add notes.md
git -c user.name=t -c user.email=t@t commit -q -m draft
git checkout -q master

export PATH="$tmp/bin:$PATH" HOME="$tmp"
export GH_BODY="$tmp/body" PI_LOG="$tmp/pi.log" PI_CASE="$case"
export BOT_GIT_USER=bot BOT_GH_TOKEN=t

# The body: AC section, plan, a green Verify; the judge phase does not
# re-check the stamp, but the marker must parse (hash is hex).
{
  printf '## Acceptance criteria\n\n- [ ] AC1: notes.md carries the exact wording\n\n'
  printf '## Execution plan\n\nstep\n\n```files\nnotes.md\n```\n\n'
  printf '## Verify\n\n```\ntrue  # AC1\n```\n\n'
  printf '<!-- ralph:plan base=%s hash=0 -->\n' "$base"
} > "$GH_BODY"

state="$tmp/.cache/ralph/o-r/issue-7.state"
mkdir -p "$state"
printf '$ true\n[ok]\n' > "$state/verify.log"

rc=0
RALPH_PHASE=judge RALPH_REVIEWS=0 "$here/pi-afk.sh" 7 --backend anthropic --model m > "$tmp/out" 2>&1 || rc=$?

fails=0
if [[ "$case" == fail ]]; then
  [[ $rc -eq 2 ]] || { echo "$case: exit $rc, want 2 (infra error, retryable)" >&2; tail -20 "$tmp/out" >&2; fails=$((fails + 1)); }
  grep -q 'rate_limit_error' "$state/hidden.raw" \
    || { echo "$case: hidden.raw lacks the 429 answer" >&2; fails=$((fails + 1)); }
else
  [[ $rc -eq 5 ]] || { echo "$case: exit $rc, want 5 (review error)" >&2; tail -20 "$tmp/out" >&2; fails=$((fails + 1)); }
  grep -qF 'no section here' "$state/hidden.raw" \
    || { echo "$case: hidden.raw lacks the raw answer" >&2; fails=$((fails + 1)); }
fi
grep -qF "$state/hidden.raw" "$tmp/out" \
  || { echo "$case: the exit message does not name $state/hidden.raw" >&2; fails=$((fails + 1)); }
[[ "$(wc -l < "$PI_LOG")" -eq 1 ]] || { echo "$case: $PI_LOG has $(wc -l < "$PI_LOG") pi calls, want 1" >&2; fails=$((fails + 1)); }

[[ $fails -eq 0 ]] || { echo "test-hidden-fail $case: $fails failed" >&2; exit 1; }
echo "test-hidden-fail $case: ok"