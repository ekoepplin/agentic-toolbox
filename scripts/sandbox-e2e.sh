#!/usr/bin/env bash
# sandbox-e2e — the runtime gate for the sandbox ralph runs in (issue #80).
#
# Creates a throwaway Docker Sandboxes (sbx) microVM from the built-in `shell`
# workload plus the ralph toolchain mixin (sandbox/ralph/), with no Mac folder
# mounted, runs the probes inside it, and removes it again. Exits 0 only if
# every probe passes; each failing probe names itself.
#
# Mac-only: needs sbx (installed and logged in, `sbx policy init` done, the
# bot's token stored as the global sbx secret `github`, the HP-ZGX tunnel up
# on localhost:8000, the Anthropic subscription bound once: see
# sandbox/ralph/ralph.yaml) and
# Docker with buildx. sbx builds local kits with the host's buildx, and
# colima's default `docker` driver cannot export OCI images, so the script
# uses (and creates once) a docker-container builder named sbx-kits via
# BUILDX_BUILDER. The default builder stays untouched.
#
# Portable to macOS's stock bash 3.2.
#
# The probe bodies run inside the sandbox, so their single quotes are intended.
# shellcheck disable=SC2016
set -euo pipefail

cd "$(dirname "$0")/.."

KIT=./sandbox/ralph
NAME="sandbox-e2e-$$"
BUILDER=sbx-kits

command -v sbx >/dev/null || { echo "sandbox-e2e: sbx not found (brew install docker/tap/sbx)" >&2; exit 2; }

# Pinned versions the sandbox must carry: the mixin's defaults (kept equal to
# the base image's pins by scripts/check.sh) and the uv image tag.
pin() { sed -n "/^  $1:/,/default:/s/^ *default: *\"\(.*\)\"/\1/p" "$KIT/ralph.yaml"; }
CLAUDE_PIN="$(pin claude)"
PI_PIN="$(pin pi)"
UV_PIN="$(sed -n 's|^FROM ghcr.io/astral-sh/uv:\([^ ]*\) AS uv$|\1|p' "$KIT/ralph.dockerfile")"
BOT="$(pin botUser)"
TARGET=ekoepplin/agentic-toolbox
OPUS="${SANDBOX_E2E_OPUS:-claude-opus-5-5}"
[[ -n "$CLAUDE_PIN" && -n "$PI_PIN" && -n "$UV_PIN" && -n "$BOT" ]] \
  || { echo "sandbox-e2e: cannot read the pins from $KIT" >&2; exit 2; }

docker buildx inspect "$BUILDER" >/dev/null 2>&1 \
  || docker buildx create --name "$BUILDER" --driver docker-container >/dev/null
export BUILDX_BUILDER="$BUILDER"

cleanup() { sbx rm -f "$NAME" "$NAME-build" >/dev/null 2>&1 || true; }
trap cleanup EXIT

echo "== sandbox-e2e: creating $NAME (shell + $KIT, no workspace) =="
sbx create --no-input --name "$NAME" shell --kit "$KIT" >/dev/null

fail=0
# probe <label> <bash run inside the sandbox> — in $SB, default $NAME
probe() {
  local out
  if out="$(sbx exec "${SB:-$NAME}" bash -c "$2" 2>&1)"; then
    printf 'ok    %s\n' "$1"
  else
    printf 'FAIL  %s\n' "$1"
    [[ -n "$out" ]] && printf '%s\n' "$out" | sed 's/^/      /'
    fail=1
  fi
}

# probe_model <label> <pi args...> — a model probe: pi's stdout is the answer,
# its stderr goes to a file in the sandbox and is shown under the FAIL line
# when the model answers nothing (#122).
probe_model() {
  local label="$1"; shift
  local err="/tmp/e2e-${3:-model}.err" answer rc=0
  answer="$(sbx exec "${SB:-$NAME}" bash -c "
    timeout 120 $* --no-tools --no-session 'Answer with exactly one word: ready' 2>$err")" || rc=$?
  local last
  last="$(printf '%s\n' "$answer" | tail -n1)"
  if [[ "$rc" -eq 0 ]] && grep -Eqi '^ready[.!]?$' <<<"$last"; then
    printf 'ok    %s\n' "$label"
    return
  fi
  printf 'FAIL  %s\n' "$label"
  if [[ -n "$last" ]]; then
    printf '%s\n' "$last" | sed 's/^/      /'
  else
    printf '      answered nothing (exit %s)\n' "$rc"
  fi
  sbx exec "${SB:-$NAME}" bash -c "test -s $err && grep -v -e UNDICI -e trace-warnings $err | tail -n 15" 2>/dev/null \
    | sed 's/^/      pi stderr: /' || true
  fail=1
}

