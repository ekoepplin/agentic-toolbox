# Ralph toolchain mixin for Docker Sandboxes (sbx), added to the built-in
# `shell` workload: `sbx create shell --kit ./sandbox/ralph`.
#
# The shell workload already brings Debian trixie, the `agent` user, bash,
# GNU userland, git, gh, make, jq, sudo and its own Docker Engine. This mixin
# adds what the ralph loop needs on top, at the base image's pinned versions
# (.devcontainer/Dockerfile; scripts/check.sh fails on drift): Node 22,
# Claude Code, pi and uv.
#
# A mixin contributes only the files its final stage adds, so the last stage
# starts from scratch and copies /usr/local (node, npm, the global packages).

FROM node:22-trixie-slim AS build
ARG CLAUDE_CODE_VERSION
ARG PI_VERSION
RUN npm install -g "@anthropic-ai/claude-code@${CLAUDE_CODE_VERSION}" && \
    npm install -g --ignore-scripts "@earendil-works/pi-coding-agent@${PI_VERSION}" && \
    npm cache clean --force && \
    mkdir -p /out/usr && cp -a /usr/local /out/usr/

FROM ghcr.io/astral-sh/uv:0.13.1 AS uv

FROM scratch
COPY --from=build /out/ /
COPY --from=uv /uv /uvx /usr/local/bin/
