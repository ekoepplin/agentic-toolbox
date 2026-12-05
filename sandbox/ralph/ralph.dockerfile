# Ralph toolchain mixin for Docker Sandboxes (sbx), added to the built-in
# `shell` workload: `sbx create shell --kit ./sandbox/ralph`.
#
# The shell workload already brings Debian trixie, the `agent` user, bash,
# GNU userland, git, gh, make, jq, sudo and its own Docker Engine. This mixin
# adds what the ralph loop needs on top, at the base image's pinned versions
# (.devcontainer/Dockerfile; scripts/check.sh fails on drift): Node 22,
# Claude Code, pi and uv.
#
# It also gives as-bot its bot identity (issue #81): ~/.config/as-bot.env names
# the bot and hands as-bot the GH_TOKEN the sandbox sees, which is only the
# sbx proxy's placeholder. The host proxy swaps in the real token (global sbx
# secret `github`) for gh's Authorization header and git's Basic auth alike.
# It does so for any github.com request, even one without credentials: every
# process in the sandbox can push wherever the bot can. as-bot still matters
# for the commit author; the default-branch ruleset is the control.
#
# pi gets the HP-ZGX providers the dock step seeds in a workbench
# (pi-models.json, kept equal by scripts/check.sh): the tunnel on the Mac is
# host.docker.internal:8000, which ralph.yaml allows (issue #82).
#
# For Opus on the owner's claude.ai subscription (issue #83), pi carries
# @gotgenes/pi-anthropic-auth, pinned as on the Mac. It shapes requests
# whenever the access token starts with sk-ant-oat, which the sbx proxy's
# sentinel in ~/.pi/agent/auth.json does.
#
# A mixin contributes only the files its final stage adds, so the last stage
# starts from scratch and copies /usr/local (node, npm, the global packages).

FROM node:22-trixie-slim AS build
ARG CLAUDE_CODE_VERSION
ARG PI_VERSION
ARG BOT_GIT_USER
ARG BOT_GIT_EMAIL
COPY pi-models.json /home-out/.pi/agent/models.json
RUN mkdir -p /home-out/.config && \
    printf '%s\n' "BOT_GIT_USER=${BOT_GIT_USER}" "BOT_GIT_EMAIL=${BOT_GIT_EMAIL}" \
      'BOT_GH_TOKEN="${GH_TOKEN:-}"' > /home-out/.config/as-bot.env
RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" && \
    npm install -g --ignore-scripts "@earendil-works/pi-coding-agent@${PI_VERSION}" && \
    npm cache clean --force && \
    mkdir -p /out/usr && cp -a /usr/local /out/usr/
ARG PI_ANTHROPIC_AUTH_VERSION=3.6.0
RUN HOME=/home/agent pi install "npm:@gotgenes/pi-anthropic-auth@${PI_ANTHROPIC_AUTH_VERSION}" && \
    cp -a /home/agent/.pi/agent/settings.json /home/agent/.pi/agent/npm /home-out/.pi/agent/ && \
    rm -rf /home/agent

FROM ghcr.io/astral-sh/uv:0.13.1 AS uv

FROM scratch
COPY --from=build /out/ /
COPY --from=build --chown=1000:1000 /home-out/ /home/agent/
COPY --from=uv /uv /uvx /usr/local/bin/
