#!/bin/bash
# test-review-prompt — the Opus review does not ask pi to load a skill. The
# sandbox has no skill files (.agents/skills/ is gitignored, ~/.agents/ is
# empty), so /skill:code-review used to reach Opus as plain text and Opus
# improvised a review (#167). prompt-review.md carries the code-review skill's
# content (two axes, smell baseline) plus the harness's sections, and
# ralph_review sends that on stdin. Stubs pi and gh; a throwaway target repo.
# No model, no sandbox, no network. Runs on the Mac (bash 3.2).
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/target"

cat > "$tmp/bin/gh" <<'STUB'
#!/bin/bash
case "$*" in
  "repo view"*) echo master ;;
  "api user"*) echo bot ;;
  "api repos/"*) echo true ;;
  "issue view"*"--jq .body"*) printf '## Acceptance criteria\n\n- [ ] 1. REVIEW-MARK greets\n' ;;
esac
STUB
cat > "$tmp/bin/pi" <<'STUB'
#!/bin/bash
cat > "$PI_IN"
printf '## Standards\n\nnone.\n\n## Spec\n\nnone.\n\nAC1: pass — REVIEW-MARK greets\nRALPH-REVIEW: pass\n'
STUB
cat > "$tmp/bin/git" <<STUB
#!/bin/bash
for a in "\$@"; do [[ "\$a" == fetch ]] && exit 0; done
exec $(command -v git) "\$@"
STUB
chmod +x "$tmp/bin/"*

# master, then a branch that changes greet.sh: the diff is what is reviewed.
cd "$tmp/target"
git init -q -b master
printf 'echo hello\n' > greet.sh
git add greet.sh
git -c user.name=t -c user.email=t@t commit -q -m init
git remote add origin https://github.com/o/r.git
git update-ref refs/remotes/origin/master HEAD
git checkout -qb ralph/issue-7
printf 'echo "hello, world"\n' > greet.sh
git add greet.sh
git -c user.name=t -c user.email=t@t commit -q -m greet

export PATH="$tmp/bin:$PATH" HOME="$tmp"
export PI_IN="$tmp/pi.in" BOT_GIT_USER=bot BOT_GH_TOKEN=t

fails=0
bad() { echo "$1" >&2; fails=$((fails + 1)); }
must() { grep -qF -- "$2" "$1" || bad "$3: missing: $2"; }
mustnt() { grep -qF -- "$2" "$1" && bad "$3: must not contain: $2" || true; }

# AC1: the prompt file exists and carries the skill's content.
p="$here/prompt-review.md"
[[ -s "$p" ]] || { echo "prompt-review.md missing" >&2; exit 1; }
must "$p" '**Standards**' 'prompt-review.md'
must "$p" '**Spec**' 'prompt-review.md'
must "$p" '## Why two axes' 'prompt-review.md'
must "$p" '### 1. Pin the fixed point' 'prompt-review.md'
must "$p" '_Refactoring_' 'prompt-review.md'
# The skill's own method is pasted whole: all twelve smells of the baseline.
for smell in 'Mysterious Name' 'Duplicated Code' 'Feature Envy' 'Data Clumps' \
             'Primitive Obsession' 'Repeated Switches' 'Shotgun Surgery' \
             'Divergent Change' 'Speculative Generality' 'Message Chains' \
             'Middle Man' 'Refused Bequest'; do
  must "$p" "$smell" 'prompt-review.md'
done
# The harness's sections are lib.sh's job (as with prompt-hidden.md): the file
# holds the skill text and nothing else.
for s in '# TICKET' '# VERIFY LOG' '# DIFF' '# VERDICT' 'RALPH-REVIEW'; do
  mustnt "$p" "$s" 'prompt-review.md'
done

# AC2/AC3: what ralph_review actually sends.
printf 'VLOG-MARK\n' > "$tmp/vlog"
(
  # shellcheck source=/dev/null
  source "$here/lib.sh"
  PROJECT_ROOT="$tmp/target" REPO=o/r DEFAULT_BRANCH=master
  ralph_review 7 ralph/issue-7 "$tmp/vlog" "$tmp/out"
) || bad "ralph_review failed"
mustnt "$PI_IN" '/skill:code-review' 'prompt'
must "$PI_IN" "$(head -n1 "$here/prompt-review.md")" 'prompt'
must "$PI_IN" 'REVIEW-MARK greets' 'prompt'
must "$PI_IN" 'VLOG-MARK' 'prompt'
# lib.sh fills the sections after the skill text: the diff carries the change,
# each heading appears once, in order.
n="$(grep -c -- 'diff --git a/greet.sh' "$PI_IN" || true)"
[[ "$n" -ge 1 ]] || bad "prompt: the diff is empty"
prev=0
for m in '## Why two axes' '# TICKET' '# VERIFY LOG' '# DIFF' '# VERDICT'; do
  line="$(grep -nF -m1 -- "$m" "$PI_IN" | cut -d: -f1)"
  if [[ -z "$line" || "$line" -le "$prev" ]]; then bad "prompt: '$m' out of order (line ${line:-none})"; continue; fi
  prev="$line"
  n="$(grep -cxF -- "$m" "$PI_IN" || true)"
  if [[ "$n" != 1 ]]; then bad "prompt: '$m' appears $n times, want 1"; fi
done

if (( fails )); then
  echo "test-review-prompt: FAILED"
  exit 1
fi
echo "test-review-prompt: ok"
