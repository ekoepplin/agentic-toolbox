# shellcheck shell=bash
# Shared plumbing for the ralph loop scripts — sourced, not executed.
#
#   once.sh / pi-once.sh   one iteration on one issue (Claude Code / pi)
#   afk.sh                 loop once.sh until the issue closes
#   pi-afk.sh              loop pi-once.sh until the harness-run Verify is
#                          green, then push + open a PR (never merge)
#
# Stays bash 3.2-compatible, so the loop also runs on a bare Mac.

RALPH_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# The base repo: it supplies these scripts, as-bot and .env.ralph. The repo the
# loop works on is the target (ralph_target) — a host project or the base.
RALPH_ROOT="$(cd "$RALPH_DIR/../.." && pwd)"

# An AFK loop must never wait on a credential prompt: missing credentials fail.
export GIT_TERMINAL_PROMPT=0

# ralph_gh <args...> — gh with the bot's credentials when BOT_GIT_USER is set
# (inside a workbench plain gh is not logged in); plain gh otherwise.
ralph_gh() { "$RALPH_ROOT/.devcontainer/as-bot.sh" gh "$@"; }

# ralph_target — the git repo of the current directory is the target: sets
# PROJECT_ROOT (its top level), REPO (owner/name of its GitHub origin) and
# DEFAULT_BRANCH (from GitHub). Exits 2 outside a git repo or without a
# GitHub origin.
ralph_target() {
  local url r
  PROJECT_ROOT="$(git rev-parse --show-toplevel 2>/dev/null)" \
    || { echo "ralph: $PWD is not inside a git repo — run from the target repo's root" >&2; exit 2; }
  url="$(git -C "$PROJECT_ROOT" remote get-url origin 2>/dev/null)" \
    || { echo "ralph: $PROJECT_ROOT has no origin remote" >&2; exit 2; }
  r="${url#https://github.com/}"; r="${r#git@github.com:}"; r="${r#ssh://git@github.com/}"; r="${r%.git}"; r="${r%/}"
  if [[ "$r" == "$url" || "$r" != */* || "$r" == */*/* ]]; then
    echo "ralph: origin '$url' is not a GitHub repo" >&2; exit 2
  fi
  REPO="$r"
  DEFAULT_BRANCH="$(ralph_default_branch "$REPO")" \
    || { echo "ralph: cannot read $REPO on GitHub (no access with these credentials?)" >&2; exit 2; }
}

# ralph_default_branch <owner/repo> — the repo's default branch on GitHub.
# The driver on the Mac needs it for a target it is not standing in (#176).
ralph_default_branch() {
  local b
  b="$(ralph_gh repo view "$1" --json defaultBranchRef --jq .defaultBranchRef.name 2>/dev/null)" || return 1
  [[ -n "$b" ]] || return 1
  printf '%s\n' "$b"
}

# .env.ralph at the repo root sets RALPH_BACKEND / RALPH_MODEL defaults.
if [[ -f "$RALPH_ROOT/.env.ralph" ]]; then
  set -a
  # shellcheck source=/dev/null
  source "$RALPH_ROOT/.env.ralph"
  set +a
fi

# ralph_parse_once <args...> — sets ISSUE, BACKEND, MODEL (flag > .env.ralph >
# built-in default). Calls the sourcing script's usage() on bad input.
# shellcheck disable=SC2034  # ISSUE/BACKEND/MODEL are read by the caller
ralph_parse_once() {
  ISSUE="${1:-}"
  [[ -n "$ISSUE" ]] || usage
  shift
  BACKEND="${RALPH_BACKEND:-vllm}"
  MODEL="${RALPH_MODEL:-}"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --backend | --model)
        [[ $# -ge 2 && -n "$2" && "$2" != --* ]] || { echo "error: $1 needs a value" >&2; usage; }
        if [[ "$1" == --backend ]]; then BACKEND="$2"; else MODEL="$2"; fi
        shift 2 ;;
      -h|--help) usage ;;
      *) echo "error: unknown arg: $1" >&2; usage ;;
    esac
  done
}

ralph_bad_backend() {
  echo "error: --backend must be one of: anthropic, vllm, llamacpp (got '$BACKEND')" >&2
  exit 1
}

# ralph_mission <issue> <prompt-file> — the full prompt for one iteration:
# mission line, issue body, recent commits, then the loop prompt.
ralph_mission() {
  local issue commits
  issue=$(ralph_gh issue view "$1" --repo "$REPO" \
    --json number,title,body,labels,state \
    --jq '"# Issue #\(.number): \(.title)\nState: \(.state)\nLabels: \(.labels | map(.name) | join(", "))\n\n\(.body)"') \
    || return 1
  commits=$(git log -n 5 --format='%h %ad %s' --date=short) || return 1
  issue="$(printf '%s\n' "$issue" | ralph_strip_hidden)"
  printf 'MISSION: deliver issue #%s of %s. Its project instructions are the CLAUDE.md / AGENTS.md at the repo root, plus its glossary and docs/adr/ when they exist. Do NOT switch to other issues even if you see references to them.\n\n%s\n\nRecent commits:\n%s\n\n%s' \
    "$1" "$REPO" "$issue" "$commits" "$(cat "$2")"
}

# ── Execution contract (pi loop) ────────────────────────────────────────────
# An issue qwen may run carries a stamped plan in its body. This is the one
# format refine (#31) writes and the only one the loop accepts:
#
#   ## Execution plan
#   steps, out of scope, …
#   ```files
#   path/to/file            one planned path per line; " (new)" may follow
#   ```
#   ## Verify
#   ```
#   one shell command per line; every one must exit 0
#   ```
#   ## Hidden checks
#   ```
#   1–3 commands, one per line, each ending in `# AC<n>`; refine no longer
#   writes it; pi-afk.sh gets fresh ones from Opus (ralph_opus_hidden) after
#   a green Verify
#   ```
#   <!-- ralph:plan base=<sha> hash=<sha256> -->
#
# hash: sha256 of the sections (Hidden checks included), headings included,
# with marker lines, blank lines and trailing whitespace dropped (so edits
# elsewhere in the body don't count). base: origin/master when the plan was stamped. plan-stamp.sh
# writes the marker; nothing else should. The loop runs Verify itself and gates
# the diff against the files block — qwen's claim of done is never trusted.
# See docs/harnesses/pi-agent-harness/ralph-on-pi.md.

# ralph_issue_body <issue> — the issue body, CRLF-normalised.
ralph_issue_body() {
  ralph_gh issue view "$1" --repo "$REPO" --json body --jq .body | tr -d '\r'
}

# ralph_issue_comments <issue> <n> — the newest n comments of an issue as
# "## author (date)\n\nbody" blocks, oldest first. Refine caps them: the body
# grows with every run's comments (bot checks, escalations, re-refine notes)
# and grows again if refine's own replies are stored (pi -p sessions).
ralph_issue_comments() {
  local total from
  total="$(ralph_gh issue view "$1" --repo "$REPO" --json comments --jq '.comments | length')" || return 1
  (( total > 0 )) || return 0
  from=$(( total - $2 + 1 )); (( from > 0 )) || from=1
  ralph_gh issue view "$1" --repo "$REPO" --json comments \
    --jq ".comments[$((from - 1)):] | map(\"## \\(.author.login) (\\(.createdAt))\n\\n\\(.body)\") | join(\"\n\n\")"
}

# ralph_verify_cmds <body> — the commands in the first fenced block under
# `## Verify`, one per line; blank lines and `#` comments are dropped.
ralph_verify_cmds() {
  printf '%s\n' "$1" | awk '
    /^## / { in_verify = ($0 ~ /^## Verify[[:space:]]*$/); next }
    in_verify && /^```/ { if (fence) exit; fence = 1; next }
    fence && $0 !~ /^[[:space:]]*(#|$)/ { print }
  '
}

# ralph_hidden_cmds <body> — the commands in the first fenced block under
# `## Hidden checks`, one per line; blank lines and `#` comments are dropped.
ralph_hidden_cmds() {
  printf '%s\n' "$1" | awk '
    /^[[:space:]]*## / { in_hidden = ($0 ~ /^[[:space:]]*## Hidden checks[[:space:]]*$/); next }
    in_hidden && /^```/ { if (fence) exit; fence = 1; next }
    fence && $0 !~ /^[[:space:]]*(#|$)/ { print }
  '
}

# ralph_strip_hidden — stdin→stdout filter: drops the `## Hidden checks`
# section (up to the next `## ` heading or EOF); everything else passes.
ralph_strip_hidden() {
  awk '/^[[:space:]]*## / { skip = ($0 ~ /^[[:space:]]*## Hidden checks[[:space:]]*$/) } !skip'
}

# ralph_plan_files <body> — the paths in the first ```files block of the
# `## Execution plan` section, one per line (a trailing " (new)" is dropped).
ralph_plan_files() {
  printf '%s\n' "$1" | awk '
    /^## / { in_plan = ($0 ~ /^## Execution plan[[:space:]]*$/); next }
    in_plan && !fence && /^```files[[:space:]]*$/ { fence = 1; next }
    fence && /^```/ { exit }
    fence {
      sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, ""); sub(/[[:space:]]+\(new\)$/, "")
      if ($0 != "" && $0 !~ /^#/) print
    }
  '
}

# ralph_plan_hash <body> — the plan hash (see the format above).
ralph_plan_hash() {
  printf '%s\n' "$1" | awk '
    /^## / { keep = ($0 ~ /^## (Execution plan|Verify|Hidden checks)[[:space:]]*$/) }
    keep && $0 !~ /^<!-- ralph:plan / { sub(/[[:space:]]+$/, ""); if ($0 != "") print }
  ' | python3 -c 'import hashlib, sys; print(hashlib.sha256(sys.stdin.buffer.read()).hexdigest())'
}

# ralph_plan_marker <body> — "<base> <hash>" from the marker, empty if none.
ralph_plan_marker() {
  printf '%s\n' "$1" | sed -n 's/^<!-- ralph:plan base=\([0-9a-f]*\) hash=\([0-9a-f]*\) -->[[:space:]]*$/\1 \2/p' | head -n1
}

# ralph_plan_problem <body> [unstamped] — prints why the body is not a
# runnable plan and returns 1; returns 0 silently when it is. With
# "unstamped", the marker is not required (plan-stamp.sh's precheck).
ralph_plan_problem() {
  local marker
  if ! printf '%s\n' "$1" | grep -q '^## Execution plan[[:space:]]*$'; then
    echo "no '## Execution plan' section"; return 1
  fi
  [[ -n "$(ralph_verify_cmds "$1")" ]] || { echo "no command in the '## Verify' block"; return 1; }
  [[ -n "$(ralph_plan_files "$1")" ]] || { echo "no \`\`\`files block in the plan"; return 1; }
  [[ "${2:-}" == unstamped ]] && return 0
  marker="$(ralph_plan_marker "$1")"
  [[ -n "$marker" ]] || { echo "the plan is not stamped (no ralph:plan marker; run plan-stamp.sh)"; return 1; }
  if [[ "${marker#* }" != "$(ralph_plan_hash "$1")" ]]; then
    echo "the plan changed since it was stamped (hash mismatch) — re-refine or re-stamp it"; return 1
  fi
}

# ralph_require_plan <issue> — exits 2 unless the issue carries a stamped,
# unchanged plan; on success sets PLAN_BODY to the body it checked.
# Planned files that changed on origin/<default> since the plan's base sha.
# Fails when the base is not in the local clone.
ralph_plan_stale() {
  local base f files=()
  base="$(ralph_plan_marker "$1")"; base="${base%% *}"
  while IFS= read -r f; do files+=("$f"); done <<EOF
$(ralph_plan_files "$1")
EOF
  git -C "$PROJECT_ROOT" --literal-pathspecs diff --name-only --no-renames \
    "$base" "origin/$DEFAULT_BRANCH" -- "${files[@]}"
}

ralph_require_plan() {
  local problem stale
  PLAN_BODY="$(ralph_issue_body "$1")" || { echo "error: cannot read issue #$1" >&2; exit 2; }
  if ! problem="$(ralph_plan_problem "$PLAN_BODY")"; then
    echo "ralph: issue #$1: $problem — refusing to run qwen." >&2
    exit 2
  fi
  if ! stale="$(ralph_plan_stale "$PLAN_BODY" 2>&1)"; then
    echo "ralph: issue #$1: cannot diff the plan base against origin/$DEFAULT_BRANCH ($stale) — refusing to run qwen; re-refine #$1." >&2
    exit 2
  fi
  if [[ -n "$stale" ]]; then
    printf 'ralph: issue #%s: planned files changed on origin/%s since the plan base:\n%s\nrefusing to run qwen — the plan is stale; re-refine #%s.\n' \
      "$1" "$DEFAULT_BRANCH" "$stale" "$1" >&2
    exit 2
  fi
}

# ralph_require_bot — exits 2 unless as-bot resolves to a bot identity whose
# token logs in as that same account. Without it qwen would commit, push and
# open PRs with the caller's own credentials — on the Mac that is the admin,
# who may bypass the master ruleset.
ralph_require_bot() {
  local user login
  user="$("$RALPH_ROOT/.devcontainer/as-bot.sh" sh -c 'printf %s "${GIT_AUTHOR_NAME:-}"')"
  if [[ -z "$user" ]]; then
    echo "ralph: no bot identity (BOT_GIT_USER/BOT_GH_TOKEN unset, no ~/.config/as-bot.env) — refusing to run qwen with your own credentials; run it in a workbench docked with BOT_* set." >&2
    exit 2
  fi
  login="$(ralph_gh api user --jq .login 2>/dev/null || true)"
  if [[ "$login" != "$user" ]]; then
    echo "ralph: bot token logs in as '${login:-nothing}', not '$user' — refusing to run qwen." >&2
    exit 2
  fi
  if [[ "$(ralph_gh api "repos/$REPO" --jq .permissions.push 2>/dev/null)" != true ]]; then
    echo "ralph: $user has no write access to $REPO — onboard the repo first (ralph-onboard.sh)." >&2
    exit 2
  fi
}

# ralph_verify <body> <ref> <log> — runs the plan's Verify commands in a
# clean, detached worktree at <ref>, so only committed work can turn them
# green. Pass the snapshot taken at the start of the run, not a fresh fetch.
# Writes each command and its output to <log>; returns 1 if any fails.
ralph_verify() {
  local cmds wt cmd rc=0
  cmds="$(ralph_verify_cmds "$1")"
  wt="$(mktemp -d "${TMPDIR:-/tmp}/ralph-verify.XXXXXX")"
  git -C "$PROJECT_ROOT" worktree add -q --detach "$wt" "$2" || { rm -rf "$wt"; return 2; }
  : > "$3"
  while IFS= read -r cmd; do
    printf '$ %s\n' "$cmd" >> "$3"
    if (cd "$wt" && bash -c "$cmd" < /dev/null) >> "$3" 2>&1; then
      printf '[ok]\n' >> "$3"
    else
      printf '[FAILED: exit %s]\n' "$?" >> "$3"
      rc=1
    fi
  done <<EOF
$cmds
EOF
  git -C "$PROJECT_ROOT" worktree remove --force "$wt"
  return "$rc"
}

# ralph_hidden_checks <body> <ref> <log> — runs the plan's hidden checks in a
# clean, detached worktree at <ref>, like ralph_verify. Writes only
# "hidden check for AC<n>: ok|FAILED" lines to <log> — never the command or
# its output, so a red check names the failing criterion, not how to pass it.
# Returns 1 if any check is red; a body without hidden checks returns 0.
ralph_hidden_checks() {
  local cmds wt cmd ac rc=0
  cmds="$(ralph_hidden_cmds "$1")"
  wt="$(mktemp -d "${TMPDIR:-/tmp}/ralph-hidden.XXXXXX")"
  git -C "$PROJECT_ROOT" worktree add -q --detach "$wt" "$2" || { rm -rf "$wt"; return 2; }
  : > "$3"
  while IFS= read -r cmd; do
    [[ -n "$cmd" ]] || continue
    ac="$(printf '%s\n' "${cmd##*#}" | grep -oE 'AC[0-9]+' | tr '\n' ' ' | sed 's/ $//')"
    if (cd "$wt" && bash -c "$cmd" < /dev/null) > /dev/null 2>&1; then
      printf 'hidden check for %s: ok\n' "$ac" >> "$3"
    else
      printf 'hidden check for %s: FAILED\n' "$ac" >> "$3"
      rc=1
    fi
  done <<EOF
$cmds
EOF
  git -C "$PROJECT_ROOT" worktree remove --force "$wt"
  return "$rc"
}

# ralph_opus_hidden <body> <base> <out> <err> — asks Opus for fresh hidden
# checks in a worktree at <base>; the prompt is prompt-hidden.md plus the
# `## Acceptance criteria` section only — no plan steps, no diff. --no-session:
# pi would otherwise store the answer under ~/.pi/agent/sessions, where qwen
# (same user) could read it. pi's stderr goes to <err>. Returns 2 when the
# model call failed (pi non-zero, empty answer, 429/5xx/rate limit/overloaded
# in stderr — an infra error, #175), 1 when the answer holds no valid
# `## Hidden checks` section, 0 when <out> holds one with 1-3 commands each
# ending in `# AC<n>`.
ralph_opus_hidden() {
  local ac wt n cmd rc=0 err="${4:-/dev/null}" re='#[[:space:]]*(AC[0-9]+[[:space:],]*)+$'
  ac="$(printf '%s\n' "$1" | awk '/^## / { keep = ($0 ~ /^## Acceptance criteria[[:space:]]*$/) } keep')"
  wt="$(mktemp -d "${TMPDIR:-/tmp}/ralph-opus-hidden.XXXXXX")"
  git -C "$PROJECT_ROOT" worktree add -q --detach "$wt" "$2" || { rm -rf "$wt"; return 2; }
  # The prompt goes in on stdin, not as an argument: Linux caps a single
  # argument at 128 KiB (MAX_ARG_STRLEN), and a ticket can exceed that.
  # The trailing \n restores the newline $( ) strips off the AC section, so
  # the ticket text arrives whole; pi trims outer whitespace either way.
  (cd "$wt" && printf '%s\n\n%s\n' "$(cat "$RALPH_DIR/prompt-hidden.md")" "$ac" \
    | "$RALPH_ROOT/.devcontainer/as-bot.sh" pi -a -p --no-session --model "${RALPH_REFINE_MODEL:-anthropic/claude-opus-5-5}" --tools read,grep,find,ls) > "$3" 2> "$err" || rc=$?
  git -C "$PROJECT_ROOT" worktree remove --force "$wt"
  ralph_infra_error "$(cat "$3")" "$err" "$rc" && return 2
  # Prose around the section is tolerated, exactly as the review gate takes the
  # last `RALPH-REVIEW:` line wherever it appears: pi's print-mode system prompt
  # pushes an assistant-style reply, and on a contract ticket — whose ACs are
  # long shell commands with nothing to grep — Opus answers with clarifying
  # questions instead of the bare section (#177). One section, wherever it sits.
  [[ "$(grep -cE '^[[:space:]]*## Hidden checks[[:space:]]*$' "$3")" -eq 1 ]] || return 1
  n="$(ralph_hidden_cmds "$(cat "$3")" | wc -l | tr -d ' ')"
  [[ "$n" -ge 1 && "$n" -le 3 ]] || return 1
  while IFS= read -r cmd; do [[ "$cmd" =~ $re ]] || return 1; done <<EOF
$(ralph_hidden_cmds "$(cat "$3")")
EOF
}

# ralph_opus_hint <body> <hidden-file> <hidden-log> <ref> <out> — when the
# hidden checks are red, asks Opus (Opus sandbox, #149) for one hint line per
# failing criterion: `AC<n>: <what is missing>`, so qwen never has to guess
# what a criterion means. Opus gets the failing criteria (their commands and
# the branch diff) and the acceptance criteria — prompt-hint.md forbids the
# how. Writes the usable `AC<n>: ...` lines to <out>, dropping any line that
# quotes a failing check's command verbatim (the criterion line stays). The
# prompt goes in on stdin, not as an argument (MAX_ARG_STRLEN, see
# ralph_review); --no-session: the answer must not land where qwen reads it.
# Returns 1 when pi fails or no usable line survives — the caller falls back
# to criterion-only feedback.
ralph_opus_hint() {
  local ac failing diff reply
  ac="$(printf '%s\n' "$1" | awk '/^## / { keep = ($0 ~ /^## Acceptance criteria[[:space:]]*$/) } keep')"
  # Each FAILED log line followed by its command (both files hold one line
  # per hidden check, in the same order).
  failing="$(paste -d '\n' "$3" <(ralph_hidden_cmds "$(cat "$2")") | grep -A1 'FAILED$' | grep -v '^--$' || true)"
  diff="$(git -C "$PROJECT_ROOT" diff "origin/$DEFAULT_BRANCH...$4")" || return 1
  reply="$(printf '%s\n\n# FAILED HIDDEN CHECKS\n\n%s\n\n# ACCEPTANCE CRITERIA\n\n%s\n\n# DIFF\n\n%s\n' \
    "$(cat "$RALPH_DIR/prompt-hint.md")" "$failing" "$ac" "$diff" \
    | "$RALPH_ROOT/.devcontainer/as-bot.sh" pi -a -p --no-session --model "${RALPH_REFINE_MODEL:-anthropic/claude-opus-5-5}" --no-tools)" || return 1
  # Keep only the `AC<n>: ...` lines, minus any that contain a failing check's
  # command verbatim (the trailing `# AC<n>` tag is not part of the command).
  printf '%s\n' "$reply" | grep -E '^AC[0-9]+: .+' \
    | grep -vF -f <(grep -v 'FAILED$' <<<"$failing" | sed -E 's/[[:space:]]*#[[:space:]]*(AC[0-9]+[[:space:],]*)+$//') \
    > "$5" || true
  [[ -s "$5" ]]
}

# ralph_review <issue> <ref> <verify-log> <out> — Opus reviews the branch
# before any PR: read-only pi (read,grep,find,ls — no edit, write, bash) in a
# clean, detached worktree at <ref>. The prompt is prompt-review.md (the
# code-review skill pasted in, #167) plus the ticket, the Verify log, the diff
# against origin/<default> and the verdict format instruction — nothing else.
# The reply goes to <out>; returns 2 when pi fails.
ralph_review() {
  local ticket diff wt rc=0
  ticket="$(ralph_issue_body "$1")" || return 2
  diff="$(git -C "$PROJECT_ROOT" diff "origin/$DEFAULT_BRANCH...$2")" || return 2
  wt="$(mktemp -d "${TMPDIR:-/tmp}/ralph-review.XXXXXX")"
  git -C "$PROJECT_ROOT" worktree add -q --detach "$wt" "$2" || { rm -rf "$wt"; return 2; }
  # The prompt goes in on stdin, not as an argument: a large diff can exceed
  # the 128 KiB single-argument limit (MAX_ARG_STRLEN).
  (cd "$wt" && printf '%s\n\n# TICKET\n\n%s\n\n# VERIFY LOG\n\n%s\n\n# DIFF\n\n%s\n\n# VERDICT\n\nEnd with one line per acceptance criterion, `AC<n>: pass|fail — <evidence>`, then a final line `RALPH-REVIEW: pass` or `RALPH-REVIEW: fail`.\n' \
      "$(cat "$RALPH_DIR/prompt-review.md")" "$ticket" "$(cat "$3")" "$diff" \
    | "$RALPH_ROOT/.devcontainer/as-bot.sh" pi -a -p --model "${RALPH_REVIEW_MODEL:-anthropic/claude-opus-5-5}" --tools read,grep,find,ls) > "$4" || rc=2
  git -C "$PROJECT_ROOT" worktree remove --force "$wt"
  return "$rc"
}

# ralph_review_verdict <file> — prints pass or fail from the last
# RALPH-REVIEW: line in <file>; prints error and returns 2 when there is none.
# Markdown emphasis (* _ `) and case around the line and the word are ignored.
ralph_review_verdict() {
  local v
  v="$(sed -E 's/[*_`]//g; s/^[[:space:]]+//' "$1" 2>/dev/null | grep -i '^RALPH-REVIEW:' | tail -n1 \
    | sed -E 's/^[^:]*:[[:space:]]*//; s/[[:space:].]+$//' | tr '[:upper:]' '[:lower:]')"
  case "$v" in
    pass | fail) echo "$v" ;;
    *) echo error; return 2 ;;
  esac
}

