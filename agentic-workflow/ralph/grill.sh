#!/bin/bash
# Grill (Opus, through pi): stress-test ONE refined, unstamped plan against
# the ticket's acceptance criteria before it is stamped (prompt-grill.md — the
# grilling skill pasted in, adapted for non-interactive use). Opus maps the
# plan's design tree, asks the whole frontier as numbered questions and checks
# whether the plan or the code at the base already answers each one. Clean ->
# plan-stamp.sh stamps it. Unstated assumptions -> Opus's reply is commented
# on the issue and the ticket goes to the owner (ready-for-human); the plan
# stays unstamped. No labels or stamp are touched when the model call fails.
# Wiring it into sandbox.sh is a sibling ticket (#168).
#
# Run it from the root of the target repo, like refine.sh.
#
# Exit: 0 clean — plan stamped
#       1 the plan has unstated assumptions — handed to the owner (ready-for-human)
#       2 bad args / no plan / model unreachable, or the model call still failing
#       (429, overload, pi error) after the retries / no verdict line
#
# See docs/harnesses/pi-agent-harness/ralph-on-pi.md -> Refine.
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/lib.sh"

usage() {
  echo "Usage: $0 <issue-number> [--model PROVIDER/ID]   (default: \$RALPH_REFINE_MODEL, else anthropic/claude-opus-5-5)" >&2
  exit 2
}

ISSUE="${1:-}"
[[ "$ISSUE" =~ ^[0-9]+$ ]] || usage
shift
MODEL="${RALPH_REFINE_MODEL:-anthropic/claude-opus-5-5}"
while [[ $# -gt 0 ]]; do
  case "$1" in
    --model) [[ $# -ge 2 && -n "$2" ]] || usage; MODEL="$2"; shift 2 ;;
    *) usage ;;
  esac
done

INFRA_RETRIES="${RALPH_INFRA_RETRIES:-3}" # retries of a failed model call
BACKOFF="${RALPH_BACKOFF_SECONDS:-60}"    # first wait; doubles per retry

ralph_target
AS_BOT="$RALPH_ROOT/.devcontainer/as-bot.sh"
ERR="$(mktemp "${TMPDIR:-/tmp}/ralph-grill.XXXXXX")"
trap 'rm -f "$ERR"' EXIT

body="$(ralph_issue_body "$ISSUE")" || exit 2
if ! problem="$(ralph_plan_problem "$body" unstamped)"; then
  echo "grill: #$ISSUE: $problem — no plan to grill" >&2
  exit 2
fi

"$AS_BOT" git -C "$PROJECT_ROOT" fetch -q origin "$DEFAULT_BRANCH"
base="$(git -C "$PROJECT_ROOT" rev-parse "origin/$DEFAULT_BRANCH")"

# Opus runs in pi (the owner's Anthropic subscription, also in a sandbox); it
# only reads code, so no edit/write tools. The mission goes in on stdin, not
# as an argument: a large ticket can exceed the 128 KiB MAX_ARG_STRLEN.
mission="$(printf 'MISSION: grill the plan of issue #%s of %s against base %s (origin/%s).\n\n# Issue #%s: %s\n\n%s\n\n%s' \
  "$ISSUE" "$REPO" "$base" "$DEFAULT_BRANCH" "$ISSUE" \
  "$(ralph_gh issue view "$ISSUE" --repo "$REPO" --json title --jq .title)" \
  "$body" "$(cat "$RALPH_DIR/prompt-grill.md")")"

retry=0
while :; do
  prc=0
  out="$(printf '%s' "$mission" | "$AS_BOT" pi -a -p --model "$MODEL" --name "grill #$ISSUE" \
      --tools read,bash,grep,find,ls 2>"$ERR")" || prc=$?
  cat "$ERR" >&2
  if [[ $prc -ne 0 ]] && ralph_conn_error "$ERR"; then
    echo "grill: #$ISSUE: model unreachable — stopping; nothing changed" >&2
    exit 2
  fi
  printf '%s\n' "$out" >&2
  verdict="$(printf '%s\n' "$out" | grep '^RALPH-GRILL: ' | tail -n1 || true)"
  if [[ -n "$verdict" ]] || ! ralph_infra_error "$out" "$ERR" "$prc"; then break; fi
  if [[ $retry -ge $INFRA_RETRIES ]]; then
    echo "grill: #$ISSUE: model call still failing after $INFRA_RETRIES retries — stopping; nothing changed" >&2
    exit 2
  fi
  wait=$((BACKOFF * (1 << retry)))
  retry=$((retry + 1))
  echo "grill: #$ISSUE: model call failed (pi exit $prc, no verdict) — retry $retry/$INFRA_RETRIES in ${wait}s" >&2
  sleep "$wait"
done

case "$verdict" in
  "RALPH-GRILL: clean"*)
    rc=0
    "$RALPH_DIR/plan-stamp.sh" "$ISSUE" || rc=$?
    exit "$rc" ;;
  "RALPH-GRILL: assumptions"*)
    notes="$(printf '%s\n' "$out" | grep -v '^RALPH-GRILL: ' || true)"
    ralph_gh issue comment "$ISSUE" --repo "$REPO" \
      --body "$(printf 'grill: the plan has unstated assumptions — handing this ticket to the owner.\n\n%s\n' "$notes")" >/dev/null
    ralph_gh issue edit "$ISSUE" --repo "$REPO" --add-label ready-for-human --remove-label ready-for-agent >/dev/null
    echo "grill: #$ISSUE: the plan has unstated assumptions — commented, labelled ready-for-human; plan not stamped" >&2
    exit 1 ;;
  *)
    echo "grill: #$ISSUE: no RALPH-GRILL verdict line — nothing changed" >&2
    exit 2 ;;
esac
