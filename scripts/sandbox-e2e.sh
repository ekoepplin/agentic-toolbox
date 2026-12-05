#!/usr/bin/env bash
# sandbox-e2e — the runtime gate for the sandbox ralph runs in (issue #80).
#
# Creates a throwaway Docker Sandboxes (sbx) microVM from the built-in `shell`
# workload plus the ralph toolchain mixin (sandbox/ralph/), with no Mac folder
# mounted, runs the probes inside it, and removes it again. Exits 0 only if
# every probe passes; each failing probe names itself.
#
# Mac-only: needs sbx (installed and logged in, `sbx policy init` done) and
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
[[ -n "$CLAUDE_PIN" && -n "$PI_PIN" && -n "$UV_PIN" ]] \
  || { echo "sandbox-e2e: cannot read the pins from $KIT" >&2; exit 2; }

docker buildx inspect "$BUILDER" >/dev/null 2>&1 \
  || docker buildx create --name "$BUILDER" --driver docker-container >/dev/null
export BUILDX_BUILDER="$BUILDER"

cleanup() { sbx rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT

echo "== sandbox-e2e: creating $NAME (shell + $KIT, no workspace) =="
sbx create --no-input --name "$NAME" shell --kit "$KIT" >/dev/null

fail=0
# probe <label> <bash run inside the sandbox>
probe() {
  local out
  if out="$(sbx exec "$NAME" bash -c "$2" 2>&1)"; then
    printf 'ok    %s\n' "$1"
  else
    printf 'FAIL  %s\n' "$1"
    [[ -n "$out" ]] && printf '%s\n' "$out" | sed 's/^/      /'
    fail=1
  fi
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

if [[ "$fail" -ne 0 ]]; then
  echo "== sandbox-e2e: FAILED ==" >&2
  exit 1
fi
echo "== sandbox-e2e: all probes passed =="