# ralph_self_review <issue> <ref> <model> <out> — the pre-judge self-review
# (#166): the implementer's own model (RALPH_MODEL, qwen) reviews its branch
# in a fresh pi call (--no-session, so it inherits none of the implementer's
# reasoning) before Verify runs. Read-only pi (read, grep, find, ls — no
# edit, write, bash) in a clean, detached worktree at <ref>. The prompt is
# prompt-review.md (the code-review skill pasted in, #167) plus the ticket
# and the diff against origin/<default> — no Verify log, nothing else. The
# reply goes to <out> (pi's stderr to <out>.err). Returns 0 when the last
# RALPH-SELF-REVIEW: line reads clean, 1 findings, 2 when pi failed or the
# answer holds no verdict line — a pre-filter, never fatal.
ralph_self_review() {
  local ticket diff wt rc=0 v
  ticket="$(ralph_issue_body "$1" | ralph_strip_hidden)" || return 2
  diff="$(git -C "$PROJECT_ROOT" diff "origin/$DEFAULT_BRANCH...$2")" || return 2
  wt="$(mktemp -d "${TMPDIR:-/tmp}/ralph-self-review.XXXXXX")"
  git -C "$PROJECT_ROOT" worktree add -q --detach "$wt" "$2" || { rm -rf "$wt"; return 2; }
  # The prompt goes in on stdin, not as an argument: a large diff can exceed
  # the 128 KiB single-argument limit (MAX_ARG_STRLEN).
  (cd "$wt" && printf '%s\n\n# TICKET\n\n%s\n\n# DIFF\n\n%s\n\n# VERDICT\n\nList every finding (file, line, what is wrong). End with a final line `RALPH-SELF-REVIEW: clean` when nothing must change, or `RALPH-SELF-REVIEW: findings` when something must.\n' \
      "$(cat "$RALPH_DIR/prompt-review.md")" "$ticket" "$diff" \
    | "$RALPH_ROOT/.devcontainer/as-bot.sh" pi -a -p --no-session --model "$3" --tools read,grep,find,ls) > "$4" 2> "$4.err" || rc=2
  git -C "$PROJECT_ROOT" worktree remove --force "$wt"
  [[ $rc -eq 0 ]] || return 2
  v="$(sed -E 's/[*_`]//g; s/^[[:space:]]+//' "$4" 2>/dev/null | grep -i '^RALPH-SELF-REVIEW:' | tail -n1 \
    | sed -E 's/^[^:]*:[[:space:]]*//; s/[[:space:].]+$//' | tr '[:upper:]' '[:lower:]')"
  case "$v" in
    clean) return 0 ;;
    findings) return 1 ;;
    *) return 2 ;;
  esac
}