# Boundary
probe "no host folder mounted" '
  test ! -e /Users || { echo "/Users is visible"; exit 1; }
  m="$(awk '\''$3 == "virtiofs" && $2 != "/etc/resolv.conf" { print $2 }'\'' /proc/mounts)"
  test -z "$m" || { echo "host mounts: $m"; exit 1; }'

host_id="$(docker info -f '{{.ID}}' 2>/dev/null || true)"
probe "host Docker daemon not reachable" "
  id=\"\$(docker info -f '{{.ID}}')\" || { echo 'no Docker daemon in the sandbox'; exit 1; }
  test -z '$host_id' || test \"\$id\" != '$host_id' || { echo 'sandbox talks to the host daemon'; exit 1; }"

probe "non-allowed destination blocked" '
  code="$(curl -s -o /dev/null -w "%{http_code}" --max-time 10 https://example.com || true)"
  case "$code" in 2??|3??) echo "example.com answered $code"; exit 1;; esac'

probe "Mac ports other than the HP-ZGX tunnel blocked" '
  code="$(curl -s -o /dev/null -w "%{http_code}" --max-time 5 http://host.docker.internal:8001/ || true)"
  case "$code" in 2??|3??) echo "host.docker.internal:8001 answered $code"; exit 1;; esac'

# Toolchain
probe "claude $CLAUDE_PIN" "claude --version | grep -q '^$CLAUDE_PIN '"
probe "pi $PI_PIN" "test \"\$(pi --version 2>/dev/null)\" = '$PI_PIN'"
probe "uv $UV_PIN" "uv --version | grep -q '^uv $UV_PIN '"
probe "node 22" 'node --version | grep -q "^v22\."'
probe "git and gh" 'git --version && gh --version'
probe "bash 4+ and GNU userland" '
  test "${BASH_VERSINFO[0]}" -ge 4 && sed --version | grep -q "GNU sed" && grep -V | grep -q "GNU grep"'

# Own Docker Engine
probe "inner Docker builds and runs an image" '
  d="$(mktemp -d)" && cd "$d" &&
  printf "FROM busybox\nRUN echo built > /ok\nCMD [\"cat\", \"/ok\"]\n" > Dockerfile &&
  docker build -q -t sandbox-e2e-tiny . >/dev/null &&
  test "$(docker run --rm sandbox-e2e-tiny)" = built'

# Qwen on the HP-ZGX (#82), through the tunnel on the Mac. A dead tunnel
# fails fast with a pointer instead of hanging pi.
probe "pi lists the HP-ZGX providers" 'pi --list-models 2>/dev/null | grep -Eq "^vllm-hpzgx +qwen "'
probe "HP-ZGX tunnel serves qwen" '
  code="$(curl -s -o /tmp/models -w "%{http_code}" --max-time 5 http://host.docker.internal:8000/v1/models || true)"
  test "$code" = 200 || { echo "host.docker.internal:8000 gave HTTP ${code:-none}: is the HP-ZGX tunnel up on the Mac?"; exit 1; }
  grep -q "\"id\":\"qwen\"" /tmp/models || { echo "the tunnel serves no qwen model: $(cat /tmp/models)"; exit 1; }'
probe_model "Qwen answers through the HP-ZGX tunnel" pi -p --model vllm-hpzgx/qwen qwen
# Opus on the owner's claude.ai subscription (#83), through pi. The real
# OAuth tokens stay on the Mac; pi's auth.json holds only the proxy's
# sentinels.
probe "pi's Anthropic login holds only proxy sentinels" '
  f=~/.pi/agent/auth.json
  test -f "$f" || { echo "no $f: bind the subscription once (sbx create interactively, then /login anthropic in pi)"; exit 1; }
  grep -q "\"access\": *\"sk-ant-oat01-proxy-managed\"" "$f" || { echo "$f has no sentinel access token"; exit 1; }
  re="sk-ant-(oat|ort|api)[0-9]{2}-[A-Za-z0-9_-]{30,}"
  ! printenv | grep -Eq "$re" || { echo "an Anthropic token is in the environment"; exit 1; }
  t="$(sudo grep -rElI "$re" /home /etc /tmp /usr/local/etc /root 2>/dev/null | head -3)"
  test -z "$t" || { echo "Anthropic token in: $t"; exit 1; }'
