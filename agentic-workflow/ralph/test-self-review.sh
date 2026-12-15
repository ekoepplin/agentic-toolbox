#!/bin/bash
# test-self-review — the build phase runs a fresh-context qwen self-review
# (ralph_self_review, #166) after each green commit and before Verify, with
# pi --no-session and the implementer's own model: RALPH-SELF-REVIEW: findings
# goes back to qwen as # PREVIOUS ITERATION feedback (Verify skipped that
# iteration); clean, a malformed answer or a failed pi call proceed to Verify
# without stopping. Stubs pi, gh, curl and `git fetch`/`push`; a throwaway
# target repo. No model, no sandbox, no network.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

fails=0

run_case() {
  local case="$1" max="$2" tmp rc=0 state
  tmp="$(mktemp -d)"
  mkdir -p "$tmp/bin" "$tmp/target" "$tmp/.pi/agent"

  cat > "$tmp/bin/gh" <<'STUB'
#!/bin/bash
case "$*" in
  "repo view"*) echo master ;;
  "api user"*) echo bot ;;
  "api repos/"*) echo true ;;
  "issue view"*"--jq .body"*) cat "$GH_BODY" ;;
  "issue view"*) echo "" ;;
esac
STUB
  # pi: --no-session is the self-review — logs its args and stdin, answers
  # per $SR_CASE; anything else is the implementer — logs its stdin and
  # commits a line to notes.md.
  cat > "$tmp/bin/pi" <<'STUB'
#!/bin/bash
if [[ " $* " == *" --no-session "* ]]; then
  n="$(cat "$PI_TMP/sr.count" 2>/dev/null || echo 0)"; n=$((n + 1))
  echo "$n" > "$PI_TMP/sr.count"
  echo "$*" >> "$PI_TMP/sr.args"
  cat > "$PI_TMP/sr.in.$n"
  case "$SR_CASE" in
    clean) printf 'ok\nRALPH-SELF-REVIEW: clean\n' ;;
    findings)
      if [[ $n -eq 1 ]]; then
        printf 'FINDING-MARK: the test does not test\nRALPH-SELF-REVIEW: findings\n'
      else
        printf 'ok\nRALPH-SELF-REVIEW: clean\n'
      fi ;;
    malformed) printf 'no verdict here\n' ;;
    error) printf 'boom\n' >&2; exit 1 ;;
  esac
  exit 0
fi
n="$(cat "$PI_TMP/impl.count" 2>/dev/null || echo 0)"; n=$((n + 1))
echo "$n" > "$PI_TMP/impl.count"
cat > "$PI_TMP/impl.in.$n"
echo iter >> notes.md
git add notes.md
git -c user.name=t -c user.email=t@t commit -q -m iter
STUB
  cat > "$tmp/bin/git" <<STUB
#!/bin/bash
for a in "\$@"; do [[ "\$a" == fetch || "\$a" == push ]] && exit 0; done
exec $(command -v git) "\$@"
STUB
  cat > "$tmp/bin/curl" <<'STUB'
