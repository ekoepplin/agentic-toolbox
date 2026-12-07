#!/bin/bash
# sandbox.sh — run the pi loop on one named ticket inside a sandbox, from
# the Mac (issue #84). Opus refines, qwen implements, the harness verifies
# and opens a PR as the bot; nothing runs on the Mac and no Mac folder is
# mounted (docs/adr/0005-ralph-runs-in-a-mountless-sandbox.md).
#
#   sandbox.sh <owner/repo> <issue-number> [pi-afk args, e.g. max-iters]
#
# One sandbox per target repo, named ralph-<owner>-<repo>, kept between runs
# (Docker cache, clones). Built from the built-in `shell` workload plus the
# ralph mixin (sandbox/ralph/); a mixin change recreates it. Inside it, the
# base (this repo, for the scripts) and the target are cloned from GitHub
# and fetched on every run, fetches of a shared clone serialized with flock;
# each run checks the base scripts out in its own worktree, so runs on
# different tickets of one repo can run at the same time. RALPH_BASE_REF
# picks the base branch whose scripts run (default: the base's default
# branch), e.g. to try a PR.
#
# The run is detached inside the sandbox: if this script, its terminal or
# the Mac goes away, the run continues; calling it again for the same ticket
# follows the running one instead of starting a second.
#
# Needs sbx set up as for `make sandbox-e2e` (bot token, Anthropic
# subscription bound, HP-ZGX tunnel up). Never falls back to the Mac.
#
# Exit: the loop's code — 0 green + PR (URL on stdout) · 1 handed to the
# owner · 2 refused or sandbox error · 3 green without a commit.
#
# Portable to macOS's stock bash 3.2.
set -euo pipefail

usage() { echo "Usage: $0 <owner/repo> <issue-number> [pi-afk args]" >&2; exit 2; }
TARGET="${1:-}"; ISSUE="${2:-}"
[[ "$TARGET" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && "$ISSUE" =~ ^[0-9]+$ ]] || usage
shift 2

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
KIT="$ROOT/sandbox/ralph"
BASE_REPO=ekoepplin/agentic-toolbox
NAME="ralph-$(printf '%s' "$TARGET" | tr '/A-Z.' '-a-z-')"
say() { echo "ralph-sandbox: $*" >&2; }
die() { say "$*"; exit 2; }

command -v sbx >/dev/null || die "sbx not found (brew install docker/tap/sbx) — not running anything on the Mac"
# sbx builds local kits with the host's buildx; colima's default driver
# cannot export them (see scripts/sandbox-e2e.sh).
docker buildx inspect sbx-kits >/dev/null 2>&1 \
  || docker buildx create --name sbx-kits --driver docker-container >/dev/null \
  || die "cannot create the buildx builder sbx-kits (is Docker running?)"
export BUILDX_BUILDER=sbx-kits

# The mixin's content hash, recorded inside the sandbox: a changed mixin
# means a stale sandbox, so it is recreated (it holds only clones and cache).
kit_hash="$(cat "$KIT"/* | shasum -a 256 | cut -c1-16)"
status="$(sbx ls 2>/dev/null | awk -v n="$NAME" '$1 == n { print $4 }')" \
  || die "sbx ls failed — is sbx logged in?"
if [[ -n "$status" ]]; then
  have="$(sbx exec "$NAME" cat /home/agent/.ralph-kit 2>/dev/null || true)"
  if [[ "$have" != "$kit_hash" ]]; then
    # shellcheck disable=SC2016  # expanded inside the sandbox
    if sbx exec "$NAME" bash -c 'for p in ~/runs/*.pid; do [ -f "$p" ] && kill -0 "$(cat "$p")" 2>/dev/null && exit 0; done; exit 1' 2>/dev/null; then
      die "the ralph mixin changed, but a run is still active in $NAME — not recreating it; retry when it is done"
    fi
    say "the ralph mixin changed — recreating $NAME"
    sbx rm -f "$NAME" >/dev/null || die "cannot remove $NAME"
    status=""
  elif [[ "$status" != running ]]; then
    say "started $NAME (was $status)"
  fi
fi
if [[ -z "$status" ]]; then
  say "creating $NAME (shell + sandbox/ralph, no workspace)"
  sbx create --no-input --name "$NAME" shell --kit "$KIT" >/dev/null \
    || die "cannot create $NAME — run 'make sandbox-e2e' to see which part of the setup fails"
  sbx exec "$NAME" sh -c "echo $kit_hash > /home/agent/.ralph-kit"
