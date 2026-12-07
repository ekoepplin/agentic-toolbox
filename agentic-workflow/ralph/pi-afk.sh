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
#       output commented, or the Opus review (/skill:code-review) still fail
#       after 2 review rounds (a red hidden check counts as a fail): the last
#       review commented, ready-for-human · 2 refused (no plan, stale plan,
#       bad args) or model unreachable (no labels touched) · 3 green without any commit (the plan's checks don't fail
#       on base) · 4 the re-refine split the ticket into child tickets
#       · 5 hidden checks unavailable: Opus gave no valid section; or review
#       error (pi failed, no RALPH-REVIEW line); nothing pushed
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
if [[ -n "$PROVIDER" ]] && ! ralph_model_reachable "$PROVIDER"; then
  echo "ralph-pi: model unreachable ($PROVIDER /models) — stopping; labels and plan untouched" >&2
  exit 2
fi

ralph_target
ralph_require_bot
AS_BOT="$RALPH_ROOT/.devcontainer/as-bot.sh"
# Through as-bot: inside a workbench plain git has no GitHub credentials.
# Fetch before the plan check, so its staleness check sees the current tip.
"$AS_BOT" git -C "$PROJECT_ROOT" fetch -q origin "$DEFAULT_BRANCH"
ralph_require_plan "$ISSUE"

BRANCH="ralph/issue-$ISSUE"
# Per repo: issue numbers repeat across repos.
WT="${RALPH_WORKTREES:-$HOME/.cache/ralph}/${REPO/\//-}/issue-$ISSUE"
STATE="$WT.state"
mkdir -p "$STATE"
hidden=""
reviews=0
trap 'rm -f "${hidden:-}"' EXIT

