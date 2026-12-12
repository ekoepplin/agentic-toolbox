#!/bin/bash
# test-hint — when the hidden checks are red, the judge asks Opus for one
# hint line per failing criterion and puts it under the matching
# `hidden check for AC<n>: FAILED` line in the feedback (#147): a usable line
# arrives there, a line quoting the check command is dropped, a failed Opus
# call falls back to criterion-only text with exit 1 (not 5). Stubs pi, gh and
# `git fetch`/`push`; a throwaway target repo. No model, no sandbox, no
# network. Arg: ok | leak | fail.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case="${1:-}"
[[ "$case" == ok || "$case" == leak || "$case" == fail ]] \
  || { echo "usage: $0 ok|leak|fail" >&2; exit 2; }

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
# pi: logs every call; the hidden-check prompt (prompt-hidden.md) gets the
# one check the branch must fail; the hint prompt gets $PI_HINT's answer.
cat > "$tmp/bin/pi" <<'STUB'
#!/bin/bash
in="$(cat)"
echo call >> "$PI_LOG"
if [[ "$in" == *"write hidden checks"* ]]; then
  printf '## Hidden checks\n```\ngrep -q "exact wording" notes.md  # AC1\n```\n'
  exit 0
fi
case "$PI_HINT" in
  ok) echo "AC1: notes.md lacks the wording the criterion names" ;;
  leak) echo 'AC1: make grep -q "exact wording" notes.md pass' ;;
  fail) exit 1 ;;
esac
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
export GH_BODY="$tmp/body" PI_LOG="$tmp/pi.log" PI_HINT="$case"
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
[[ $rc -eq 1 ]] || { echo "$case: exit $rc, want 1" >&2; tail -20 "$tmp/out" >&2; fails=$((fails + 1)); }
[[ "$(wc -l < "$PI_LOG")" -eq 2 ]] || { echo "$case: $PI_LOG has $(wc -l < "$PI_LOG") pi calls, want 2" >&2; fails=$((fails + 1)); }
grep -qxF 'hidden check for AC1: FAILED' "$state/feedback.md" \
  || { echo "$case: no 'hidden check for AC1: FAILED' line in feedback.md" >&2; fails=$((fails + 1)); }
if [[ "$case" == ok ]]; then
  got="$(grep -A1 -F 'hidden check for AC1: FAILED' "$state/feedback.md" | sed -n 2p)"
  [[ "$got" == "AC1: notes.md lacks the wording the criterion names" ]] \
    || { echo "$case: hint line under FAILED is '$got'" >&2; fails=$((fails + 1)); }
else
  grep -q '^AC1:' "$state/feedback.md" \
    && { echo "$case: a hint line survived" >&2; fails=$((fails + 1)); }
  grep -qF 'grep -q "exact wording" notes.md' "$state/feedback.md" \
    && { echo "$case: the check command leaked into feedback.md" >&2; fails=$((fails + 1)); }
fi

[[ $fails -eq 0 ]] || { echo "test-hint $case: $fails failed" >&2; exit 1; }
echo "test-hint $case: ok"