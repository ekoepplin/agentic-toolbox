#!/bin/bash
# AFK loop (pi): qwen implements one refined issue in its own worktree on
# branch ralph/issue-<N>, cut from origin/master. After every iteration the
# loop itself runs the issue's Verify commands in a clean worktree at the
# branch head; red feeds the output into the next iteration, green makes the
# loop push the branch and open a PR as the bot. It never merges: the master
# ruleset requires an approval from someone other than the pusher.
#
# Exit: 0 green + PR open · 1 still red after max iterations (default 3), one
#       Opus re-refine (refine.sh) and a fresh qwen run, or the re-refine
#       handed the ticket to the owner: labelled ready-for-human, last Verify
#       output commented, or the Opus review (prompt-review.md, the
#       code-review skill pasted in) still fail
#       after 2 review rounds (a red hidden check counts as a fail): the last
#       review commented, ready-for-human · 2 refused (no plan, stale plan,
#       bad args) or model unreachable (no labels touched), or the hidden-
#       check Opus call failed (retryable) · 3 green without any commit (the plan's checks don't fail
#       on base) · 4 the re-refine split the ticket into child tickets
#       · 5 review error: Opus gave a well-formed answer without a valid
#       hidden-checks section (raw in $STATE/hidden.raw); or the review
#       failed (pi error, no RALPH-REVIEW line); nothing pushed
#
# Phases (#149). By default (RALPH_PHASE=all) one process runs everything,
# as in a workbench. sandbox.sh instead runs qwen in a build sandbox that
# cannot reach Anthropic, and Opus in the target's sandbox; it calls one
# phase at a time and carries the files between them (same $STATE path in
# both sandboxes):
#   build     qwen iterations until Verify + gates are green, then push the
#             branch; after each green commit and before Verify a fresh-
#             context qwen self-review runs (#166), findings go back to
#             qwen, a failed/malformed call is non-fatal. 0 green + pushed · 1 red after max iters (commented;
#             RALPH_ROUND=2 also hands to the owner) · 2 · 3 as above.
#             RALPH_CONTINUE=1 continues after a failed review with
#             $STATE/feedback.md and the plan snapshot of the first build;
#             RALPH_FRESH=1 drops the branch first (after a re-refine). A run
#             whose stamped plan hash differs from the one recorded in
#             $STATE/branch.hash for the existing branch also drops the
#             branch, so it never starts on commits built for an old plan.
#   judge     hidden checks + review of the pushed branch, needs
#             $STATE/verify.log. 0 pass + PR · 1 fail ($STATE/feedback.md
#             written; at RALPH_REVIEWS=1 handed to the owner) · 2 the
#             hidden-check Opus call failed · 5 as above.
#   rerefine  Opus re-refines once. 0 new plan · 1 · 2 · 4 as above.
#   check     exits 0 when the plan is usable (ralph_require_plan), 2
#             otherwise; sandbox.sh skips refine on 0 (#99).
#
# See lib.sh and docs/harnesses/pi-agent-harness/ralph-on-pi.md.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

usage() {
  echo "Usage: $0 <issue-number> [max-iters] [--backend NAME] [--model NAME]" >&2
  exit 2
}

ISSUE="${1:-}"
[[ -n "$ISSUE" ]] || usage
shift
MAX=3
if [[ $# -gt 0 && "$1" =~ ^[0-9]+$ ]]; then
  MAX="$1"
  shift
fi
# An unknown phase must stop here, not fall through to the full loop: this
# script may be a kept sandbox clone's, days old, and the full loop starts qwen
# in whatever sandbox it is called from (#176). The check is written out here,
# not delegated to lib.sh, so an old lib.sh cannot defeat it.
case "${RALPH_PHASE:-all}" in
  all | build | judge | rerefine | check) ;;
  *)
    echo "ralph: RALPH_PHASE='${RALPH_PHASE}' is not supported by this checkout of the ralph scripts — refusing to run the full loop instead. Refresh the sandbox's clone, or run through sandbox.sh (#176)." >&2
    exit 2 ;;
