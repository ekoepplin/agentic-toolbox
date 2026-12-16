#!/bin/bash
# sandbox.sh — run the pi loop on one named ticket inside sandboxes, from
# the Mac (issue #84). Opus refines, qwen implements, the harness verifies,
# Opus judges, and the bot opens a PR; nothing runs on the Mac and no Mac
# folder is mounted (docs/adr/0005-ralph-runs-in-a-mountless-sandbox.md).
#
#   sandbox.sh <owner/repo> <issue-number> [--refine] [pi-afk args, e.g. max-iters]
#
# A ticket with a usable stamped plan skips refine; --refine forces it (#99).
#
# Two sandboxes per target repo, kept between runs (Docker cache, clones),
# both built from the built-in `shell` workload plus the ralph mixin
# (sandbox/ralph/); a mixin change recreates them (#149):
#   ralph-<owner>-<repo>         Opus: refine, grill, re-refine, hidden checks, review
#   ralph-<owner>-<repo>-build   qwen: iterations, Verify and the gates; it
#                                cannot reach Anthropic (sandbox/build-deny-hosts),
#                                so qwen cannot call Opus or see the hidden checks
# A driver on the Mac runs one phase of pi-afk.sh at a time (RALPH_PHASE) and
# carries the branch (via GitHub), verify.log and the review feedback between
# them. Inside each sandbox the base (this repo, for the scripts, pinned to one
# commit per run) and the target are cloned from GitHub and fetched on every
# phase, fetches of a shared clone serialized with flock, so runs on different
# tickets of one repo can run at the same time. RALPH_BASE_REF picks the base
# branch whose scripts run (default: the base's default branch), e.g. to try
# a PR.
#
# The driver is detached on the Mac (new session, log under
# ~/.cache/ralph-sandbox/): if this script or its terminal goes away, the run
# continues; calling it again for the same ticket follows the running one
# instead of starting a second.
#
# Needs sbx set up as for `make sandbox-e2e` (bot token, Anthropic
# subscription bound, HP-ZGX tunnel up). Never falls back to the Mac.
#
# Exit: the loop's code — 0 green + PR (URL on stdout) · 1 handed to the
# owner · 2 refused or sandbox error · 3 green without a commit · 4 split
# · 5 hidden checks or review unavailable.
#
# Every run, green or not, leaves one JSON record in ~/.cache/ralph/runs.jsonl
# and the same summary as a ticket comment (#95): run-record.sh report prints
# the table over the log.
#
# Portable to macOS's stock bash 3.2.
set -euo pipefail

usage() { echo "Usage: $0 <owner/repo> <issue-number> [--refine] [pi-afk args]" >&2; exit 2; }
TARGET="${1:-}"; ISSUE="${2:-}"
[[ "$TARGET" =~ ^[A-Za-z0-9_.-]+/[A-Za-z0-9_.-]+$ && "$ISSUE" =~ ^[0-9]+$ ]] || usage
shift 2

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
KIT="$ROOT/sandbox/ralph"
DENY="$ROOT/sandbox/build-deny-hosts"
# shellcheck source=/dev/null
source "$ROOT/agentic-workflow/ralph/lib.sh"   # ralph_default_branch (#176)
BASE_REPO=ekoepplin/agentic-toolbox
NAME="ralph-$(printf '%s' "$TARGET" | tr '/A-Z.' '-a-z-')"
BUILD="$NAME-build"
SLUG="${TARGET/\//-}"          # pi-afk.sh's per-repo directory name
KEY="$SLUG-$ISSUE"
RUNS="$HOME/.cache/ralph-sandbox"
say() { echo "ralph-sandbox: $*" >&2; }
die() { say "$*"; exit 2; }

