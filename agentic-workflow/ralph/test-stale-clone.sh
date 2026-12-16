#!/bin/bash
# test-stale-clone — a kept sandbox clone is never trusted (#176). Two halves:
#   sync   the phase body fetches and pins the clone to the ref the run asked
#          for, so a clone left on a detached HEAD at an old commit runs the
#          current scripts; a fresh clone is made on that ref. With
#          RALPH_BASE_REF unset, that ref follows origin, not HEAD (#199).
#   guard  pi-afk.sh refuses an unknown RALPH_PHASE instead of falling through
#          to the full loop, which would start qwen in the Opus sandbox.
# Stubs sbx, docker and pi; throwaway git repos. No sandbox, no model, no
# network. Runs on the Mac (bash 3.2).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

tmp="$(mktemp -d)"
# sync() is handed the repo name and builds the GitHub URL itself; the override
# that sends it to the local fixture lives in a gitconfig of its own, so the
# real one is never touched.
export GIT_CONFIG_GLOBAL="$tmp/gitconfig"
: > "$GIT_CONFIG_GLOBAL"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin"
fails=0
bad() { echo "$1" >&2; fails=$((fails + 1)); }

# --- sync half -------------------------------------------------------------------
# A bare "origin" with two commits, then a clone of the first one on a detached
# HEAD — the state that broke a real run.
origin="$tmp/origin.git"
seed="$tmp/seed"
git init -q --bare "$origin"
git init -q -b master "$seed"
printf 'one\n' > "$seed/file"
git -C "$seed" add file
git -C "$seed" -c user.name=t -c user.email=t@t commit -q -m one
git -C "$seed" remote add origin "$origin"
git -C "$seed" push -q origin master
# A bare repo's HEAD only names a branch that exists; point it at master now,
# or the fixture's clone warns and checks out nothing.
git -C "$origin" symbolic-ref HEAD refs/heads/master
first="$(git -C "$seed" rev-parse HEAD)"
printf 'two\n' > "$seed/file"
git -C "$seed" add file
git -C "$seed" -c user.name=t -c user.email=t@t commit -q -m two
git -C "$seed" push -q origin master
second="$(git -C "$seed" rev-parse HEAD)"

clone="$tmp/home/repos/o-r"
mkdir -p "$tmp/home/repos"
git clone -q "$origin" "$clone"
git -C "$clone" checkout -q --detach "$first"
[[ "$(git -C "$clone" rev-parse HEAD)" == "$first" ]] || bad "sync: the test clone is not at the old commit"

# The phase body, taken from sandbox.sh and run against a stubbed sbx: this is
# the sync function itself, not a copy of it.
# From `run='` to the line that closes it (a lone dot); the body's own closing
# brace is not the end.
body="$(awk '/^run=.$/{f=1;next} f && /^\.$/{exit} f' "$here/sandbox.sh")"
[[ "$body" == *"reset -q --hard"* ]] || bad "sync: sandbox.sh's phase body has no reset"
sync_only="$(printf '%s\n' "$body" | sed -n '/^sync() {$/,/^}$/p')"
[[ "$sync_only" == *"printf %s"* ]] || { echo "sync: cannot read sync() out of sandbox.sh" >&2; exit 1; }
# shellcheck disable=SC2016
# The sandbox has GNU flock; the Mac does not, so the stub stands in for it —
# without one the lock subshell dies and sync() returns without doing anything.
printf '#!/bin/bash\ncat > /dev/null\n' > "$tmp/bin/flock"
chmod +x "$tmp/bin/flock"
# sync() builds https://github.com/<repo>.git; send that at the local fixture
# instead, so no network is touched.
printf '[url "%s"]\n\tinsteadOf = https://github.com/o-r.git\n' "$origin" >> "$GIT_CONFIG_GLOBAL"
# $0 is the placeholder bash -c expects; o-r and the ref are sync's arguments.
out="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" bash -c "$sync_only
printf %s \"\$(sync o-r master)\"")" || bad "sync: sync() failed"
[[ "$(git -C "$clone" rev-parse HEAD)" == "$second" ]] \
  || bad "sync: the clone is at $(git -C "$clone" rev-parse --short HEAD), want origin/master ($second)"
