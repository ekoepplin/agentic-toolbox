#!/usr/bin/env bash
# The scaffolder (issue #11): dock a host project in one command.
#
# Turns a fresh git repo on the Mac into a docked host project by generating
# the host's three-file tree — and touching nothing else in it:
#
#   compose.yaml                     the host's workbench stack: a workbench
#                                    service on the base image, the host repo
#                                    mounted as the workspace at its mirrored
#                                    Mac path, the base docked at its mirrored
#                                    Mac path, the host-specific SSH port
#                                    publish, and the standard mounts
#   .env                             the committed env file with the picked
#                                    defaults (BASE_PATH, SSH_PORT); the
#                                    compose stack interpolates both
#   .devcontainer/devcontainer.json  the thin devcontainer wrapper
#
# It picks the next free SSH port — one no other workbench owns, running or
# not (see "Next free SSH port" below) — and ensures the base image exists,
# building it if missing (via the Makefile, the canonical builder).
#
#   usage: scripts/dock-host.sh [host-repo-path]     (default: current dir)
#            or:  make dock HOST=<path-to-host-repo>
#
# Refuses to run when any of the three files already exists — re-docking is
# an explicit act: delete the files, then re-run.
set -euo pipefail

SCRIPTS_DIR="$(cd "$(dirname "$0")" && pwd)"
BASE_DIR="$(cd "$SCRIPTS_DIR/.." && pwd)"

# Canonical base image tag — must stay the Makefile's BASE_IMAGE. The
# workbench compose stack (#9) and the scaffolder (#11) reference exactly
# this name — do not rename without updating both.
BASE_IMAGE="agentic-toolbox-base:latest"

# The docked base's mirrored Mac path: the base's own Mac path, identical in
# every host's workbench.
BASE_PATH="$BASE_DIR"

die() { echo "dock-host: $*" >&2; exit 1; }

HOST_DIR="${1:-.}"
[ -d "$HOST_DIR" ] || die "no such directory: $HOST_DIR"
git -C "$HOST_DIR" rev-parse --git-dir >/dev/null 2>&1 \
  || die "not a git repo: $HOST_DIR — the scaffolder docks fresh git repos"
# Canonicalise: a subdirectory of a repo docks the repo root.
HOST_DIR="$(git -C "$HOST_DIR" rev-parse --show-toplevel)"
HOST_NAME="$(basename "$HOST_DIR")"

command -v docker >/dev/null 2>&1 || die "docker CLI not found on PATH"
docker info >/dev/null 2>&1 || die "docker daemon not reachable — start Docker/colima first"

# ── Already docked? Refuse (never overwrite a host's own files) ────────────
existing=""
for f in compose.yaml .env .devcontainer/devcontainer.json; do
  if [ -e "$HOST_DIR/$f" ]; then
    existing="${existing}  ${f}"$'\n'
  fi
done
if [ -n "$existing" ]; then
  {
    echo "dock-host: $HOST_DIR is already docked — found:"
    printf '%s' "$existing"
    echo "dock-host: re-docking is an explicit act: delete those files (git rm if committed), then re-run."
  } >&2
  exit 1
fi

