#!/bin/bash
# test-red-green — proves ralph_red_green's red → green gate: a new planned
# test must fail on base + test alone. Scratch git repos in a temp dir, no
# network: (a) test red on base, green at the head — gate passes; (b) test
# already green on base — gate fails, log says "proves nothing"; (c) no new
# test file — gate skips and passes.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

g() { git -C "$tmp/repo" -c user.name=t -c user.email=t@t -c commit.gpgsign=false "$@"; }
plan() { printf '## Execution plan\n\n```files\n%s\n```\n\n## Verify\n\n```\n%s\n```\n' "$1" "$2"; }

git init -q -b master "$tmp/repo"
printf 'readme\n' > "$tmp/repo/README"
g add README
g commit -qm init
g update-ref refs/remotes/origin/master master

PROJECT_ROOT="$tmp/repo"
DEFAULT_BRANCH=master
# shellcheck source=/dev/null
source ./lib.sh

# (a) branch a: test first (red on base), then the code it needs — green at
# the head. Base + test alone fails, so the gate passes.
g checkout -qb a
printf '[ "$(bash greet.sh)" = hello ]\n' > "$tmp/repo/test_greet.sh"
g add test_greet.sh
g commit -qm test
printf 'echo hello\n' > "$tmp/repo/greet.sh"
g add greet.sh
g commit -qm impl
if ! ralph_red_green "$(plan $'greet.sh (new)\ntest_greet.sh (new)' 'bash test_greet.sh  # AC1')" a "$tmp/a.log"; then
  cat "$tmp/a.log" >&2
  echo "case a: gate must pass when the new test fails on base + test alone" >&2
  exit 1
fi

# (b) branch b: a new test that already passes on base proves nothing — the
# gate must fail and say so.
g checkout -qb b master
printf 'true\n' > "$tmp/repo/test_true.sh"
g add test_true.sh
g commit -qm test
if ralph_red_green "$(plan 'test_true.sh (new)' 'bash test_true.sh  # AC1')" b "$tmp/b.log"; then
  echo "case b: gate must fail when the new test passes without the implementation" >&2
  exit 1
fi
grep -q 'proves nothing' "$tmp/b.log" || { echo "case b: log must say the test proves nothing" >&2; exit 1; }

# (c) a plan with no new test file: the gate skips and passes.
if ! ralph_red_green "$(plan 'README' 'true  # AC1')" master "$tmp/c.log"; then
  echo "case c: gate must pass when no new test file is planned" >&2
  exit 1
fi
grep -q 'skipped' "$tmp/c.log" || { echo "case c: log must say skipped" >&2; exit 1; }

echo "test-red-green: ok"