[[ "$(git -C "$clone" rev-parse --abbrev-ref HEAD)" == HEAD ]] \
  || bad "sync: the clone is not detached (a branch would be moved by a later checkout)"

# A fresh clone is made on the ref asked for, not on the remote HEAD.
rm -rf "$tmp/home/repos/o-r"
PATH="$tmp/bin:$PATH" HOME="$tmp/home" bash -c "$sync_only
printf %s \"\$(sync o-r $first)\" >/dev/null" || bad "sync: a fresh clone failed"
[[ "$(git -C "$clone" rev-parse HEAD)" == "$first" ]] \
  || bad "sync: a fresh clone is at $(git -C "$clone" rev-parse --short HEAD), want $first"

# With RALPH_BASE_REF unset, the driver's base ref must follow origin (#199):
# the kept clone is still on $first, origin gets a new commit, and the base
# phase must report that commit. The default is read out of sandbox.sh and the
# whole phase body runs in base mode, as the driver runs it.
printf 'three\n' > "$seed/file"
git -C "$seed" add file
git -C "$seed" -c user.name=t -c user.email=t@t commit -q -m three
git -C "$seed" push -q origin master
third="$(git -C "$seed" rev-parse HEAD)"
refline="$(grep '^BASE_REF=' "$here/sandbox.sh")"
[[ -n "$refline" ]] || bad "base ref: cannot read BASE_REF= out of sandbox.sh"
ref="$(unset RALPH_BASE_REF; BASE_DEFAULT=master; eval "$refline"; printf %s "$BASE_REF")"
sha="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" bash -c "$body" ralph o-r t-r 1 "$ref" base master)" \
  || bad "base ref: the base phase failed for ref '$ref'"
[[ "$sha" == "$third" ]] \
  || bad "base ref: unset RALPH_BASE_REF reported ${sha:0:7} (ref '$ref'), want origin/master ${third:0:7}"

# --- guard half ------------------------------------------------------------------
# An old pi-afk.sh has no phase support: RALPH_PHASE=judge must not reach the
# full loop. Run the guard the way pi-afk.sh runs it, with everything after it
# stubbed to fail loudly.
guard="$(sed -n '/^case "${RALPH_PHASE:-all}" in$/,/^esac$/p' "$here/pi-afk.sh")"
[[ -n "$guard" ]] || bad "guard: cannot read the phase guard out of pi-afk.sh"
run_guard() { # <phase> — prints what the guard did
  RALPH_PHASE="$1" bash -c "$guard
echo RAN-THE-LOOP"
}
out="$(run_guard judge 2>&1 || true)"
[[ "$out" == RAN-THE-LOOP ]] || bad "guard: RALPH_PHASE=judge did not run the phase (got: $out)"
out="$(run_guard '' 2>&1 || true)"
[[ "$out" == RAN-THE-LOOP ]] || bad "guard: no RALPH_PHASE did not run the full loop (got: $out)"
for ph in all build rerefine; do
  out="$(run_guard "$ph" 2>&1 || true)"
  [[ "$out" == RAN-THE-LOOP ]] || bad "guard: RALPH_PHASE=$ph did not run (got: $out)"
done
rc=0; out="$(run_guard bogus 2>&1)" || rc=$?
[[ "$out" != RAN-THE-LOOP ]] || bad "guard: an unknown phase ran the full loop anyway"
[[ "$rc" != 0 ]] || bad "guard: an unknown phase exited 0"
grep -q "176" <<<"$out" || bad "guard: the refusal does not name the ticket"

if (( fails )); then
  echo "test-stale-clone: FAILED"
  exit 1
fi
echo "test-stale-clone: ok"