esac
PHASE="${RALPH_PHASE:-all}"
case "$PHASE" in
  all | build | judge | rerefine | check) ;;
  *) echo "error: RALPH_PHASE must be one of: all, build, judge, rerefine, check (got '$PHASE')" >&2; usage ;;
esac
# Validate the flags forwarded to pi-once.sh once, before any iteration: a
# bad flag must stop the loop, not burn every iteration on a usage error.
ralph_parse_once "$ISSUE" "$@"
case "$BACKEND" in
  anthropic | vllm | llamacpp) ;;
  *) echo "error: --backend must be one of: anthropic, vllm, llamacpp (got '$BACKEND')" >&2; usage ;;
esac

# Precheck before the first iteration: anthropic is built in (no precheck);
# vllm/llamacpp go through the HP-ZGX providers pi uses.
case "$BACKEND" in
  vllm) PROVIDER=vllm-hpzgx ;;
  llamacpp) PROVIDER=llamacpp-hpzgx ;;
  *) PROVIDER="" ;;
esac
# The self-reviewer (#166) is the implementer's own model: same backend →
# provider mapping as pi-once.sh.
case "$BACKEND" in
  vllm) SELF_MODEL="vllm-hpzgx/${MODEL:-${VLLM_DEFAULT_MODEL:-qwen}}" ;;
  llamacpp) SELF_MODEL="llamacpp-hpzgx/${MODEL:-flint}" ;;
  *) SELF_MODEL="anthropic/$MODEL" ;;
esac
if [[ "$PHASE" == all || "$PHASE" == build ]] && [[ -n "$PROVIDER" ]] && ! ralph_model_reachable "$PROVIDER"; then
  echo "ralph-pi: model unreachable ($PROVIDER /models) — stopping; labels and plan untouched" >&2
  exit 2
fi

ralph_target
ralph_require_bot
AS_BOT="$RALPH_ROOT/.devcontainer/as-bot.sh"
# Through as-bot: inside a workbench plain git has no GitHub credentials.
# Fetch before the plan check, so its staleness check sees the current tip.
"$AS_BOT" git -C "$PROJECT_ROOT" fetch -q origin "$DEFAULT_BRANCH"

BRANCH="ralph/issue-$ISSUE"
# Per repo: issue numbers repeat across repos.
WT="${RALPH_WORKTREES:-$HOME/.cache/ralph}/${REPO/\//-}/issue-$ISSUE"
STATE="$WT.state"
mkdir -p "$STATE"
hidden=""
trap 'rm -f "${hidden:-}" ${hidden:+"$hidden.err"}' EXIT

# Snapshot of the stamped plan: Verify and the scope gate run from it, and the
# run stops if the live plan changes underneath it (even when re-stamped).
snapshot_plan() {
  PLAN_HASH="$(ralph_plan_hash "$PLAN_BODY")"
  printf '%s\n' "$PLAN_BODY" > "$STATE/plan.md"
  printf '%s\n' "$PLAN_HASH" > "$STATE/plan.hash"
}

ensure_wt() {
  if [[ ! -d "$WT" ]]; then
    if git -C "$PROJECT_ROOT" rev-parse -q --verify "refs/heads/$BRANCH" >/dev/null; then
      git -C "$PROJECT_ROOT" worktree add -q "$WT" "$BRANCH"
    else
      git -C "$PROJECT_ROOT" worktree add -q -b "$BRANCH" "$WT" "origin/$DEFAULT_BRANCH"
    fi
  fi
  echo "ralph-pi: $REPO#$ISSUE on $BRANCH (from origin/$DEFAULT_BRANCH) in $WT (max $MAX iters)" >&2
}

# Drop the branch (never pushed while red; a pushed one is overwritten by the
# next push) and its worktree, for a fresh qwen run on a new plan.
drop_branch() {
  [[ ! -d "$WT" ]] || git -C "$PROJECT_ROOT" worktree remove --force "$WT"
  git -C "$PROJECT_ROOT" worktree prune
  git -C "$PROJECT_ROOT" branch -D "$BRANCH" 2>/dev/null || true
}

