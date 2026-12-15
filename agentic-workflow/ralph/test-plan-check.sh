#!/bin/bash
# test-plan-check — pi-afk.sh's check phase runs the loop's own plan check
# (ralph_require_plan): exits 0 when the ticket carries a stamped, unchanged,
# fresh plan, and 2 when there is no plan, the plan was edited, or a planned
# file changed on the default branch since stamping (#99). Stubs gh, pi and
# `git fetch`/`push`; a throwaway target repo. No model, no sandbox, no
# network. Runs on the Mac (bash 3.2).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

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
echo a > a.txt
git add a.txt
git -c user.name=t -c user.email=t@t commit -q -m init
git remote add origin https://github.com/o/r.git
git update-ref refs/remotes/origin/master HEAD
base="$(git rev-parse HEAD)"

export PATH="$tmp/bin:$PATH" HOME="$tmp"
export GH_BODY="$tmp/body"
export BOT_GIT_USER=bot BOT_GH_TOKEN=t

stamp() {
  {
    printf '## Acceptance criteria\n\n- [ ] AC1: works\n\n'
    printf '## Execution plan\n\nstep\n\n```files\na.txt\n```\n\n'
    printf '## Verify\n\n```\ntrue  # AC1\n```\n'
  } > "$GH_BODY"
  hash="$(bash -c 'source "$1"; ralph_plan_hash "$(cat "$2")"' _ "$here/lib.sh" "$GH_BODY")"
  printf '\n<!-- ralph:plan base=%s hash=%s -->\n' "$base" "$hash" >> "$GH_BODY"
}

check() {
  local rc=0
  RALPH_PHASE=check "$here/pi-afk.sh" 7 --backend anthropic --model m > "$tmp/out" 2>&1 || rc=$?
  return "$rc"
}

fails=0
expect() {
  local case="$1" want="$2" rc=0
  check || rc=$?
  if [[ $rc -ne "$want" ]]; then
    echo "$case: exit $rc, want $want" >&2
    tail -20 "$tmp/out" >&2
    fails=$((fails + 1))
  fi
}

stamp; expect usable 0

{
  printf '## Acceptance criteria\n\n- [ ] AC1: works\n'
} > "$GH_BODY"
expect no-plan 2

stamp; sed -i.bak 's/^true  # AC1$/false  # AC1/' "$GH_BODY"
expect edited 2

stamp; echo b > a.txt
git -c user.name=t -c user.email=t@t commit -q -am change
git update-ref refs/remotes/origin/master HEAD
expect stale 2

if [[ $fails -ne 0 ]]; then echo "test-plan-check: FAILED" >&2; exit 1; fi
echo "test-plan-check: ok"