#!/bin/bash
# run-record — one record per ralph run: a JSON line in a log outside any repo
# and the same summary as a ticket comment (issue #95). sandbox.sh's driver
# calls `record` once, on every exit path; the loop itself never records.
#
#   run-record.sh record <owner/repo> <issue> <log> [key=value ...]   append one line
#   run-record.sh report <log>                                        print a table
#
# Recording never changes the run: every failure is reported on stderr and the
# exit code is 0. Known fields: repo, issue, start, duration_s, refine_model,
# build_model, review_model, refine_attempts, iterations, review_rounds,
# hidden, exit, pr. owner_rework is filled in by hand after the merge; a
# numeric field given a non-number is recorded as null, not as a string.
#
# Portable to macOS's stock bash 3.2; needs jq.
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=/dev/null
source "$here/lib.sh"

# Fields that hold a number; every other field is a string.
NUMERIC=" duration_s refine_attempts iterations review_rounds exit "

# ralph_record_json <log> [key=value ...] — appends this run's record as one
# JSON line to <log>. Reports its failures and returns 0: recording never
# fails a run.
ralph_record_json() {
  local log="$1" line kv k v argjson
  shift
  if ! command -v jq >/dev/null 2>&1; then
    echo "run-record: jq not found — no record appended" >&2
    return 0
  fi
  line='{}'
  for kv in "$@"; do
    k="${kv%%=*}"; v="${kv#*=}"
    [[ -n "$k" && "$v" != "$kv" ]] || { echo "run-record: ignoring malformed field '$kv'" >&2; continue; }
    argjson=--arg
    if [[ "$NUMERIC" == *" $k "* ]]; then
      if [[ "$v" =~ ^[0-9]+$ ]]; then
        argjson=--argjson
      else
        echo "run-record: $k='$v' is not a number — recorded as null" >&2
        v=null; argjson=--argjson
      fi
    fi
    line="$(jq -c --arg k "$k" "$argjson" v "$v" '. + {($k): $v}' <<<"$line")" || {
      echo "run-record: cannot build the record — no record appended" >&2
      return 0
    }
  done
  mkdir -p "$(dirname "$log")" 2>/dev/null || {
    echo "run-record: cannot create $(dirname "$log") — no record appended" >&2
    return 0
  }
  if ! printf '%s\n' "$line" >> "$log"; then
    echo "run-record: cannot append to $log — no record appended" >&2
    return 0
  fi
  echo "run-record: $log <- $(jq -c '{repo, issue, exit, iterations, review_rounds}' <<<"$line")" >&2
}

# ralph_record_comment <repo> <issue> <log> — comments the newest record in
# <log> on the ticket as the bot. Best effort, always returns 0.
ralph_record_comment() {
  local repo="$1" issue="$2" log="$3" rec body
  rec="$(tail -n1 "$log" 2>/dev/null)" || rec=""
  [[ -n "$rec" ]] || { echo "run-record: no record for $repo#$issue — no comment" >&2; return 0; }
  body="$(printf 'Run record:\n\n```json\n%s\n```\n' "$rec")"
  if ! printf '%s\n' "$body" | ralph_gh issue comment "$issue" --repo "$repo" --body-file - >/dev/null 2>&1; then
    echo "run-record: cannot comment the record on $repo#$issue" >&2
  fi
  return 0
}

usage() { echo "Usage: $0 record <owner/repo> <issue> <log> [key=value ...] | report <log>" >&2; exit 2; }

case "${1:-}" in
  record)
    [[ $# -ge 4 ]] || usage
    repo="$2"; issue="$3"; log="$4"
    ralph_record_json "$log" "${@:5}"
    ralph_record_comment "$repo" "$issue" "$log"
    ;;
  report)
    log="${2:-}"
    [[ -n "$log" && -r "$log" ]] || usage
    rows="$(mktemp)"
    trap 'rm -f "$rows"' EXIT
    jq -rs '
      def n: if type == "number" then . else 0 end;
      # Green means the run ended 0 *and* opened a PR. Exit 0 alone is not a
      # win: a run killed mid-phase can still leave 0 behind, and counting it
      # made the table report a green rate above the truth (#95).
      def ok: ((.exit | n) == 0) and ((.pr // "") != "");
      def n($f): (.[$f] // 0) | n;
      # Every def below runs on one array of records: the whole log, or one
      # group. Percentages are written out inline; a jq filter passed as an
      # argument would be evaluated against the the input of the caller, not the group.
      def mean($f): if length == 0 then "0" else ((((map(n($f)) | add) / length) * 10) | floor / 10 | tostring) end;
      def green: if length == 0 then "0%" else ((((map(select(ok)) | length) * 1000) / length) | floor / 10 | tostring) + "%" end;
      def per($key): group_by(.[$key] // "?")[]
        | [ (.[0][$key] // "?" | tostring), (length | tostring),
            green,
            mean("iterations"), mean("review_rounds") ];
      (["runs", (length | tostring)],
       ["green", (map(select(ok)) | length | tostring) + " of " + (length | tostring) + " (" + green + ")"],
       ["mean iterations", mean("iterations")],
       ["mean review rounds", mean("review_rounds")],
       ["review-fail rate", if length == 0 then "0%" else (((map(select((.review_rounds | n) > 0)) | length) * 1000 / length) | floor / 10 | tostring) + "%" end],
       ["hidden red", if length == 0 then "0%" else (((map(select(.hidden == "red")) | length) * 1000 / length) | floor / 10 | tostring) + "%" end],
       ["handed to owner", (map(select((.exit | n) == 1 or (.exit | n) == 4)) | length | tostring)],
       [""],
       ["per build model", "runs", "green", "mean iterations", "mean review rounds"],
       [per("build_model")],
       [""],
       ["per refine model", "runs", "green", "mean iterations", "mean review rounds"],
       [per("refine_model")])
      | .[] | if type == "array" then @tsv else . end
    ' "$log" > "$rows"
    # column(1) ships in Debian's bsdextrautils, which the DHI shell sandbox does
    # not have, so piping into it makes the report fail there (#189). It is used
    # only when it is on PATH; otherwise the raw TSV is printed.
    if command -v column >/dev/null 2>&1; then
      column -t -s "$(printf '\t')" < "$rows"
    else
      cat "$rows"
    fi
    ;;
  *) usage ;;
esac
exit 0