# build — qwen iterations on the worktree, each one verified by the harness.
# Sets GREEN=1 (and sha) when Verify + scope + red-green are green, GREEN=0
# when still red after MAX iterations; exits 2 or 3 itself. Reads
# $STATE/feedback.md. build and judge report through a variable and always
# return 0: called as a condition, set -e would be off inside them.
build() {
  GREEN=0
  local i rc green src
  for ((i = 1; i <= MAX; i++)); do
    echo "=== iter $i/$MAX on #$ISSUE ===" >&2
    rc=0
    (cd "$WT" && RALPH_FEEDBACK="$STATE/feedback.md" "$RALPH_DIR/pi-once.sh" "$ISSUE" "$@" 2>"$STATE/pi.err") || rc=$?
    cat "$STATE/pi.err" >&2
    if [[ $rc -ne 0 ]] && ralph_conn_error "$STATE/pi.err"; then
      echo "ralph-pi: model unreachable (pi connection error) — stopping; no re-refine, labels untouched" >&2
      exit 2
    fi
    # 2 = pi-once refused (plan, bot identity): nothing ran, so stop here.
    [[ $rc -ne 2 ]] || exit 2
    [[ $rc -eq 0 ]] || echo "ralph-pi: pi exited $rc; verifying anyway" >&2

    if [[ "$(ralph_plan_hash "$(ralph_issue_body "$ISSUE")")" != "$PLAN_HASH" ]]; then
      echo "ralph-pi: the plan in #$ISSUE changed during the run — stopping; re-refine and restart" >&2
      exit 2
    fi
    # Self-review (#166): a fresh-context pi call on the implementer's own
    # model, once per iteration, before Verify. A pre-filter, not a gate.
    src=0; ralph_self_review "$ISSUE" "$BRANCH" "$SELF_MODEL" "$STATE/self-review.md" || src=$?
    case "$src" in
      0)
        echo "ralph-pi: self-review clean after iter $i" >&2 ;;
      1)
        echo "ralph-pi: self-review findings after iter $i — fed back to qwen" >&2
        {
          printf 'A fresh self-review of your last commit (%s) found the problems below. Fix them, commit again, and touch only the planned files.\n\n' \
            "$(git -C "$PROJECT_ROOT" rev-parse --short "$BRANCH")"
          cat "$STATE/self-review.md"
          if [[ -s "$STATE/feedback.md" ]]; then printf '\n'; cat "$STATE/feedback.md"; fi
        } > "$STATE/feedback.tmp"
        mv "$STATE/feedback.tmp" "$STATE/feedback.md"
        if [[ $i -lt $MAX ]]; then continue; fi ;;
      *)
        echo "ralph-pi: self-review failed or malformed (no RALPH-SELF-REVIEW line in $STATE/self-review.md) — non-fatal, verifying" >&2 ;;
    esac
    green=1
    ralph_verify "$PLAN_BODY" "$BRANCH" "$STATE/verify.log" || green=0
    ralph_scope_gate "$PLAN_BODY" "$BRANCH" "$STATE/verify.log" || green=0
    ralph_red_green "$PLAN_BODY" "$BRANCH" "$STATE/verify.log" || green=0
    if [[ $green -eq 1 ]]; then
      echo "ralph-pi: Verify + scope gate green after iter $i" >&2
      if [[ "$(git -C "$PROJECT_ROOT" rev-list --count "origin/$DEFAULT_BRANCH..$BRANCH")" -eq 0 ]]; then
        echo "ralph-pi: green without any commit — the plan's Verify does not fail on base; re-refine #$ISSUE" >&2
        exit 3
      fi
      sha="$(git -C "$PROJECT_ROOT" rev-parse --short "$BRANCH")"
      GREEN=1
      return 0
    fi

    echo "ralph-pi: Verify or scope gate red after iter $i" >&2
    {
      printf 'The loop ran the Verify commands and the scope gate on your last commit (%s); they failed.\n' \
        "$(git -C "$PROJECT_ROOT" rev-parse --short "$BRANCH")"
      printf 'Fix the cause, commit again, touch only the planned files, and do not change the Verify commands.\n\n```\n%s\n```\n' \
        "$(tail -c 6000 "$STATE/verify.log")"
    } > "$STATE/feedback.md"
  done
}