for ((round = 1; round <= 2; round++)); do
  # Snapshot of the stamped plan: Verify and the scope gate run from it, and the
  # run stops if the live plan changes underneath it (even when re-stamped).
  PLAN_HASH="$(ralph_plan_hash "$PLAN_BODY")"
  printf '%s\n' "$PLAN_BODY" > "$STATE/plan.md"

  if [[ ! -d "$WT" ]]; then
    if git -C "$PROJECT_ROOT" rev-parse -q --verify "refs/heads/$BRANCH" >/dev/null; then
      git -C "$PROJECT_ROOT" worktree add -q "$WT" "$BRANCH"
    else
      git -C "$PROJECT_ROOT" worktree add -q -b "$BRANCH" "$WT" "origin/$DEFAULT_BRANCH"
    fi
  fi
  echo "ralph-pi: $REPO#$ISSUE on $BRANCH (from origin/$DEFAULT_BRANCH) in $WT (max $MAX iters)" >&2

  rm -f "$STATE/feedback.md"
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
      hidden="$(mktemp "${TMPDIR:-/tmp}/ralph-hidden-checks.XXXXXX")"
      plan_base="$(ralph_plan_marker "$PLAN_BODY")"
      if ! ralph_opus_hidden "$PLAN_BODY" "${plan_base%% *}" "$hidden"; then
        rm -f "$hidden"
        echo "ralph-pi: hidden checks unavailable — Opus gave no valid '## Hidden checks' section; not pushing" >&2
        exit 5
      fi
      hrc=0
      ralph_hidden_checks "$(cat "$hidden")" "$BRANCH" "$STATE/hidden.log" || hrc=$?
      rm -f "$hidden"
      sha="$(git -C "$PROJECT_ROOT" rev-parse --short "$BRANCH")"
      if [[ $hrc -ne 0 ]]; then
        echo "ralph-pi: hidden checks red after iter $i" >&2
        {
          printf 'Verify is green on your last commit (%s), but the hidden checks failed for:\n\n' "$sha"
          grep FAILED "$STATE/hidden.log"
          printf '\nRe-read those acceptance criteria and implement the behaviour they ask for, not only what Verify checks.\n'
        } > "$STATE/review.md"
      else
        if ! ralph_review "$ISSUE" "$BRANCH" "$STATE/verify.log" "$STATE/review.md" || ! verdict="$(ralph_review_verdict "$STATE/review.md")"; then
          echo "ralph-pi: review error — pi failed or no RALPH-REVIEW line in $STATE/review.md; not pushing" >&2
          exit 5
        fi
        if [[ "$verdict" == pass ]]; then
          "$AS_BOT" git -C "$WT" push -q -u origin "$BRANCH"
          pr="$(ralph_gh pr list --repo "$REPO" --head "$BRANCH" --state open --json url --jq '.[0].url // empty')"
          if [[ -z "$pr" ]]; then
            title="$(ralph_gh issue view "$ISSUE" --repo "$REPO" --json title --jq .title)"
            body="$(printf 'Closes #%s\n\nImplemented by the pi loop (qwen). Verify run by the harness on %s:\n\n```\n%s\n```\n\nReview (Opus, /skill:code-review):\n\n%s\n' "$ISSUE" "$sha" "$(tail -c 6000 "$STATE/verify.log")" "$(cat "$STATE/review.md")")"
            pr="$(ralph_gh pr create --repo "$REPO" --base "$DEFAULT_BRANCH" --head "$BRANCH" --title "$title" --body "$body")"
          fi
          echo "ralph-pi: PR $pr — awaiting review (the loop never merges)" >&2
          echo "$pr"
          exit 0
        fi
        echo "ralph-pi: review fail after iter $i" >&2
      fi
      reviews=$((reviews + 1))
      if [[ $reviews -ge 2 ]]; then
        echo "ralph-pi: review still fail after 2 review rounds on #$ISSUE — handing this ticket to the owner" >&2
        ralph_gh issue comment "$ISSUE" --repo "$REPO" --body "$(printf 'ralph-pi: review still fail after 2 review rounds on `%s` (%s) — handing this ticket to the owner.\n\nLast review:\n\n%s\n' "$BRANCH" "$sha" "$(cat "$STATE/review.md")")" >/dev/null
        ralph_gh issue edit "$ISSUE" --repo "$REPO" --add-label ready-for-human --remove-label ready-for-agent >/dev/null
        exit 1
      fi
      { printf 'The review of your last commit (%s) failed. Fix every failing point below, commit again, and touch only the planned files.\n\n' "$sha"; cat "$STATE/review.md"; } > "$STATE/feedback.md"
      i=0
      continue
    fi

    echo "ralph-pi: Verify or scope gate red after iter $i" >&2
    {
      printf 'The loop ran the Verify commands and the scope gate on your last commit (%s); they failed.\n' \
        "$(git -C "$PROJECT_ROOT" rev-parse --short "$BRANCH")"
      printf 'Fix the cause, commit again, touch only the planned files, and do not change the Verify commands.\n\n```\n%s\n```\n' \
        "$(tail -c 6000 "$STATE/verify.log")"
    } > "$STATE/feedback.md"
  done

  [[ $round -eq 1 ]] || break
  echo "ralph-pi: Verify or scope red after $MAX iters on #$ISSUE — Opus re-refines it once" >&2
  ralph_gh issue comment "$ISSUE" --repo "$REPO" --body "$(printf 'ralph-pi: Verify or scope gate still red after %s iterations on `%s` (%s) — re-refining once.\n\nLast Verify output:\n\n```\n%s\n```\n' "$MAX" "$BRANCH" "$(git -C "$PROJECT_ROOT" rev-parse --short "$BRANCH")" "$(tail -c 6000 "$STATE/verify.log")")" >/dev/null
  rrc=0; (cd "$PROJECT_ROOT" && "$RALPH_DIR/refine.sh" "$ISSUE") || rrc=$?
  [[ $rrc -ne 2 ]] || exit 2
  [[ $rrc -eq 0 ]] || exit 1
  body="$(ralph_issue_body "$ISSUE")"
  if ! grep -q '^## Execution plan[[:space:]]*$' <<<"$body"; then
    echo "ralph-pi: the re-refine split #$ISSUE into child tickets (commented on the issue) — stopping" >&2
    exit 4
  fi
  # Fresh qwen run on the new plan: drop the red branch (never pushed) and
  # rebuild the worktree from the current origin tip.
  git -C "$PROJECT_ROOT" worktree remove --force "$WT"
  git -C "$PROJECT_ROOT" branch -D "$BRANCH"
  "$AS_BOT" git -C "$PROJECT_ROOT" fetch -q origin "$DEFAULT_BRANCH"
  ralph_require_plan "$ISSUE"
done

echo "ralph-pi: still red after the re-refine on #$ISSUE — labelling ready-for-human; see $STATE/verify.log" >&2
body="$(printf 'ralph-pi: Verify or scope gate still red after %s iterations on `%s` (%s), after one re-refine — handing this ticket to the owner.\n\nLast Verify output:\n\n```\n%s\n```\n' \
  "$MAX" "$BRANCH" "$(git -C "$PROJECT_ROOT" rev-parse --short "$BRANCH")" "$(tail -c 6000 "$STATE/verify.log")")"
ralph_gh issue comment "$ISSUE" --repo "$REPO" --body "$body" >/dev/null
ralph_gh issue edit "$ISSUE" --repo "$REPO" --add-label ready-for-human --remove-label ready-for-agent >/dev/null
exit 1