# --- Front end: start the driver detached, or follow the running one. ---
if [[ "${RALPH_SANDBOX_DRIVER:-}" != 1 ]]; then
  mkdir -p "$RUNS"
  if [[ -f "$RUNS/$KEY.pid" ]] && kill -0 "$(cat "$RUNS/$KEY.pid")" 2>/dev/null; then
    say "$TARGET#$ISSUE is already running — following it (log: $RUNS/$KEY.log)"
  else
    rm -f "$RUNS/$KEY.rc"
    # perl's setsid: macOS has no setsid(1). The driver leaves this session,
    # so a closed terminal or Ctrl-C here stops only the following.
    RALPH_SANDBOX_DRIVER=1 nohup perl -MPOSIX -e 'POSIX::setsid(); exec @ARGV' \
      bash "$0" "$TARGET" "$ISSUE" "$@" > "$RUNS/$KEY.log" 2>&1 < /dev/null &
    echo $! > "$RUNS/$KEY.pid"
    say "running $TARGET#$ISSUE (detached; log: $RUNS/$KEY.log)"
  fi
  pid="$(cat "$RUNS/$KEY.pid")"
  tail -n +1 -f "$RUNS/$KEY.log" >&2 &
  tailpid=$!
  trap 'kill $tailpid 2>/dev/null; exit 130' INT TERM
  while kill -0 "$pid" 2>/dev/null; do sleep 2; done
  sleep 1; kill "$tailpid" 2>/dev/null || true
  rc="$(cat "$RUNS/$KEY.rc" 2>/dev/null || echo 2)"
  pr="$(grep -oE 'https://github.com/[^ ]+/pull/[0-9]+' "$RUNS/$KEY.log" | tail -n1 || true)"
  say "done: exit $rc"
  [[ "$rc" != 0 || -z "$pr" ]] || echo "$pr"
  exit "$rc"
fi

# --- Driver (detached). ---
mkdir -p "$RUNS"
force=0; PI_ARGS=()
for a in "$@"; do if [[ "$a" == --refine ]]; then force=1; else PI_ARGS+=("$a"); fi; done

command -v sbx >/dev/null || die "sbx not found (brew install docker/tap/sbx) — not running anything on the Mac"
# sbx builds local kits with the host's buildx; colima's default driver
# cannot export them (see scripts/sandbox-e2e.sh).
docker buildx inspect sbx-kits >/dev/null 2>&1 \
  || docker buildx create --name sbx-kits --driver docker-container >/dev/null \
  || die "cannot create the buildx builder sbx-kits (is Docker running?)"
export BUILDX_BUILDER=sbx-kits

