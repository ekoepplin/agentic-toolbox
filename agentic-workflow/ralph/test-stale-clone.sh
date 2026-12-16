#!/bin/bash
# test-stale-clone — a kept sandbox clone is never trusted (#176). Two halves:
#   sync   the phase body fetches and pins the clone to the ref the run asked
#          for, so a clone left on a detached HEAD at an old commit runs the
#          current scripts; a fresh clone is made on that ref.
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
# A kept clone's local master is as old as its checkout: only a fetch has run
# since. (Cloned after both pushes, master would already be current and hide
# #199.)
git -C "$clone" checkout -q --detach "$first"
git -C "$clone" branch -q -f master "$first"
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
printf %s \"\$(sync o-r origin/master)\"")" || bad "sync: sync() failed"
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

# The driver's default base ref (RALPH_BASE_REF unset) on a kept, stale clone:
# the whole phase body in `base` mode, the call that prints "base scripts at",
# must report origin's new commit (#199). It was `HEAD`, a no-op pin.
rm -rf "$clone"
git clone -q "$origin" "$clone"
git -C "$clone" checkout -q --detach "$first"
git -C "$clone" branch -q -f master "$first"
git -C "$clone" update-ref refs/remotes/origin/master "$first"
ref_line="$(grep -m1 '^BASE_REF=' "$here/sandbox.sh")" || bad "base: no BASE_REF= line in sandbox.sh"
ref="$(unset RALPH_BASE_REF; BASE_DEFAULT_BRANCH=master; eval "$ref_line"; printf %s "$BASE_REF")"
got="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" bash -c "$body" ralph o-r o-r 7 "$ref" base master 2>/dev/null)" \
  || bad "base: the phase body failed in base mode"
[[ "$got" == "$second" ]] || bad "base: base scripts at ${got:0:7}, want origin/master ${second:0:7} (default ref: $ref)"

# A bare branch as the ref (#202): sync() pins to the clone.s LOCAL branch,
# which is as stale as the clone, or does not resolve at all. A kept clone with
# a stale local master, RALPH_BASE_REF=master: after the fetch the pin must
# follow origin/master.
rm -rf "$clone"
git clone -q "$origin" "$clone"
git -C "$clone" checkout -q --detach "$first"
git -C "$clone" branch -q -f master "$first"
PATH="$tmp/bin:$PATH" HOME="$tmp/home" bash -c "$sync_only
printf %s \"\$(sync o-r master)\" >/dev/null" || bad "branch ref: sync() failed on a bare branch"
[[ "$(git -C "$clone" rev-parse HEAD)" == "$second" ]] \
  || bad "branch ref: kept clone at $(git -C "$clone" rev-parse --short HEAD), want origin/master ${second:0:7}"
# The whole phase body in base mode with a bare branch as the ref must report
# origin.s new commit, as the driver does with RALPH_BASE_REF=master.
rm -rf "$clone"
git clone -q "$origin" "$clone"
git -C "$clone" checkout -q --detach "$first"
git -C "$clone" branch -q -f master "$first"
got="$(PATH="$tmp/bin:$PATH" HOME="$tmp/home" bash -c "$body" ralph o-r o-r 7 master base master 2>/dev/null)" \
  || bad "branch ref: the phase body failed in base mode"
[[ "$got" == "$second" ]] \
  || bad "branch ref: base scripts at ${got:0:7}, want origin/master ${second:0:7}"
# A sha still pins to itself (#202 AC), and a branch that exists only locally
# resolves to that local commit instead of failing the checkout.
git -C "$clone" update-ref refs/heads/pinme "$first"
PATH="$tmp/bin:$PATH" HOME="$tmp/home" bash -c "$sync_only
printf %s \"\$(sync o-r pinme)\" >/dev/null" || bad "local ref: sync() failed on a local-only branch"
[[ "$(git -C "$clone" rev-parse HEAD)" == "$first" ]] \
  || bad "local ref: clone at $(git -C "$clone" rev-parse --short HEAD), want the local branch $first"
PATH="$tmp/bin:$PATH" HOME="$tmp/home" bash -c "$sync_only
printf %s \"\$(sync o-r $first)\" >/dev/null" || bad "sha: sync() failed on a sha"
[[ "$(git -C "$clone" rev-parse HEAD)" == "$first" ]] \
  || bad "sha: clone at $(git -C "$clone" rev-parse --short HEAD), want $first"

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
