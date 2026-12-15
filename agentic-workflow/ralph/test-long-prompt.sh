#!/bin/bash
# test-long-prompt — the four pi call sites (ralph_review, ralph_opus_hidden,
# refine.sh, pi-once.sh) pipe prompts over 128 KiB via stdin instead of one
# command-line argument (#129). The pi stub captures stdin into $PI_IN; each
# site must deliver it whole (> 131072 bytes) with the prompt sections still
# in order. Stubs pi, gh and `git fetch`; a throwaway target repo. No network.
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
  "issue view"*"number,title,body"*) printf '# Issue #7: Ticket\nState: OPEN\nLabels: \n\n'; cat "$GH_BODY" ;;
  "issue view"*"--jq .title"*) echo "Ticket" ;;
  "issue view"*"--jq .body"*) cat "$GH_BODY" ;;
esac
STUB
cat > "$tmp/bin/pi" <<'STUB'
#!/bin/bash
cat > "$PI_IN"
echo "RALPH-REFINE: human test"
STUB
cat > "$tmp/bin/git" <<STUB
#!/bin/bash
for a in "\$@"; do [[ "\$a" == fetch ]] && exit 0; done
exec $(command -v git) "\$@"
STUB
chmod +x "$tmp/bin/"*

cd "$tmp/target"
git init -q -b master
git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git remote add origin https://github.com/o/r.git
git update-ref refs/remotes/origin/master HEAD
base="$(git rev-parse HEAD)"

export PATH="$tmp/bin:$PATH" HOME="$tmp"
export GH_BODY="$tmp/body" PI_IN="$tmp/pi.in"
export BOT_GIT_USER=bot BOT_GH_TOKEN=t RALPH_BACKOFF_SECONDS=0
big="$(head -c 200000 /dev/zero | tr '\0' x)"

fails=0
check() { # <site> <marker>... — PI_IN arrived whole; markers in order
  local site="$1" prev=0 m line
  shift
  if [[ ! -s "$PI_IN" || "$(wc -c < "$PI_IN")" -le 131072 ]]; then
    echo "$site: prompt did not reach pi over 128 KiB" >&2; fails=$((fails + 1)); return
  fi
  for m in "$@"; do
    line="$(grep -nF -m1 -- "$m" "$PI_IN" | cut -d: -f1)" || true
    if [[ -z "$line" ]]; then
      echo "$site: marker missing: $m" >&2; fails=$((fails + 1)); return
    fi
    (( line > prev )) || { echo "$site: '$m' out of order (line $line after $prev)" >&2; fails=$((fails + 1)); return; }
    prev="$line"
  done
}

# site 1: ralph_review — ticket, Verify log and a 200 KiB diff in the prompt
printf 'TICKET-MARK' > "$GH_BODY"
printf 'VLOG-MARK\n' > "$tmp/vlog"
printf '%s\n' "$big" > big.txt
git add big.txt
git -c user.name=t -c user.email=t@t commit -q -m big
rm -f "$PI_IN"
(
  # shellcheck source=/dev/null
  source "$here/lib.sh"
  PROJECT_ROOT="$tmp/target" REPO=o/r DEFAULT_BRANCH=master
  ralph_review 7 HEAD "$tmp/vlog" "$tmp/out"
) || true
check review "$(head -n1 "$here/prompt-review.md")" '**Mysterious Name**' '# TICKET' TICKET-MARK '# VERIFY LOG' VLOG-MARK '# DIFF' big.txt '# VERDICT'

# site 2: ralph_opus_hidden — prompt-hidden.md plus the AC section
rm -f "$PI_IN"
(
  # shellcheck source=/dev/null
  source "$here/lib.sh"
  PROJECT_ROOT="$tmp/target"
  ralph_opus_hidden "$(printf '## Acceptance criteria\n\n- [ ] HIDDEN-MARK %s\n' "$big")" "$base" "$tmp/out"
) || true
check hidden "$(head -n1 "$here/prompt-hidden.md")" '## Acceptance criteria' HIDDEN-MARK
# the ticket's AC line must arrive whole, newline included. Found by its
# short marker and compared in bash: a grep with the 200 KiB line as its
# pattern runs BSD grep (macOS) out of memory (#158).
n="$(grep -nF -m1 -- HIDDEN-MARK "$PI_IN" | cut -d: -f1)" || true
{ [[ -n "$n" && "$(sed -n "${n}p" "$PI_IN")" == "- [ ] HIDDEN-MARK $big" ]] && [[ -z "$(tail -c1 "$PI_IN")" ]]; } \
  || { echo "hidden: AC section did not arrive whole (trailing newline stripped)" >&2; fails=$((fails + 1)); }

# site 3: refine.sh — a 200 KiB ticket body in the mission
printf 'REFINE-MARK %s\n' "$big" > "$GH_BODY"
rm -f "$PI_IN"
"$here/refine.sh" 7 > "$tmp/out" 2>&1 || true
check refine 'MISSION: refine issue #7' REFINE-MARK '# Comments (last' "$(head -n1 "$here/prompt-refine.md")"

# site 4: pi-once.sh — a stamped plan with a 200 KiB acceptance criterion
plan="$(printf '## Acceptance criteria\n\n- [ ] PIONCE-MARK %s\n\n## Execution plan\n\nstep\n\n```files\nREADME.md\n```\n\n## Verify\n\n```\ntrue  # AC1\n```\n' "$big")"
hash="$(source "$here/lib.sh"; ralph_plan_hash "$plan")"
printf '%s\n\n<!-- ralph:plan base=%s hash=%s -->\n' "$plan" "$base" "$hash" > "$GH_BODY"
rm -f "$PI_IN"
"$here/pi-once.sh" 7 --backend llamacpp > "$tmp/out" 2>&1 || true
check pi-once 'MISSION: deliver issue #7' PIONCE-MARK 'Recent commits:' "$(head -n1 "$here/prompt-pi.md")"

[[ $fails -eq 0 ]] || { echo "test-long-prompt: $fails failed" >&2; exit 1; }
echo "test-long-prompt: ok"