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
# and fetched on every run. RALPH_BASE_REF picks the base branch whose
# scripts run (default: the base's default branch), e.g. to try a PR.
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

# Clone or fetch the base and the target inside the sandbox, then refine and
# run the loop from the target's root. The base checkout follows its default
# branch, so the scripts are the merged ones.
# shellcheck disable=SC2016  # expanded inside the sandbox
run='
set -euo pipefail
sync() {
  local dir="$HOME/repos/${1//\//-}"
  if [[ -d "$dir/.git" ]]; then git -C "$dir" fetch -q origin
  else git clone -q "https://github.com/$1.git" "$dir"; fi
  printf %s "$dir"
}
base="$(sync "$1")"
git -C "$base" checkout -q --detach "origin/$4"
target="$(sync "$2")"
cd "$target"
issue="$3"; shift 4
"$base/agentic-workflow/ralph/refine.sh" "$issue" || exit $?
exec "$base/agentic-workflow/ralph/pi-afk.sh" "$issue" "$@"
'
say "running refine + pi-afk on $TARGET#$ISSUE in $NAME"
rc=0
sbx exec "$NAME" bash -c "$run" ralph "$BASE_REPO" "$TARGET" "$ISSUE" "${RALPH_BASE_REF:-HEAD}" "$@" || rc=$?
say "done: exit $rc"
exit "$rc"