fi

# The run itself: clone or fetch the base and the target inside the sandbox,
# then refine and run the loop from the target's root. The base checkout
# follows its default branch (or RALPH_BASE_REF), so the scripts are the
# merged ones. Each run checks the base scripts out in its own worktree
# (~/runs/<key>.base, removed afterwards) and fetches of a shared clone are
# serialized with flock, so runs on different tickets of one repo can run at
# the same time.
# shellcheck disable=SC2016  # expanded inside the sandbox
run='
set -euo pipefail
sync() {
  local dir="$HOME/repos/${1//\//-}"
  mkdir -p "$HOME/repos"
  (
    flock 9
    if [[ -d "$dir/.git" ]]; then git -C "$dir" fetch -q origin
    else git clone -q "https://github.com/$1.git" "$dir"; fi
  ) 9>"$dir.lock" >&2
  printf %s "$dir"
}
base="$(sync "$1")"
wt="$HOME/runs/${1//\//-}-$3.base"
git -C "$base" worktree remove --force "$wt" 2>/dev/null || true
git -C "$base" worktree prune
git -C "$base" worktree add -q --detach "$wt" "origin/$4"
trap "git -C \"$base\" worktree remove --force \"$wt\"" EXIT
target="$(sync "$2")"
cd "$target"
issue="$3"; shift 4
"$wt/agentic-workflow/ralph/refine.sh" "$issue" || exit $?
"$wt/agentic-workflow/ralph/pi-afk.sh" "$issue" "$@"
'

# The run is detached inside the sandbox (setsid + nohup, log under
# ~/runs/), and the mixin's long-running capability keeps the sandbox up
# without a client. So a closed terminal, a sleeping Mac or Ctrl-C here
# stops only the following, never the run. A second call for the same
# ticket while it runs attaches to it instead of starting another.
# shellcheck disable=SC2016  # expanded inside the sandbox
start='
set -euo pipefail
runs="$HOME/runs"; key="$1"; script="$2"; shift 2
mkdir -p "$runs"
if [[ -f "$runs/$key.pid" ]] && kill -0 "$(cat "$runs/$key.pid")" 2>/dev/null; then
  echo attach; exit 0
fi
printf "%s\n" "$script" > "$runs/$key.sh"
rm -f "$runs/$key.rc"
RC="$runs/$key.rc" setsid nohup bash -c '\''bash "$0" "$@"; echo $? > "$RC"'\'' "$runs/$key.sh" "$@" \
  > "$runs/$key.log" 2>&1 < /dev/null &
echo $! > "$runs/$key.pid"
echo started'
# shellcheck disable=SC2016
follow='
runs="$HOME/runs"; key="$1"
tail -n +1 -F --pid="$(cat "$runs/$key.pid")" "$runs/$key.log" 2>/dev/null'
# shellcheck disable=SC2016
result='
runs="$HOME/runs"; key="$1"
cat "$runs/$key.rc" 2>/dev/null || echo 2
grep -oE "https://github.com/[^ ]+/pull/[0-9]+" "$runs/$key.log" | tail -n1'

KEY="$(printf '%s' "$TARGET" | tr '/' '-')-$ISSUE"
mode="$(sbx exec "$NAME" bash -c "$start" ralph "$KEY" "$run" \
  "$BASE_REPO" "$TARGET" "$ISSUE" "${RALPH_BASE_REF:-HEAD}" "$@")" \
  || die "cannot start the run in $NAME"
if [[ "$mode" == attach ]]; then
  say "$TARGET#$ISSUE is already running in $NAME — following it"
else
  say "running refine + pi-afk on $TARGET#$ISSUE in $NAME (detached; log in $NAME:~/runs/$KEY.log)"
fi
sbx exec "$NAME" bash -c "$follow" ralph "$KEY" >&2 || true
out="$(sbx exec "$NAME" bash -c "$result" ralph "$KEY")" || die "cannot read the result from $NAME"
rc="$(printf '%s\n' "$out" | sed -n 1p)"
pr="$(printf '%s\n' "$out" | sed -n 2p)"
say "done: exit $rc"
[[ "$rc" != 0 || -z "$pr" ]] || echo "$pr"
exit "$rc"
