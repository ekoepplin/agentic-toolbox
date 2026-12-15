#!/bin/bash
# test-grill — grill.sh stamps a clean plan (#184), comments the unstated
# assumptions and hands the ticket to the owner on RALPH-GRILL: assumptions
# (never stamping), and stops with exit 2 on a failing model call or a missing
# verdict; refine.sh with RALPH_REFINE_STAMP=0 leaves a green plan unstamped.
# Stubs pi, gh and `git fetch`; a throwaway target repo. No network.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$tmp/bin" "$tmp/target"

cat > "$tmp/bin/gh" <<'STUB'
#!/bin/bash
echo "$*" >> "$STUB_LOG"
case "$*" in
  "repo view"*) echo master ;;
  "issue view"*"--jq .title"*) echo "Ticket" ;;
  "issue view"*"--jq .body"*) cat "$BODY" ;;
  "issue edit"*"--body-file"*) cat > "$BODY" ;;
  "issue view"*) echo "" ;;
  "api"*) echo "[]" ;;
esac
STUB
# pi: the first $PI_FAILS calls fail like a 429, then it answers $PI_ANSWER.
# Records its stdin ($PI_IN) and arguments ($PI_ARGS).
cat > "$tmp/bin/pi" <<'STUB'
#!/bin/bash
cat > "$PI_IN"
echo "$*" >> "$PI_ARGS"
n=$(( $(cat "$PI_COUNT" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$PI_COUNT"
if [[ $n -le $PI_FAILS ]]; then
  echo '429 {"type":"error","error":{"type":"rate_limit_error"}}' >&2; exit 1
fi
printf '%b\n' "$PI_ANSWER"
STUB
cat > "$tmp/bin/git" <<STUB
#!/bin/bash
for a in "\$@"; do [[ "\$a" == fetch ]] && exit 0; done
exec $(command -v git) "\$@"
STUB
chmod +x "$tmp/bin/"*

cat > "$tmp/plan.md" <<'PLAN'
# Ticket

## Acceptance criteria

- [ ] works

## Execution plan

1. create done.txt

**Out of scope:** nothing else.

```files
done.txt (new)
```

## Verify

```
test -f done.txt  # AC1
```
PLAN

cat > "$tmp/nope.md" <<'PLAN'
# Ticket

## Acceptance criteria

- [ ] works
PLAN

cd "$tmp/target"
git init -q -b master
git -c user.name=t -c user.email=t@t commit -q --allow-empty -m init
git remote add origin https://github.com/o/r.git
git update-ref refs/remotes/origin/master HEAD

export PATH="$tmp/bin:$PATH" STUB_LOG="$tmp/gh.log" PI_COUNT="$tmp/pi.count"
export PI_ARGS="$tmp/pi.args" PI_IN="$tmp/pi.in" BODY="$tmp/body.md"
export RALPH_BACKOFF_SECONDS=0 RALPH_INFRA_RETRIES=2
unset BOT_GIT_USER PI_GIT_USER

run() { # <pi fails> <pi answer> [body file] -> sets rc, calls, stamped, labelled
  : > "$STUB_LOG"; rm -f "$PI_COUNT" "$PI_ARGS" "$PI_IN"
  cp "${3:-$tmp/plan.md}" "$BODY"
  rc=0
  PI_FAILS="$1" PI_ANSWER="$2" HOME="$tmp" "$here/grill.sh" 7 > "$tmp/out" 2>&1 || rc=$?
  calls="$(cat "$PI_COUNT" 2>/dev/null || echo 0)"
  stamped=no; if grep -q '^<!-- ralph:plan ' "$BODY"; then stamped=yes; fi
  labelled=no; if grep -q 'ready-for-human' "$STUB_LOG"; then labelled=yes; fi
}
fails=0
expect() { [[ "$1" == "$2" ]] || { echo "$3: got $1, want $2" >&2; tail -20 "$tmp/out" >&2; fails=$((fails + 1)); }; }

run 0 'Q1 answered by step 1\nRALPH-GRILL: clean'   # plan answers everything
expect "$rc" 0 "clean rc"
expect "$stamped" yes "clean stamped"
expect "$labelled" no "clean not labelled"
expect "$(grep -c 'issue comment' "$STUB_LOG" || true)" 0 "clean no comment"
expect "$(grep -c -- '--name grill #7' "$PI_ARGS")" 1 "clean pi name"
expect "$(grep -c 'RALPH-GRILL: assumptions' "$PI_IN")" 1 "clean prompt sent"
expect "$(grep -c 'create done.txt' "$PI_IN")" 1 "clean body sent"

run 0 'GAP-MARK: where does done.txt go?\nRALPH-GRILL: assumptions'   # a gap
expect "$rc" 1 "assumptions rc"
expect "$labelled" yes "assumptions labelled"
expect "$(grep -c -- '--remove-label ready-for-agent' "$STUB_LOG")" 1 "assumptions label swap"
expect "$(grep -c 'unstated assumptions' "$STUB_LOG")" 1 "assumptions commented"
expect "$(grep -c 'GAP-MARK' "$STUB_LOG")" 1 "assumptions reply posted"
expect "$(grep -c 'RALPH-GRILL:' "$STUB_LOG" || true)" 0 "assumptions verdict not posted"
expect "$stamped" no "assumptions not stamped"

run 99 ''                     # model call keeps failing
expect "$rc" 2 "pi error rc"
expect "$calls" 3 "pi error retried"
expect "$labelled" no "pi error not labelled"
expect "$stamped" no "pi error not stamped"

run 0 'just thinking'         # an answer without a verdict line
expect "$rc" 2 "no verdict rc"
expect "$labelled" no "no verdict not labelled"
expect "$stamped" no "no verdict not stamped"

run 0 '' "$tmp/nope.md"       # no plan to grill
expect "$rc" 2 "no plan rc"
expect "$calls" 0 "no plan pi never called"

# refine.sh with RALPH_REFINE_STAMP=0: a green plan stays unstamped; unset stamps.
: > "$STUB_LOG"; rm -f "$PI_COUNT" "$PI_ARGS" "$PI_IN"; cp "$tmp/plan.md" "$BODY"
rc=0
PI_FAILS=0 PI_ANSWER='RALPH-REFINE: plan' RALPH_REFINE_STAMP=0 HOME="$tmp" \
  "$here/refine.sh" 7 > "$tmp/out" 2>&1 || rc=$?
expect "$rc" 0 "refine STAMP=0 rc"
expect "$(grep -c '^<!-- ralph:plan ' "$BODY")" 0 "refine STAMP=0 not stamped"
expect "$(grep -c 'grill.sh stamps it' "$tmp/out")" 1 "refine STAMP=0 says grill stamps"

rc=0
PI_FAILS=0 PI_ANSWER='RALPH-REFINE: plan' HOME="$tmp" \
  "$here/refine.sh" 7 > "$tmp/out" 2>&1 || rc=$?
expect "$rc" 0 "refine default rc"
expect "$(grep -c '^<!-- ralph:plan ' "$BODY")" 1 "refine default stamped"

[[ $fails -eq 0 ]] || { echo "test-grill: $fails failed" >&2; exit 1; }
echo "test-grill: ok"
