#!/bin/bash
# test-verdicts — ralph_review_verdict (Markdown-tolerant, #130) and
# ralph_infra_error (model-call failure vs answer, #131). No network.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# shellcheck source=/dev/null
source ./lib.sh

fails=0
verdict() { # <expected> <expected-rc> <file content>
  local got rc=0
  printf '%s\n' "$3" > "$tmp/review.md"
  got="$(ralph_review_verdict "$tmp/review.md")" || rc=$?
  [[ "$got" == "$1" && "$rc" == "$2" ]] || { echo "verdict: '$3' -> $got/$rc, want $1/$2" >&2; fails=$((fails + 1)); }
}
verdict pass 0 'RALPH-REVIEW: pass'
verdict pass 0 '**RALPH-REVIEW: pass**'
verdict fail 0 'RALPH-REVIEW: **fail**'
verdict pass 0 'RALPH-REVIEW: PASS'
verdict pass 0 '  `RALPH-REVIEW: Pass.`'
verdict fail 0 $'RALPH-REVIEW: pass\nmore text\nRALPH-REVIEW: fail'  # the last line wins
verdict error 2 'RALPH-REVIEW: maybe'
verdict error 2 'RALPH-REVIEW: passed with notes'
verdict error 2 'no verdict here'

infra() { # <expected 0|1> <stdout> <stderr> <pi rc>
  local rc=0
  printf '%s\n' "$3" > "$tmp/err"
  ralph_infra_error "$2" "$tmp/err" "$4" || rc=$?
  [[ "$rc" == "$1" ]] || { echo "infra: out='$2' err='$3' prc=$4 -> $rc, want $1" >&2; fails=$((fails + 1)); }
}
infra 0 '' '' 0                                                              # no output
infra 0 'partial' '' 1                                                       # pi non-zero
infra 0 '429 {"type":"error","error":{"type":"rate_limit_error"}}' '' 0     # error on stdout
infra 0 'x' 'Error: 529 overloaded_error' 0                                 # error on stderr
infra 0 'x' 'rate limit reached' 0
infra 1 'The plan needs a test for the 429 case, so I left it open.' '' 0  # an answer, not a failure

# The hidden-check section is found wherever it sits, as the review verdict is
# (#177): pi's print-mode system prompt pushes an assistant-style reply, and on a
# contract ticket — whose ACs are long shell commands with nothing to grep —
# Opus answers with prose around the section instead of the bare section.
hidden() { # <answer> — one section, 1-3 commands, and the prose survives stripping
  printf '%s\n' "$1" > "$tmp/hidden.md"
  [[ "$(grep -cE '^[[:space:]]*## Hidden checks[[:space:]]*$' "$tmp/hidden.md")" -eq 1 ]] \
    || { echo "hidden: no single section" >&2; fails=$((fails + 1)); return; }
  n="$(ralph_hidden_cmds "$(cat "$tmp/hidden.md")" | wc -l | tr -d ' ')"
  [[ "$n" -ge 1 && "$n" -le 3 ]] \
    || { echo "hidden: $n commands, want 1-3" >&2; fails=$((fails + 1)); }
  # Stripping is what keeps the checks away from the build sandbox. Prose before
  # the section survives; everything from the heading on is dropped, which is
  # right: a ticket body has nothing after its Hidden checks section.
  ralph_strip_hidden < "$tmp/hidden.md" | grep -q 'PROSE-MARK' \
    || { echo "hidden: stripping the section also lost the leading prose" >&2; fails=$((fails + 1)); }
}

hidden 'PROSE-MARK before.

## Hidden checks

```bash
bash scripts/check.sh  # AC1
```
'
hidden 'PROSE-MARK leads.

## Hidden checks

```bash
make check  # AC1, AC2
bash -n agentic-workflow/ralph/lib.sh  # AC3
```
'
hidden 'PROSE-MARK, then an indented heading.

  ## Hidden checks

```bash
grep -q AC3 spec.md  # AC3
```
'

# A ticket whose ACs are long shell commands (#177): one long line is one command.
long="$(printf 'x%.0s' $(seq 1 400))"
hidden "PROSE-MARK on a contract ticket.

## Hidden checks

\`\`\`bash
grep -q '$long' docs/spec.md  # AC1
\`\`\`
"

# Two sections is still a failure: the loop cannot pick one.
two='## Hidden checks

```bash
echo a  # AC1
```

## Hidden checks

```bash
echo b  # AC2
```'
[[ "$(printf '%s\n' "$two" | grep -cE '^[[:space:]]*## Hidden checks[[:space:]]*$')" == 2 ]] \
  || { echo "hidden: two sections must not read as one" >&2; fails=$((fails + 1)); }

[[ $fails -eq 0 ]] || { echo "test-verdicts: $fails failed" >&2; exit 1; }
echo "test-verdicts: ok"