# judge — hidden checks, then the Opus review, of $BRANCH (sha set). Sets
# PASS=1 on pass (PR opened, URL on stdout), PASS=0 on fail ($STATE/review.md
# and $STATE/feedback.md written); exits 5 when Opus gives no usable answer.
judge() {
  local plan_base hrc verdict pr title body line ac orc
  PASS=0
  hidden="$(mktemp "${TMPDIR:-/tmp}/ralph-hidden-checks.XXXXXX")"
  plan_base="$(ralph_plan_marker "$PLAN_BODY")"
  orc=0
  ralph_opus_hidden "$PLAN_BODY" "${plan_base%% *}" "$hidden" "$hidden.err" || orc=$?
  if [[ $orc -ne 0 ]]; then
    # The cause stays for the owner (#175): raw Opus answer + pi stderr in
    # the issue state dir, Opus sandbox only — sandbox.sh never carries it.
    { cat "$hidden"; printf '\n--- pi stderr ---\n'; cat "$hidden.err"; } > "$STATE/hidden.raw"
    rm -f "$hidden" "$hidden.err"
    if [[ $orc -eq 2 ]]; then
      echo "ralph-pi: hidden checks unavailable — the Opus call failed (model/infra error); raw answer and pi stderr in $STATE/hidden.raw; not pushing" >&2
      exit 2
    fi
    echo "ralph-pi: hidden checks unavailable — Opus gave no valid '## Hidden checks' section; raw answer and pi stderr in $STATE/hidden.raw; not pushing" >&2
    exit 5
  fi
  rm -f "$STATE/hidden.raw" "$hidden.err"
  hrc=0
  ralph_hidden_checks "$(cat "$hidden")" "$BRANCH" "$STATE/hidden.log" || hrc=$?
  # One hint per failing criterion, from Opus, before the hidden-check file
  # goes: it knows the check commands, the feedback only gets the what. A
  # failed hint call never stops the run — the feedback stays criterion-only.
  : > "$STATE/hint.txt"
  if [[ $hrc -ne 0 ]]; then
    ralph_opus_hint "$PLAN_BODY" "$hidden" "$STATE/hidden.log" "$BRANCH" "$STATE/hint.txt" \
      || echo "ralph-pi: no usable hint from Opus — criterion-only feedback" >&2
  fi
  rm -f "$hidden"
  if [[ $hrc -ne 0 ]]; then
    echo "ralph-pi: hidden checks red on $sha" >&2
    {
      printf 'Verify is green on your last commit (%s), but the hidden checks failed for:\n\n' "$sha"
      while IFS= read -r line; do
        printf '%s\n' "$line"
        for ac in $(grep -oE 'AC[0-9]+' <<<"$line"); do
          grep -m1 "^$ac: " "$STATE/hint.txt" || true
        done
      done < <(grep FAILED "$STATE/hidden.log")
      printf '\nRe-read those acceptance criteria and implement the behaviour they ask for, not only what Verify checks.\n'
    } > "$STATE/review.md"
  else
    if ! ralph_review "$ISSUE" "$BRANCH" "$STATE/verify.log" "$STATE/review.md" || ! verdict="$(ralph_review_verdict "$STATE/review.md")"; then
      echo "ralph-pi: review error — pi failed or no RALPH-REVIEW line in $STATE/review.md; not pushing" >&2
      exit 5
    fi
    if [[ "$verdict" == pass ]]; then
      # In the judge phase the build sandbox already pushed this branch.
      [[ "$PHASE" == judge ]] || "$AS_BOT" git -C "$WT" push -q -u origin "$BRANCH"
      pr="$(ralph_gh pr list --repo "$REPO" --head "$BRANCH" --state open --json url --jq '.[0].url // empty')"
      if [[ -z "$pr" ]]; then
        title="$(ralph_gh issue view "$ISSUE" --repo "$REPO" --json title --jq .title)"
        body="$(printf 'Closes #%s\n\nImplemented by the pi loop (qwen). Verify run by the harness on %s:\n\n```\n%s\n```\n\nReview (Opus, code-review skill):\n\n%s\n' "$ISSUE" "$sha" "$(tail -c 6000 "$STATE/verify.log")" "$(cat "$STATE/review.md")")"
        pr="$(ralph_gh pr create --repo "$REPO" --base "$DEFAULT_BRANCH" --head "$BRANCH" --title "$title" --body "$body")"
      fi
      echo "ralph-pi: PR $pr — awaiting review (the loop never merges)" >&2
      echo "$pr"
      PASS=1
      return 0
    fi
    echo "ralph-pi: review fail on $sha" >&2
  fi
  { printf 'The review of your last commit (%s) failed. Fix every failing point below, commit again, and touch only the planned files.\n\n' "$sha"; cat "$STATE/review.md"; } > "$STATE/feedback.md"
}

