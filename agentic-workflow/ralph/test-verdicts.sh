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

[[ $fails -eq 0 ]] || { echo "test-verdicts: $fails failed" >&2; exit 1; }
echo "test-verdicts: ok"