deny_flags=()
while IFS= read -r h; do
  [[ -z "$h" || "$h" == \#* ]] || deny_flags+=(--deny-network "$h")
done < "$DENY"
[[ ${#deny_flags[@]} -gt 0 ]] || die "no hosts in $DENY"

# ensure <sandbox> <content hash> [sbx create flags] — starts the sandbox, or
# creates it; a stale one (mixin or deny list changed) is recreated unless
# another run of this target is active on the Mac.
ensure() {
  local sb="$1" hash="$2" status have p
  shift 2
  status="$(sbx ls 2>/dev/null | awk -v n="$sb" '$1 == n { print $4 }')" \
    || die "sbx ls failed — is sbx logged in?"
  if [[ -n "$status" ]]; then
    have="$(sbx exec "$sb" cat /home/agent/.ralph-kit 2>/dev/null || true)"
    if [[ "$have" != "$hash" ]]; then
      for p in "$RUNS/$SLUG"-*.pid; do
        [[ -f "$p" && "$p" != "$RUNS/$KEY.pid" ]] || continue
        ! kill -0 "$(cat "$p")" 2>/dev/null \
          || die "$sb is stale, but another run ($(basename "$p" .pid)) is active — not recreating it; retry when it is done"
      done
      say "the ralph mixin or the deny list changed — recreating $sb"
      sbx rm -f "$sb" >/dev/null || die "cannot remove $sb"
      status=""
    elif [[ "$status" != running ]]; then
      say "started $sb (was $status)"
    fi
  fi
  if [[ -z "$status" ]]; then
    say "creating $sb (shell + sandbox/ralph, no workspace)"
    out="$(sbx create --no-input --name "$sb" shell --kit "$KIT" "$@" 2>&1)" || {
      # Two runs of one target started at once: the loser sees "already exists"
      # and can go on with the sandbox the winner made (#146).
      [[ "$out" == *"already exists"* ]] \
        || die "cannot create $sb — run 'make sandbox-e2e' to see which part of the setup fails${out:+ ($out)}"
      say "$sb appeared while this run was creating it — using it"
    }
    sbx exec "$sb" sh -c "echo $hash > /home/agent/.ralph-kit"
  fi
}

# --- Run record (#95). One JSON line per run in a log outside any repo, the
# same summary as a ticket comment. The driver writes it once, on every exit
# path; recording failures are reported by run-record.sh and never change the
# run's exit code.
RECORD="${RALPH_RUNS_LOG:-$HOME/.cache/ralph/runs.jsonl}"
START="$(date +%s)"
ITERS=0; ROUNDS=0; HIDDEN=unknown; PR=""; refines=1
# Counts a run leaves in the driver's log (stdout and stderr both, as the
# front end writes them to $RUNS/$KEY.log):
#   iterations  pi-afk.sh's "Verify + scope gate green after iter <n>"
#   review      the driver's own "── judge in" line, once per judge phase
#   hidden      pi-afk.sh's "hidden checks red on <sha>"
record_counts() {
  local log="$RUNS/$KEY.log" n m
  n="$(grep -oE 'green after iter [0-9]+' "$log" 2>/dev/null | tail -n1 | grep -oE '[0-9]+$' || true)"
  [[ "$n" =~ ^[0-9]+$ ]] && ITERS="$n"
  n="$(grep -c '── judge in' "$log" 2>/dev/null || true)"
  [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -gt 0 ] && ROUNDS=$((n - 1))
  # The model pi-once.sh resolved in the build sandbox (#95): the driver only
  # knows its own --model, and qwen there means whatever vLLM default is set.
  m="$(grep -oE 'ralph-pi: backend=[^ ]+ model=[^ ]+' "$log" 2>/dev/null | tail -n1 | sed 's/.* model=//' || true)"
  [[ -z "$m" ]] || BUILD_MODEL="$m"
  if grep -q 'hidden checks red on' "$log" 2>/dev/null; then
    HIDDEN=red
  elif [[ "$n" =~ ^[0-9]+$ ]] && [ "$n" -gt 0 ]; then
    HIDDEN=green
  fi
}
finish() {
  local rc="$1" end
  trap - EXIT
  echo "$rc" > "$RUNS/$KEY.rc"
  end="$(date +%s)"
  record_counts
  PR="$(grep -oE 'https://github.com/[^ ]+/pull/[0-9]+' "$RUNS/$KEY.log" 2>/dev/null | tail -n1 || true)"
  "$ROOT/agentic-workflow/ralph/run-record.sh" record "$TARGET" "$ISSUE" "$RECORD" \
    "repo=$TARGET" "issue=$ISSUE" "start=$START" "duration_s=$((end - START))" \
    "refine_model=${RALPH_REFINE_MODEL:-anthropic/claude-opus-5-5}" \
    "build_model=${BUILD_MODEL:-${MODEL:-${RALPH_MODEL:-qwen}}}" \
    "review_model=${RALPH_REVIEW_MODEL:-anthropic/claude-opus-5-5}" \
    "refine_attempts=$refines" "iterations=$ITERS" "review_rounds=$ROUNDS" \
    "hidden=$HIDDEN" "exit=$rc" "pr=${PR:-}" >&2 || true
}
trap 'finish $?' EXIT
# A killed run must record its signal, not the status of whatever ran last
# (a TERM left `exit: 0` on #108). The trap stops the running phase and records
# 128+n at once; phase() waits on its sbx exec in the background so the trap is
# not deferred until the phase ends. SIGKILL cannot be trapped: it leaves no
# record at all.
PHASE_PID=""
on_signal() {
  [[ -z "$PHASE_PID" ]] || kill "$PHASE_PID" 2>/dev/null || true
  finish "$1"
  exit "$1"
}
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 143' TERM

kit_hash="$(cat "$KIT"/* | shasum -a 256 | cut -c1-16)"
build_hash="$(cat "$KIT"/* "$DENY" | shasum -a 256 | cut -c1-16)"
ensure "$NAME" "$kit_hash"
ensure "$BUILD" "$build_hash" "${deny_flags[@]}"
# The boundary this split exists for: refuse to let qwen work where it could
# reach Opus.
probe="$(sbx exec "$BUILD" curl -s -m 10 https://api.anthropic.com/v1/models 2>&1 || true)"
[[ "$probe" == *Blocked* ]] \
  || die "$BUILD reaches api.anthropic.com — refusing to run qwen there (got: ${probe:0:120})"

# One phase inside a sandbox: sync the base (at the run's commit) and the
# target, then run it from the target's root. Each phase checks the base out
# in its own worktree (~/runs/<key>.base, removed afterwards).
#
# A kept clone is never trusted to be current: fetch, then reset --hard onto
# the ref asked for. A clone left on a detached HEAD (which is how the first
# ones were made) never moves on its own, and a fetch does not advance
# origin/master for a detached HEAD either — that left every phase running the
# scripts of a commit days old (#176). The target worktree is cut from
# origin/<default>, which the same fetch updates.
# shellcheck disable=SC2016  # expanded inside the sandbox
run='
set -euo pipefail
sync() {
  # $1 the repo, $2 the ref to pin it to. The body runs in a subshell (for the
  # lock), where "$1" and "$2" are that subshell.s own parameters, so the
  # arguments are bound to locals first. No apostrophes in here: this whole
  # body is one single-quoted string on the Mac.
  local repo="$1" ref="$2" dir refpin
  dir="$HOME/repos/${repo//\//-}"; refpin="$ref"
  mkdir -p "$HOME/repos"
  (
    flock 9
    if [[ -d "$dir/.git" ]]; then
      git -C "$dir" fetch -q origin
      # A bare branch name (#202) resolves to the stale LOCAL branch of a kept
      # clone, or to nothing at all when the clone has no branch of that name.
      # After the fetch the remote-tracking ref is the current one; a sha or a
      # branch that exists only locally keeps the ref as asked.
      git -C "$dir" rev-parse -q --verify "refs/remotes/origin/$ref" >/dev/null 2>&1 \
        && refpin="refs/remotes/origin/$ref"
      # Whatever a previous phase left checked out, a kept clone is only a
      # store of commits: pin it to the ref this run asked for. Without this a
      # clone left on a detached HEAD never moves, and a fetch does not advance
      # origin/master for it either — that left every phase running the scripts
      # of a commit days old (#176).
      git -C "$dir" checkout -q --detach "$refpin"
      git -C "$dir" reset -q --hard "$refpin"
    else
      # A fresh clone: --branch takes a branch, not a commit, so the ref is
      # checked out after the clone (RALPH_BASE_REF is usually a sha).
      git clone -q "https://github.com/$repo.git" "$dir"
      git -C "$dir" rev-parse -q --verify "refs/remotes/origin/$ref" >/dev/null 2>&1 \
        && refpin="refs/remotes/origin/$ref"
      git -C "$dir" checkout -q --detach "$refpin"
    fi
  ) 9>"$dir.lock" >&2
  printf %s "$dir"
}
base="$(sync "$1" "$4")"
if [[ "$5" == base ]]; then git -C "$base" rev-parse HEAD; exit; fi
wt="$HOME/runs/${2//\//-}-$3.base"
mkdir -p "$HOME/runs"
git -C "$base" worktree remove --force "$wt" 2>/dev/null || true
git -C "$base" worktree prune
git -C "$base" worktree add -q --detach "$wt" "$4"
trap "git -C \"$base\" worktree remove --force \"$wt\"" EXIT
target="$(sync "$2" "origin/$6")"
cd "$target"
issue="$3"; phase="$5"; shift 6
if [[ "$phase" == refine ]]; then
  RALPH_REFINE_STAMP=0 "$wt/agentic-workflow/ralph/refine.sh" "$issue"
elif [[ "$phase" == grill ]]; then
  "$wt/agentic-workflow/ralph/grill.sh" "$issue"
else
  RALPH_PHASE="$phase" "$wt/agentic-workflow/ralph/pi-afk.sh" "$issue" "$@"
fi
'
# phase <sandbox> <phase> [sbx exec flags, e.g. -e K=V] — returns its exit code.
phase() {
  local sb="$1" ph="$2"
  shift 2
  say "── $ph in $sb"
  # In the background and waited on, so a TERM reaches on_signal at once.
  sbx exec "$@" "$sb" bash -c "$run" ralph "$BASE_REPO" "$TARGET" "$ISSUE" "$BASE_SHA" "$ph" "$DEFAULT_BRANCH" \
    ${PI_ARGS[@]+"${PI_ARGS[@]}"} < /dev/null &
  PHASE_PID=$!
  local rc=0
  wait "$PHASE_PID" || rc=$?
  PHASE_PID=""
  return "$rc"
}
# carry <from> <to> <file> — copies one file of the ticket's state directory
# (pi-afk.sh's $STATE, the same path in both sandboxes).
# shellcheck disable=SC2016  # expanded inside the sandbox
carry() {
  sbx exec "$1" bash -c 'cat "$HOME/.cache/ralph/$1/issue-$2.state/$3"' _ "$SLUG" "$ISSUE" "$3" \
    | sbx exec -i "$2" bash -c 'd="$HOME/.cache/ralph/$1/issue-$2.state"; mkdir -p "$d"; cat > "$d/$3"' _ "$SLUG" "$ISSUE" "$3"
}

# The default branch of the target, so its clone is pinned to a real ref rather
# than to a branch that may not exist there.
DEFAULT_BRANCH="$(ralph_default_branch "$TARGET")" ||
  die "cannot read $TARGET's default branch on GitHub"
# The base scripts default to the base repo's default branch as just fetched,
# never to `HEAD`: in a kept clone HEAD is whatever an earlier run left checked
# out, so pinning to it is a no-op and the run keeps days-old scripts (#199).
BASE_DEFAULT_BRANCH="$(ralph_default_branch "$BASE_REPO")" ||
  die "cannot read $BASE_REPO's default branch on GitHub"
BASE_REF="${RALPH_BASE_REF:-origin/$BASE_DEFAULT_BRANCH}"
BASE_SHA="$(sbx exec "$NAME" bash -c "$run" ralph "$BASE_REPO" "$TARGET" "$ISSUE" "$BASE_REF" base "$DEFAULT_BRANCH")" \
  || die "cannot resolve the base scripts' commit ($BASE_REF)"
say "$TARGET#$ISSUE: Opus in $NAME, qwen in $BUILD, base scripts at ${BASE_SHA:0:7}, target at origin/$DEFAULT_BRANCH"

if [[ $force -eq 0 ]] && phase "$NAME" check; then
  refines=0
  say "skipped refine: #$ISSUE carries a stamped, unchanged, fresh plan (--refine forces a new one)"
else
  rc=0; phase "$NAME" refine || rc=$?
  [[ $rc -eq 0 ]] || exit "$rc"
  rc=0; phase "$NAME" grill || rc=$?
  [[ $rc -eq 0 ]] || exit "$rc"
fi
round=1; reviews=0; fresh=0; cont=0
while :; do
  rc=0
  phase "$BUILD" build -e "RALPH_ROUND=$round" -e "RALPH_FRESH=$fresh" -e "RALPH_CONTINUE=$cont" || rc=$?
  if [[ $rc -eq 1 && $round -eq 1 ]]; then
    rc=0; phase "$NAME" rerefine || rc=$?
    [[ $rc -eq 0 ]] || exit "$rc"
    round=2; refines=2; fresh=1; cont=0
    continue
  fi
  [[ $rc -eq 0 ]] || exit "$rc"
  carry "$BUILD" "$NAME" verify.log || die "cannot carry verify.log from $BUILD to $NAME"
  rc=0; phase "$NAME" judge -e "RALPH_REVIEWS=$reviews" || rc=$?
  [[ $rc -eq 1 ]] || exit "$rc"
  reviews=$((reviews + 1))
  [[ $reviews -lt 2 ]] || exit 1
  carry "$NAME" "$BUILD" feedback.md || die "cannot carry the review feedback from $NAME to $BUILD"
  fresh=0; cont=1
done