review_handoff() {
  echo "ralph-pi: review still fail after 2 review rounds on #$ISSUE — handing this ticket to the owner" >&2
  ralph_gh issue comment "$ISSUE" --repo "$REPO" --body "$(printf 'ralph-pi: review still fail after 2 review rounds on `%s` (%s) — handing this ticket to the owner.\n\nLast review:\n\n%s\n' "$BRANCH" "$sha" "$(cat "$STATE/review.md")")" >/dev/null
  ralph_gh issue edit "$ISSUE" --repo "$REPO" --add-label ready-for-human --remove-label ready-for-agent >/dev/null
  exit 1
}

red_rerefine_comment() {
  echo "ralph-pi: Verify or scope red after $MAX iters on #$ISSUE — Opus re-refines it once" >&2
  ralph_gh issue comment "$ISSUE" --repo "$REPO" --body "$(printf 'ralph-pi: Verify or scope gate still red after %s iterations on `%s` (%s) — re-refining once.\n\nLast Verify output:\n\n```\n%s\n```\n' "$MAX" "$BRANCH" "$(git -C "$PROJECT_ROOT" rev-parse --short "$BRANCH")" "$(tail -c 6000 "$STATE/verify.log")")" >/dev/null
}

red_handoff() {
  local body
  echo "ralph-pi: still red after the re-refine on #$ISSUE — labelling ready-for-human; see $STATE/verify.log" >&2
  body="$(printf 'ralph-pi: Verify or scope gate still red after %s iterations on `%s` (%s), after one re-refine — handing this ticket to the owner.\n\nLast Verify output:\n\n```\n%s\n```\n' \
    "$MAX" "$BRANCH" "$(git -C "$PROJECT_ROOT" rev-parse --short "$BRANCH")" "$(tail -c 6000 "$STATE/verify.log")")"
  ralph_gh issue comment "$ISSUE" --repo "$REPO" --body "$body" >/dev/null
  ralph_gh issue edit "$ISSUE" --repo "$REPO" --add-label ready-for-human --remove-label ready-for-agent >/dev/null
  exit 1
}

# rerefine — Opus re-refines the ticket once. Returns 0 with a new plan;
# exits 2 (refused / model error), 1 (handed to the owner), 4 (split).
rerefine() {
  local rrc=0 body
  (cd "$PROJECT_ROOT" && "$RALPH_DIR/refine.sh" "$ISSUE") || rrc=$?
  [[ $rrc -ne 2 ]] || exit 2
  [[ $rrc -eq 0 ]] || exit 1
  body="$(ralph_issue_body "$ISSUE")"
  if ! grep -q '^## Execution plan[[:space:]]*$' <<<"$body"; then
    echo "ralph-pi: the re-refine split #$ISSUE into child tickets (commented on the issue) — stopping" >&2
    exit 4
  fi
}