# ralph_scope_gate <body> <ref> <log> — fails unless every file the branch
# changed since its merge-base with origin/<default branch> is in the plan's files
# block. That includes the scripts a Verify command calls: editing one the
# plan does not list fails here. Appends its verdict to <log>.
ralph_scope_gate() {
  local planned changed extra
  planned="$(ralph_plan_files "$1")"
  changed="$(git -C "$PROJECT_ROOT" diff --name-only --no-renames "origin/$DEFAULT_BRANCH...$2")"
  extra="$(printf '%s\n' "$changed" | grep -vxF -e "" -f <(printf '%s\n' "$planned") || true)"
  printf '$ scope gate: files changed vs origin/%s must all be in the plan\n' "$DEFAULT_BRANCH" >> "$3"
  if [[ -z "$extra" ]]; then
    printf '[ok]\n' >> "$3"
    return 0
  fi
  printf 'not in the plan (revert these):\n%s\n[FAILED]\n' "$extra" >> "$3"
  return 1
}

# ralph_red_green <body> <ref> <log> — red → green gate for new planned
# tests: a test that passes on base + the test alone proves nothing. For
# every planned test file (files-block entry marked " (new)" whose path
# looks like a test), build a detached worktree at the merge-base of
# origin/<default> and <ref>, copy the test in, and run every Verify
# command that names it; at least one must fail there. Green at the head
# stays ralph_verify's job — this gate only checks red. Appends its verdict
# to <log>; returns 1 when a planned test proves nothing (or no Verify
# command names it).
ralph_red_green() {
  local tests base cmds wt t cmd hit red rc
  tests="$(printf '%s\n' "$1" | awk '
    /^## / { in_plan = ($0 ~ /^## Execution plan[[:space:]]*$/); next }
    in_plan && !fence && /^```files[[:space:]]*$/ { fence = 1; next }
    fence && /^```/ { exit }
    fence {
      sub(/^[[:space:]]+/, ""); sub(/[[:space:]]+$/, "")
      if ($0 ~ /[[:space:]]\(new\)$/) { sub(/[[:space:]]+\(new\)$/, ""); if ($0 != "" && $0 !~ /^#/) print }
    }
  ' | grep -E '(^|/)(tests?|spec)/|(^|/)test[-_][^/]*$|_test\.[^/]*$|\.(test|spec)\.[^/]*$' || true)"
  if [[ -z "$tests" ]]; then
    printf 'red-green gate: no new test file planned — skipped\n' >> "$3"
    return 0
  fi
  base="$(git -C "$PROJECT_ROOT" merge-base "origin/$DEFAULT_BRANCH" "$2")" || return 2
  cmds="$(ralph_verify_cmds "$1")"
  rc=0
  while IFS= read -r t; do
    [[ -n "$t" ]] || continue
    printf '$ red-green gate: %s must fail on base + test alone\n' "$t" >> "$3"
    wt="$(mktemp -d "${TMPDIR:-/tmp}/ralph-red-green.XXXXXX")"
    git -C "$PROJECT_ROOT" worktree add -q --detach "$wt" "$base" || { rm -rf "$wt"; return 2; }
    if ! git -C "$wt" checkout -q "$2" -- "$t"; then
      git -C "$PROJECT_ROOT" worktree remove --force "$wt"
      return 2
    fi
    hit=0; red=0
    while IFS= read -r cmd; do
      [[ -n "$cmd" ]] || continue
      [[ "$cmd" == *"$t"* ]] || continue
      hit=1
      printf '$ %s\n' "$cmd" >> "$3"
      if (cd "$wt" && bash -c "$cmd" < /dev/null) >> "$3" 2>&1; then
        printf '[ok]\n' >> "$3"
      else
        printf '[red: exit %s]\n' "$?" >> "$3"
        red=1
      fi
    done <<EOF
$cmds
EOF
    git -C "$PROJECT_ROOT" worktree remove --force "$wt"
    if [[ $hit -eq 0 ]]; then
      printf 'red-green gate: no Verify command names %s\n[FAILED]\n' "$t" >> "$3"
      rc=1
    elif [[ $red -eq 0 ]]; then
      printf 'red-green gate: %s passes without the implementation (base + test alone) — the test proves nothing\n[FAILED]\n' "$t" >> "$3"
      rc=1
    else
      printf '[ok]\n' >> "$3"
    fi
  done <<EOF
$tests
EOF
  return "$rc"
}

# ralph_afk <iteration-script> <issue> [max-iters] [flags...] — runs the
# iteration script until the issue is CLOSED or max-iters (default 10) is hit.
ralph_afk() {
  local once="$1"; shift
  local issue="${1:-}"
  if [[ -z "$issue" ]]; then
    cat >&2 <<EOF
Usage: $0 <issue-number> [max-iters] [--backend NAME] [--model NAME]

  max-iters  default: 10
  --backend  one of: anthropic | vllm | llamacpp (forwarded to $once)
  --model    model name for the chosen backend (forwarded to $once)
EOF
    exit 1
  fi
  shift
  local max=10 i state
  if [[ $# -gt 0 && "$1" =~ ^[0-9]+$ ]]; then
    max="$1"
    shift
  fi
  for ((i = 1; i <= max; i++)); do
    state=$(ralph_gh issue view "$issue" --repo "$REPO" --json state --jq '.state' 2>/dev/null || echo UNKNOWN)
    if [[ "$state" == "CLOSED" ]]; then
      echo "Issue #$issue is CLOSED — done in $((i - 1)) iters."
      exit 0
    fi
    echo "=== iter $i/$max on #$issue (state=$state) ==="
    "$RALPH_DIR/$once" "$issue" "$@"
    echo "=== iter $i complete ==="
  done
  echo "Hit MAX=$max iters on #$issue without closing. Inspect and resume manually."
  exit 1
}

# ralph_model_reachable <provider> — 0 when the provider's <baseUrl>/models
# answers, 1 otherwise.
ralph_model_reachable() {
  local cfg url key
  cfg="${PI_CODING_AGENT_DIR:-$HOME/.pi/agent}/models.json"
  url="$(jq -r --arg p "$1" '.providers[$p].baseUrl // empty' "$cfg" 2>/dev/null)"
  [[ -n "$url" ]] || return 1
  key="$(jq -r --arg p "$1" '.providers[$p].apiKey // empty' "$cfg" 2>/dev/null)"
  curl -sf -m 15 -o /dev/null -H "Authorization: Bearer $key" "${url%/}/models"
}

# ralph_conn_error <file> — 0 when pi's stderr in <file> shows the model was
# unreachable.
ralph_conn_error() {
  grep -qE 'Connection error|ECONNREFUSED|ENOTFOUND|ETIMEDOUT|EAI_AGAIN|fetch failed' "$1" 2>/dev/null
}

# ralph_infra_error <stdout> <stderr-file> <pi-exit-code> — 0 when a pi call
# that gave no verdict line failed as a model call (rate limit, overload,
# server error, pi non-zero, no output), not as an answer about the work.
ralph_infra_error() {
  [[ "$3" -ne 0 ]] && return 0
  [[ -n "${1//[[:space:]]/}" ]] || return 0
  grep -qiE '(^|[^0-9])(429|5[0-9][0-9])([^0-9]|$)|rate.?limit|overloaded' "$2" 2>/dev/null && return 0
  printf '%s\n' "$1" | grep -qE '^[[:space:]]*[45][0-9][0-9][[:space:]]+\{"type":[[:space:]]*"error"' && return 0
  return 1
}

# ralph_link_split <parent> <child>... — link refine's split children as /to-tickets does (docs/agents/issue-tracker.md):
# each child becomes a sub-issue of <parent>; its `Blocked by: #a, #b` line becomes native blocked_by edges; every child also inherits <parent>'s open blockers.
ralph_link_split() {
  local parent="$1" c b own inherited blockers
  shift
  inherited="$(ralph_gh api "repos/$REPO/issues/$parent/dependencies/blocked_by" --jq '.[] | select(.state == "open") | .number')"
  for c in "$@"; do
    ralph_gh api --method POST "repos/$REPO/issues/$parent/sub_issues" \
      -F sub_issue_id="$(ralph_gh api "repos/$REPO/issues/$c" --jq .id)" >/dev/null
    # The fallback line is `Blocked by: #a, #b` (docs/agents/issue-tracker.md);
    # accept the obvious variants too: no colon, `Blocked-by`, case, indent.
    own="$(ralph_issue_body "$c" | grep -i -m1 -E '^[[:space:]]*blocked[ -]by:?[[:space:]]' | grep -oE '[0-9]+' || true)"
    # The child's own blockers plus the parent's open ones, deduplicated.
    blockers="$(printf '%s\n' $own $inherited | awk '!seen[$0]++ && NF')"
    for b in $blockers; do
      ralph_gh api --method POST "repos/$REPO/issues/$c/dependencies/blocked_by" \
        -F issue_id="$(ralph_gh api "repos/$REPO/issues/$b" --jq .id)" >/dev/null
    done
  done
}