# ── Next free SSH port ──────────────────────────────────────────────────────
# A host takes the first free port at or above 2224. A port is taken when it
# is owned by any workbench, whether or not that workbench is running now —
# a stopped one gets its port back on its next `docker compose up`:
#   - the base's own workbench (the port published in its compose.yaml);
#   - another docked host's committed .env (SSH_PORT=). Hosts are found as
#     siblings of the base's Mac path and through the compose working_dir
#     label of every container, running or stopped;
#   - any container, running or stopped, that binds it;
#   - anything listening on it on the Mac.
# A false "taken" only costs a slightly higher port.
claimed_ports() {
  # The base's own workbench: "<host>:<port>:2222" in its compose.yaml.
  grep -oE ':[0-9]+:2222"' "$BASE_DIR/compose.yaml" 2>/dev/null \
    | grep -oE '^:[0-9]+' | tr -d ':' || true

  local ids
  ids="$(docker ps -aq)"
  if [ -n "$ids" ]; then
    # Configured bindings, so stopped containers count too (`docker ps`
    # only lists the ports of running ones).
    # shellcheck disable=SC2086
    docker inspect --format \
      '{{range $p, $b := .HostConfig.PortBindings}}{{range $b}}{{.HostPort}} {{end}}{{end}}' \
      $ids 2>/dev/null | tr ' ' '\n' | grep -E '^[0-9]+$' || true
  fi

  # Docked hosts' committed .env files (never the host being docked).
  {
    for env in "$(dirname "$BASE_DIR")"/*/.env; do printf '%s\n' "$env"; done
    if [ -n "$ids" ]; then
      # shellcheck disable=SC2086
      docker inspect --format '{{index .Config.Labels "com.docker.compose.project.working_dir"}}' \
        $ids 2>/dev/null | grep -v '^$' | sed 's|$|/.env|' || true
    fi
  } | sort -u | while IFS= read -r env; do
    [ -f "$env" ] || continue
    [ "$(cd "$(dirname "$env")" && pwd -P)" = "$(cd "$HOST_DIR" && pwd -P)" ] && continue
    sed -n 's/^SSH_PORT=\([0-9][0-9]*\).*/\1/p' "$env"
  done
}

CLAIMED="$(claimed_ports | sort -un)"

port_taken() {
  local p="$1"
  if printf '%s\n' "$CLAIMED" | grep -qx "$p"; then return 0; fi
  if lsof -nP -iTCP:"$p" -sTCP:LISTEN >/dev/null 2>&1; then return 0; fi
  return 1
}

SSH_PORT=2224
while port_taken "$SSH_PORT"; do
  SSH_PORT=$((SSH_PORT + 1))
done
echo "dock-host: free SSH port: $SSH_PORT"

# ── Base image (build if missing — the Makefile is the canonical builder) ──
if docker image inspect "$BASE_IMAGE" >/dev/null 2>&1; then
  echo "dock-host: base image $BASE_IMAGE present"
else
  echo "dock-host: base image $BASE_IMAGE missing — building (make image)..."
  make -C "$BASE_DIR" image
fi

# ── The three-file tree ─────────────────────────────────────────────────────
mkdir -p "$HOST_DIR/.devcontainer"

# compose.yaml — the host's workbench stack (mirrors the base's own stack in
# the base repo; BASE_PATH and SSH_PORT interpolate from the committed .env).
cat > "$HOST_DIR/compose.yaml" <<EOF
# $HOST_NAME's workbench — docked by the agentic-toolbox base (issue #11).
# Generated by the scaffolder (scripts/dock-host.sh); re-docking refuses
# instead of overwriting, so hand edits are safe.
#
#   docker compose up -d    # start the workbench (the dock step wires every
#                           # harness adapter on each start — issue #10)
#   ssh -p $SSH_PORT node@localhost
#
# BASE_PATH and SSH_PORT come from the committed .env next to this file.

services:
  workbench:
    image: $BASE_IMAGE

    # The host repo lives at the container's working directory — its
    # mirrored Mac path.
    working_dir: $HOST_DIR

    volumes:
      # The host repo, as the workspace, at its mirrored Mac path.
      - $HOST_DIR:$HOST_DIR
      # Docked base, at its mirrored Mac path.
      - \${BASE_PATH}:\${BASE_PATH}
      # Host Claude config (settings, sessions, memory).
      - \${HOME}/.claude:/home/node/.claude
      # Staged read-only; the dock step seeds /home/node/.claude.json from it
      # (avoids racing with the Mac's Claude Code).
      - \${HOME}/.claude.json:/tmp/claude.json.host:ro
      # Staged read-only; the dock step mirrors its providers into the
      # container's pi config (loopback → host.docker.internal).
      - \${HOME}/.pi/agent/models.json:/tmp/pi-models.json.host:ro
      # Staged SSH authorized_keys; the dock step syncs it into
      # /home/node/.ssh/ (the bind mount has wrong ownership for sshd).
      - \${HOME}/.ssh/container_authorized_keys:/tmp/container_authorized_keys
      # Agent logs + scratch space (survive container rebuilds).
      - \${HOME}/agent-logs:/home/node/agent-logs:cached
      - \${HOME}/agent-work:/home/node/agent-work
      - /var/run/docker.sock:/var/run/docker.sock

    ports:
      # SSH on all interfaces so Tailscale/mobile traffic reaches sshd.
      # \${SSH_PORT} is this project's published port (unique per project);
      # sshd inside the container listens on 2222.
      - "0.0.0.0:\${SSH_PORT}:2222"

    environment:
      # Optional bot identity for pi + claude (see the base's as-bot.sh;
      # PI_* is the older name, still honoured); passed through from the
      # host only when set there.
      - BOT_GIT_USER
      - BOT_GIT_EMAIL
      - BOT_GH_TOKEN
      - PI_GIT_USER
      - PI_GIT_EMAIL
      - PI_GH_TOKEN

    extra_hosts:
      # Local LLM endpoints sit on the Mac's loopback and are reached via
      # host.docker.internal.
      - "host.docker.internal:host-gateway"

    # Keep the container alive. sshd starts on every start (replaces the old
    # devcontainer's postStartCommand); the dock step (issue #10) wires the
    # docked base into every supported harness on every start — not just
    # first creation. A dock failure is visible in the logs and retried on
    # the next start; it never takes the workbench down.
    command: ["/bin/sh", "-c", "sudo /usr/sbin/sshd; \${BASE_PATH}/.devcontainer/scripts/dock.sh || echo 'dock: step FAILED — workbench stays up, re-run \${BASE_PATH}/.devcontainer/scripts/dock.sh manually'; exec sleep infinity"]
EOF

# .env — committed defaults the stack interpolates.
cat > "$HOST_DIR/.env" <<EOF
# Committed env file for the workbench stack — generated by the
# agentic-toolbox scaffolder (issue #11). The picked defaults that
# compose.yaml interpolates: the docked base's Mac path and this
# project's published SSH port.
BASE_PATH=$BASE_PATH
SSH_PORT=$SSH_PORT
EOF

# .devcontainer/devcontainer.json — the thin wrapper.
cat > "$HOST_DIR/.devcontainer/devcontainer.json" <<EOF
{
  // ============================================================================
  // THIN DEVCONTAINER WRAPPER — generated by the agentic-toolbox scaffolder
  // (issue #11). The workbench (base image, the docked base at its mirrored
  // Mac path, all mounts, the published SSH port, sshd startup) lives in the
  // root compose stack (compose.yaml). This file only tells VS Code which
  // service to open and what to run on first create.
  //
  //   docker compose up -d  →  Reopen in Container  →  lands in the workbench
  // ============================================================================
  "name": "$HOST_NAME",

  "dockerComposeFile": "../compose.yaml",
  "service": "workbench",
  // The host repo's mirrored Mac path — where VS Code opens and where
  // postCreateCommand runs.
  "workspaceFolder": "$HOST_DIR",

  "remoteUser": "node",

  // Runs once after container creation (not on every start). Copies the
  // staged SSH keys + claude.json. Harness wiring — the dock step — runs on
  // every start via the compose service command.
  "postCreateCommand": "bash $BASE_PATH/.devcontainer/scripts/post-create.sh"
}
EOF

# ── Validate the generated stack in the host repo ──────────────────────────
( cd "$HOST_DIR" && docker compose config -q )

echo "dock-host: docked $HOST_NAME → $HOST_DIR"
echo "dock-host:   compose.yaml                       workbench stack ($BASE_IMAGE, ssh -p $SSH_PORT)"
echo "dock-host:   .env                               BASE_PATH=$BASE_PATH, SSH_PORT=$SSH_PORT"
echo "dock-host:   .devcontainer/devcontainer.json    thin devcontainer wrapper"
echo "dock-host:   stack validated (docker compose config)"
echo "dock-host: next: cd $HOST_DIR && docker compose up -d  — or open in VS Code (Reopen in Container)"