case "$PHASE" in
  check) ralph_require_plan "$ISSUE"; echo "ralph-pi: #$ISSUE has a stamped, unchanged, fresh plan" >&2; exit 0 ;;
  build)
    if [[ "${RALPH_CONTINUE:-0}" == 1 ]]; then
      # After a failed review: same plan snapshot, feedback from the judge.
      PLAN_BODY="$(cat "$STATE/plan.md")"
      PLAN_HASH="$(cat "$STATE/plan.hash")"
    else
      ralph_require_plan "$ISSUE"
      # Fresh branch: RALPH_FRESH=1, or the stamped plan changed since the
      # branch was last built (an unchanged plan keeps its commits).
      if [[ "${RALPH_FRESH:-0}" == 1 ]]; then
        drop_branch
      elif [[ -s "$STATE/branch.hash" && "$(cat "$STATE/branch.hash")" != "$(ralph_plan_hash "$PLAN_BODY")" ]]; then
        echo "ralph-pi: the plan changed since $BRANCH was built — dropping the branch" >&2
        drop_branch
      fi
      snapshot_plan
      rm -f "$STATE/feedback.md"
    fi
    ensure_wt
    printf '%s\n' "$PLAN_HASH" > "$STATE/branch.hash"
    build "$@"
    if [[ $GREEN -eq 1 ]]; then
      # Force: a fresh run after a re-refine replaces an earlier pushed branch.
      "$AS_BOT" git -C "$WT" push -q -f -u origin "$BRANCH"
      echo "ralph-pi: pushed $BRANCH ($sha) for the judge" >&2
      exit 0
    fi
    if [[ "${RALPH_ROUND:-1}" == 2 ]]; then red_handoff; fi
    red_rerefine_comment
    exit 1
    ;;
  judge)
    PLAN_BODY="$(ralph_issue_body "$ISSUE")"
    # The branch comes from the build sandbox via GitHub; a worktree left by
    # an earlier run would hold the old branch checked out.
    [[ ! -d "$WT" ]] || git -C "$PROJECT_ROOT" worktree remove --force "$WT"
    git -C "$PROJECT_ROOT" worktree prune
    "$AS_BOT" git -C "$PROJECT_ROOT" fetch -q origin "+refs/heads/$BRANCH:refs/heads/$BRANCH"
    sha="$(git -C "$PROJECT_ROOT" rev-parse --short "$BRANCH")"
    [[ -s "$STATE/verify.log" ]] || { echo "ralph-pi: no $STATE/verify.log from the build — refusing" >&2; exit 2; }
    judge
    if [[ $PASS -eq 1 ]]; then exit 0; fi
    if [[ "${RALPH_REVIEWS:-0}" -ge 1 ]]; then review_handoff; fi
    exit 1
    ;;
  rerefine)
    rerefine
    exit 0
    ;;
esac

# PHASE=all: everything in this process.
ralph_require_plan "$ISSUE"
reviews=0
for ((round = 1; round <= 2; round++)); do
  snapshot_plan
  ensure_wt
  rm -f "$STATE/feedback.md"
  while :; do
    build "$@"
    if [[ $GREEN -eq 0 ]]; then break; fi
    judge
    if [[ $PASS -eq 1 ]]; then exit 0; fi
    reviews=$((reviews + 1))
    if [[ $reviews -ge 2 ]]; then review_handoff; fi
  done

  [[ $round -eq 1 ]] || break
  red_rerefine_comment
  rerefine
  # Fresh qwen run on the new plan: drop the red branch (never pushed) and
  # rebuild the worktree from the current origin tip.
  drop_branch
  "$AS_BOT" git -C "$PROJECT_ROOT" fetch -q origin "$DEFAULT_BRANCH"
  ralph_require_plan "$ISSUE"
done
red_handoff