probe_model "Opus answers through pi ($OPUS)" pi -p --model anthropic/$OPUS opus

# Bot identity (#81): the VM holds only the sbx proxy's placeholder; the host
# proxy injects the real token for gh and for git over HTTPS.
probe "no real GitHub token in the sandbox" '
  re="ghp_[A-Za-z0-9]{20,}|github_pat_[A-Za-z0-9_]{20,}"
  ! printenv | grep -Eq "$re" || { echo "a GitHub token is in the environment"; exit 1; }
  f="$(sudo grep -rElI "$re" /home /etc /tmp /usr/local/etc /root 2>/dev/null | head -3)"
  test -z "$f" || { echo "GitHub token in: $f"; exit 1; }'
probe "gh logs in as $BOT" "test \"\$(gh api user --jq .login)\" = '$BOT'"

# The loop's own bot check, then a real push of a scratch commit through
# as-bot (a dry-run proves nothing: the proxy authenticates any github.com
# request), its author checked on GitHub, and the scratch branch deleted.
probe "ralph bot check passes against $TARGET" "
  git clone -q --depth 1 https://github.com/$TARGET.git /tmp/target && cd /tmp/target &&
  source agentic-workflow/ralph/lib.sh && ralph_target && ralph_require_bot"
probe "as-bot pushes a commit authored by $BOT" "
  cd /tmp/target && b=sandbox-e2e-scratch-$$ &&
  .devcontainer/as-bot.sh git commit -q --allow-empty -m 'sandbox-e2e scratch commit (deleted again)' &&
  .devcontainer/as-bot.sh git push -q origin HEAD:refs/heads/\$b 2>/dev/null &&
  login=\"\$(gh api repos/$TARGET/commits/\$b --jq .author.login)\";
  .devcontainer/as-bot.sh git push -q origin --delete \$b 2>/dev/null;
  test \"\$login\" = '$BOT' || { echo \"commit author on GitHub: \${login:-none}\"; exit 1; }"

# A run outlives its client (long-running capability): a detached process
# started in one session is still alive after sbx's 30 s auto-stop grace.
probe "sandbox outlives its last client" '
  setsid nohup sleep 600 > /dev/null 2>&1 < /dev/null &
  echo $! > /tmp/e2e-detached.pid'
echo "      (waiting 40 s with no client attached)"
sleep 40
probe "detached process survived the disconnect" '
  kill -0 "$(cat /tmp/e2e-detached.pid)" || { echo "the detached process is gone: the sandbox auto-stopped"; exit 1; }'

# The build sandbox (#149): qwen runs there and must not reach Anthropic,
# because the sbx proxy injects the owner's login into any request to it.
# Created like sandbox.sh creates it: same mixin, plus sandbox/build-deny-hosts.
deny_flags=()
while IFS= read -r h; do
  [[ -z "$h" || "$h" == \#* ]] || deny_flags+=(--deny-network "$h")
done < sandbox/build-deny-hosts
echo "== sandbox-e2e: creating $NAME-build (same, plus the build deny list) =="
sbx create --no-input --name "$NAME-build" shell --kit "$KIT" "${deny_flags[@]}" >/dev/null
SB="$NAME-build"
probe "build sandbox: every Anthropic host blocked" '
  for h in api.anthropic.com mcp-proxy.anthropic.com statsig.anthropic.com claude.ai downloads.claude.ai claude.com platform.claude.com bridge.claudeusercontent.com; do
    curl -s -m 10 "https://$h/" | grep -q "^Blocked by" || { echo "$h is reachable"; exit 1; }
  done'
probe "build sandbox: pi cannot reach Opus" "
  ! timeout 60 pi -p --model anthropic/$OPUS --no-tools --no-session 'Answer with exactly one word: ready' > /tmp/out 2>&1 || { echo \"pi answered: \$(tail -n1 /tmp/out)\"; exit 1; }
  grep -q 'Blocked by' /tmp/out || { echo \"pi failed, but not on the block: \$(tail -n3 /tmp/out)\"; exit 1; }"
probe_model "build sandbox: Qwen answers" pi -p --model vllm-hpzgx/qwen qwen-build
probe "build sandbox: gh logs in as $BOT" "test \"\$(gh api user --jq .login)\" = '$BOT'"
SB=""

if [[ "$fail" -ne 0 ]]; then
  echo "== sandbox-e2e: FAILED ==" >&2
  exit 1
fi
echo "== sandbox-e2e: all probes passed =="
