#!/bin/bash
# test-fresh-branch — the build phase drops ralph/issue-<N> when the stamped
# plan hash differs from the one recorded in $STATE/branch.hash for the
# existing branch, and keeps it when the plan is unchanged (#147): the re-run
# starts from origin/<default branch>, not on commits built for an old plan.
# Stubs pi, gh and `git fetch`/`push`; a throwaway target repo. No model, no
# sandbox, no network. Arg: changed | same.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case="${1:-}"
[[ "$case" == changed || "$case" == same ]] \
  || { echo "usage: $0 changed|same" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/target"

cat > "$tmp/bin/gh" <<'STUB'
#!/bin/bash
case "$*" in
  "repo view"*) echo master ;;
  "api user"*) echo bot ;;
  "api repos/"*) echo true ;;
  "issue view"*"number,title,body"*) printf '# Issue #7: Ticket\nState: OPEN\nLabels: \n\n'; cat "$GH_BODY" ;;
  "issue view"*"--jq .body"*) cat "$GH_BODY" ;;
  "issue view"*) echo "" ;;
esac
STUB
cat > "$tmp/bin/pi" <<'STUB'
#!/bin/bash
cat > /dev/null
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
echo old > old.txt
git add old.txt
git -c user.name=t -c user.email=t@t commit -q -m old-work
old_sha="$(git rev-parse HEAD)"
git checkout -q master

export PATH="$tmp/bin:$PATH" HOME="$tmp"
export GH_BODY="$tmp/body"
export BOT_GIT_USER=bot BOT_GH_TOKEN=t

{
  printf '## Acceptance criteria\n\n- [ ] AC1: works\n\n'
  printf '## Execution plan\n\nstep\n\n```files\nold.txt\n```\n\n'
  printf '## Verify\n\n```\ntrue  # AC1\n```\n'
} > "$GH_BODY"
hash="$(bash -c 'source "$1"; ralph_plan_hash "$(cat "$2")"' _ "$here/lib.sh" "$GH_BODY")"
printf '\n<!-- ralph:plan base=%s hash=%s -->\n' "$base" "$hash" >> "$GH_BODY"

state="$tmp/.cache/ralph/o-r/issue-7.state"
mkdir -p "$state"

run_build() {
  local rc=0
  RALPH_PHASE=build "$here/pi-afk.sh" 7 1 --backend anthropic --model m > "$tmp/out" 2>&1 || rc=$?
  return "$rc"
}

fails=0
if [[ "$case" == changed ]]; then
  printf '0000\n' > "$state/branch.hash"
  rc=0; run_build || rc=$?
  [[ $rc -eq 3 ]] || { echo "changed: exit $rc, want 3 (fresh branch, no commit)" >&2; tail -20 "$tmp/out" >&2; fails=$((fails + 1)); }
  got="$(git rev-parse ralph/issue-7)"
  [[ "$got" == "$base" ]] || { echo "changed: branch at $got, want $base" >&2; fails=$((fails + 1)); }
else
  rc=0; run_build || rc=$?
  [[ $rc -eq 0 ]] || { echo "same: first run exit $rc, want 0" >&2; tail -20 "$tmp/out" >&2; fails=$((fails + 1)); }
  [[ "$(cat "$state/branch.hash" 2>/dev/null)" == "$hash" ]] \
    || { echo "same: branch.hash is '$(cat "$state/branch.hash" 2>/dev/null)', want $hash" >&2; fails=$((fails + 1)); }
  rc=0; run_build || rc=$?
  [[ $rc -eq 0 ]] || { echo "same: second run exit $rc, want 0" >&2; tail -20 "$tmp/out" >&2; fails=$((fails + 1)); }
  git merge-base --is-ancestor "$old_sha" ralph/issue-7 \
    || { echo "same: the old commit is gone from ralph/issue-7" >&2; fails=$((fails + 1)); }
fi

[[ $fails -eq 0 ]] || { echo "test-fresh-branch $case: $fails failed" >&2; exit 1; }
echo "test-fresh-branch $case: ok"