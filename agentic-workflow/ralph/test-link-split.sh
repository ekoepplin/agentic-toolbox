#!/bin/bash
# test-link-split — proves ralph_link_split links split children as /to-tickets
# does, using a stub gh that logs every call. No network, no repo writes.
# Parent #10 is open-blocked by #50; #11 has no blocker line, #12 names its
# own blockers (a sibling and the same #50, to prove dedup).
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")"

tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

cat > "$tmp/gh" <<'STUB'
#!/bin/bash
echo "$*" >> "$GH_LOG"
case "$*" in
  "issue view 12 "*) printf 'Blocked by: #11, #50\n' ;;
  "issue view "*) echo "no blockers" ;;
  *dependencies/blocked_by\ --jq*) echo 50 ;;
  "api repos/o/r/issues/"*" --jq .id") n="${2##*/}"; echo $((1000 + n)) ;;
esac
STUB
chmod +x "$tmp/gh"

export GH_LOG="$tmp/gh.log"
: > "$GH_LOG"
export PATH="$tmp:$PATH"

# shellcheck source=/dev/null
source ./lib.sh
REPO=o/r

ralph_link_split 10 11 12

check() {
  grep -qxF "$1" "$GH_LOG" || { echo "missing gh call: $1" >&2; exit 1; }
}
check "api --method POST repos/o/r/issues/10/sub_issues -F sub_issue_id=1011"
check "api --method POST repos/o/r/issues/10/sub_issues -F sub_issue_id=1012"
check "api --method POST repos/o/r/issues/12/dependencies/blocked_by -F issue_id=1011"
check "api --method POST repos/o/r/issues/12/dependencies/blocked_by -F issue_id=1050"
check "api --method POST repos/o/r/issues/11/dependencies/blocked_by -F issue_id=1050"
# No reverse edge, and no duplicate: #12 names #50 itself and inherits it.
if grep -q "issues/11/dependencies/blocked_by -F issue_id=1012" "$GH_LOG"; then
  echo "reverse edge #11 -> #12" >&2
  exit 1
fi
if [ "$(grep -cF 'api --method POST repos/o/r/issues/12/dependencies/blocked_by -F issue_id=1050' "$GH_LOG")" -ne 1 ]; then
  echo "edge #12 -> #50 must appear exactly once (dedup)" >&2
  exit 1
fi

echo "test-link-split: ok"