#!/bin/bash
exit 0
STUB
  chmod +x "$tmp/bin/"*

  cd "$tmp/target"
  git init -q -b master
  git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
  git remote add origin https://github.com/o/r.git
  git update-ref refs/remotes/origin/master HEAD
  base="$(git rev-parse HEAD)"

  export PATH="$tmp/bin:$PATH" HOME="$tmp"
  unset PI_CODING_AGENT_DIR
  printf '{"providers":{"vllm-hpzgx":{"baseUrl":"http://x","apiKey":"k"}}}\n' > "$tmp/.pi/agent/models.json"
  export GH_BODY="$tmp/body" PI_TMP="$tmp" SR_CASE="$case"
  export BOT_GIT_USER=bot BOT_GH_TOKEN=t

  {
    printf '## Acceptance criteria\n\n- [ ] AC1: works\n\nTICKET-MARK\n\n'
    printf '## Execution plan\n\nstep\n\n```files\nnotes.md\n```\n\n'
    printf '## Verify\n\n```\ntrue  # AC1\n```\n'
  } > "$GH_BODY"
  hash="$(bash -c 'source "$1"; ralph_plan_hash "$(cat "$2")"' _ "$here/lib.sh" "$GH_BODY")"
  printf '\n<!-- ralph:plan base=%s hash=%s -->\n' "$base" "$hash" >> "$GH_BODY"

  state="$tmp/.cache/ralph/o-r/issue-7.state"
  mkdir -p "$state"

  RALPH_PHASE=build "$here/pi-afk.sh" 7 "$max" --backend vllm --model qwen > "$tmp/out" 2>&1 || rc=$?

  [[ $rc -eq 0 ]] || { echo "$case: exit $rc, want 0" >&2; tail -20 "$tmp/out" >&2; fails=$((fails + 1)); }
  [[ -f "$state/self-review.md" ]] || { echo "$case: no $state/self-review.md" >&2; fails=$((fails + 1)); }
  # Every self-review call: fresh context, the implementer's model, never Anthropic.
  if [[ -f "$tmp/sr.args" ]]; then
    while IFS= read -r line; do
      [[ "$line" == *--no-session* && "$line" == *"--model vllm-hpzgx/qwen"* && "$line" != *anthropic* ]] \
        || { echo "$case: sr.args line '$line' is not a fresh vllm-hpzgx/qwen --no-session call" >&2; fails=$((fails + 1)); }
    done < "$tmp/sr.args"
  fi
  # The self-review prompt: review skill pasted in, ticket, diff, verdict
  # instruction — no /skill: reference (the sandbox has no skill files).
  if [[ -f "$tmp/sr.in.1" ]]; then
    grep -qxF "$(head -1 "$here/prompt-review.md")" "$tmp/sr.in.1" \
      || { echo "$case: sr.in.1 lacks the prompt-review.md head" >&2; fails=$((fails + 1)); }
    grep -qF 'TICKET-MARK' "$tmp/sr.in.1" || { echo "$case: sr.in.1 lacks the ticket" >&2; fails=$((fails + 1)); }
    grep -qF 'diff --git a/notes.md' "$tmp/sr.in.1" || { echo "$case: sr.in.1 lacks the diff" >&2; fails=$((fails + 1)); }
    grep -qF 'RALPH-SELF-REVIEW' "$tmp/sr.in.1" || { echo "$case: sr.in.1 lacks the verdict instruction" >&2; fails=$((fails + 1)); }
    grep -qF '/skill:code-review' "$tmp/sr.in.1" && { echo "$case: sr.in.1 sends a /skill: reference" >&2; fails=$((fails + 1)); }
  fi
  # One qwen call and, unless findings with iters to spare, one self-review call.
  impl_n="$(cat "$tmp/impl.count" 2>/dev/null || echo 0)"
  sr_n="$(cat "$tmp/sr.count" 2>/dev/null || echo 0)"
  if [[ "$case" == findings ]]; then
    [[ $impl_n -eq 2 ]] || { echo "$case: $impl_n qwen calls, want 2" >&2; fails=$((fails + 1)); }
    [[ $sr_n -eq 2 ]] || { echo "$case: $sr_n self-review calls, want 2" >&2; fails=$((fails + 1)); }
    grep -qF '# PREVIOUS ITERATION' "$tmp/impl.in.2" \
      || { echo "$case: iter 2 got no # PREVIOUS ITERATION feedback" >&2; fails=$((fails + 1)); }
    grep -qF 'FINDING-MARK' "$tmp/impl.in.2" \
      || { echo "$case: iter 2 feedback lacks the finding" >&2; fails=$((fails + 1)); }
  else
    [[ $impl_n -eq 1 && $sr_n -eq 1 ]] \
      || { echo "$case: $impl_n qwen / $sr_n self-review calls, want 1 and 1" >&2; fails=$((fails + 1)); }
    if [[ "$case" == malformed || "$case" == error ]]; then
      grep -qF 'non-fatal' "$tmp/out" \
        || { echo "$case: no non-fatal note in the output" >&2; fails=$((fails + 1)); }
    fi
  fi

  cd /
  rm -rf "$tmp"
}

for case in clean findings malformed error; do
  if [[ "$case" == findings ]]; then run_case "$case" 2; else run_case "$case" 1; fi
done

[[ $fails -eq 0 ]] || { echo "test-self-review: $fails failed" >&2; exit 1; }
echo "test-self-review: ok"