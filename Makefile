# Top-level build target for the base image (issue #8).
#
# The base image is the single development image every workbench runs: all
# supported harnesses (Claude Code, pi, Copilot CLI) alongside the shared
# environment — key-only sshd on the internal SSH port (2222), tmux, gh,
# duckdb, the headroom venv, zsh setup, and the mobile-SSH plumbing.
#
# The build context is .devcontainer/ — base files only. A clean clone of the
# base (or the base docked inside a host project) produces the same image, and
# no host-project file can ever enter the context.
#
# The image is tagged locally and built for the host architecture (the base
# runs on the machine that built it; there is no registry). HOST_HOME mirrors
# the host's ~/.claude/hooks at its host path inside the image.

# Canonical image tag. The workbench compose stack (#9) and the scaffolder
# (#11) reference exactly this name — do not rename without updating them.
BASE_IMAGE := agentic-toolbox-base:latest
DOCKERFILE := .devcontainer/Dockerfile
CONTEXT    := .devcontainer

.PHONY: check image probe probe-voice probe-dock dock dock-e2e sandbox-e2e

# The static gate: adapter-manifest drift guard (plugin.json <-> skills/).
# No Docker needed; runs on a bare Mac.
check:
	scripts/check.sh

# Build the base image from the base's own files only. The Dockerfile needs
# BuildKit (COPY --chmod, cache mounts); forcing it makes a missing buildx
# plugin fail fast instead of the legacy builder failing minutes in.
image:
	DOCKER_BUILDKIT=1 docker build -f $(DOCKERFILE) --build-arg HOST_HOME=$(HOME) -t $(BASE_IMAGE) $(CONTEXT)

# Dock a host project in one command (issue #11): generates the host's
# three-file tree (compose.yaml, .env, .devcontainer/devcontainer.json),
# picks a free SSH port, and builds the base image if missing.
dock:
	@test -n "$(HOST)" || { echo "usage: make dock HOST=<path-to-host-repo>"; exit 1; }
	@scripts/dock-host.sh "$(HOST)"

# Issue #8 acceptance probes against $(BASE_IMAGE):
#   in-image:  all three harness CLIs report a version (plus Node >= 22 for pi)
#   regression: sshd config (internal port, key-only, single user), tmux, gh,
#               duckdb, and the headroom venv are all still present;
#               Ghostty-over-SSH shell: xterm-ghostty terminfo, zsh login
#               shell, Powerlevel10k theme; torch is the CPU-only build.
probe: image
	docker run --rm $(BASE_IMAGE) /bin/sh -c ' \
		set -e; \
		echo "== base image probes: $(BASE_IMAGE) =="; \
		echo "-- harnesses --"; \
		node --version; \
		[ "$$(node -p "process.versions.node" | cut -d. -f1)" -ge 22 ] \
			|| { echo "FATAL: Node major < 22 (pi needs >= 22.19)"; exit 1; }; \
		claude --version; \
		pi --version; \
		copilot --version; \
		echo "{\"model\":{\"display_name\":\"probe-model\"},\"cwd\":\"/tmp\",\"workspace\":{\"current_dir\":\"/tmp\"},\"transcript_path\":\"/tmp/none\"}" \
			| claude-powerline --charset=text | grep -q probe-model \
			|| { echo "FATAL: claude-powerline does not render"; exit 1; }; \
		grep -q claude-powerline /etc/claude-code/managed-settings.json \
			|| { echo "FATAL: status line not set in managed settings"; exit 1; }; \
		echo "claude-powerline: renders, set as status line"; \
		grep -q "\"DISABLE_AUTOUPDATER\": \"1\"" /etc/claude-code/managed-settings.json \
			|| { echo "FATAL: Claude Code auto-updater not disabled"; exit 1; }; \
		echo "claude: auto-updater disabled (version pinned)"; \
		grep -q "\"attribution\": {\"commit\": \"\", \"pr\": \"\"}" /etc/claude-code/managed-settings.json \
			|| { echo "FATAL: Claude co-author attribution not disabled"; exit 1; }; \
		[ "$$(cd /tmp && BOT_GIT_USER=probe-bot BOT_GH_TOKEN=t as-bot git var GIT_AUTHOR_IDENT | cut -d" " -f1-2)" = "probe-bot <probe-bot@users.noreply.github.com>" ] \
			|| { echo "FATAL: as-bot does not set the bot identity"; exit 1; }; \
		[ "$$(PI_GIT_USER=old-bot as-bot sh -c "echo \$$GIT_COMMITTER_NAME" 2>/dev/null)" = old-bot ] \
			|| { echo "FATAL: as-bot ignores the PI_GIT_* fallback"; exit 1; }; \
		echo "claude: no co-author trailer; as-bot sets the bot identity"; \
		git config --system --get-all safe.directory | grep -qx "\*" \
			|| { echo "FATAL: git safe.directory not set"; exit 1; }; \
		echo "-- sshd config: internal port, key-only, single user --"; \
		grep -qx "Port 2222" /etc/ssh/sshd_config \
			|| { echo "FATAL: sshd Port 2222 not set"; exit 1; }; \
		grep -qx "PasswordAuthentication no" /etc/ssh/sshd_config \
			|| { echo "FATAL: sshd is not key-only"; exit 1; }; \
		grep -qx "AllowUsers node" /etc/ssh/sshd_config \
			|| { echo "FATAL: sshd AllowUsers node missing"; exit 1; }; \
		echo "sshd: Port 2222, key-only, AllowUsers node"; \
		echo "-- tmux --"; \
		tmux -V; \
		echo "-- terminal + shell (Ghostty over SSH) --"; \
		infocmp xterm-ghostty >/dev/null \
			|| { echo "FATAL: no xterm-ghostty terminfo"; exit 1; }; \
		[ "$$(getent passwd node | cut -d: -f7)" = /bin/zsh ] \
			|| { echo "FATAL: node login shell is not zsh"; exit 1; }; \
		grep -qx "ZSH_THEME=.powerlevel10k/powerlevel10k." /home/node/.zshrc \
			|| { echo "FATAL: Powerlevel10k is not the zsh theme"; exit 1; }; \
		echo "terminal: xterm-ghostty terminfo, zsh login shell, Powerlevel10k"; \
		echo "-- gh --"; \
		gh --version | head -n1; \
		echo "-- duckdb --"; \
		duckdb_bin=$$(ls /usr/local/bin/duckdb* | head -n1) \
			|| { echo "FATAL: no duckdb binary in /usr/local/bin"; exit 1; }; \
		$$duckdb_bin --version; \
		echo "-- headroom venv --"; \
		command -v headroom; \
		/opt/venv/bin/python -c "import importlib.util as u, sys; t = u.find_spec(\"torch\") and __import__(\"torch\"); sys.exit(\"FATAL: torch is a CUDA build\") if t and t.version.cuda else print(\"venv: torch is CPU-only\" if t else \"venv: no torch (nothing CUDA)\")"; \
		echo "-- voice capture tools (docs/voice.md) --"; \
		for c in rec arecord pactl; do command -v $$c || { echo "FATAL: $$c missing"; exit 1; }; done; \
		grep -qx "default-server = tcp:host.docker.internal:4713" /etc/pulse/client.conf.d/workbench.conf \
			|| { echo "FATAL: pulse default-server not set"; exit 1; }; \
		grep -q "type pulse" /etc/asound.conf \
			|| { echo "FATAL: ALSA default not routed to pulse"; exit 1; }; \
		echo "voice: rec + arecord routed to tcp:host.docker.internal:4713"; \
		echo "== all probes passed =="; \
	'

# Voice end to end (docs/voice.md): records 2 s from the Mac microphone through
# the Mac's PulseAudio server, once via `rec` and once via `arecord` — the two
# recorders Claude Code /voice falls back to. Fails on silence, which is what
# a missing server or a denied macOS microphone permission looks like.
# Requires scripts/setup-mac-voice.sh on the Mac. Speak while it records.
probe-voice:
	docker run --rm --add-host host.docker.internal:host-gateway $(BASE_IMAGE) /bin/bash -c ' \
		set -e; \
		pactl info | grep -E "Server Name|Default Source"; \
		check() { \
			peak=$$(sox "$$1" -n stat 2>&1 | awk "/Maximum amplitude/ {print \$$3}"); \
			echo "$$2: peak $$peak"; \
			awk -v p="$$peak" "BEGIN { exit !(p > 0.001) }" \
				|| { echo "FATAL: $$2 recorded silence"; exit 1; }; \
		}; \
		rec -q -c1 -r16000 /tmp/rec.wav trim 0 2; check /tmp/rec.wav rec; \
		arecord -q -f S16_LE -r16000 -c1 -d2 /tmp/arecord.wav; check /tmp/arecord.wav arecord; \
		echo "== voice probe passed =="; \
	'

# Issue #10 acceptance probes against the dogfooded workbench (issue #9): the
# dock step must have wired every harness adapter. Requires a running
# workbench (docker compose up -d) and the base image (make image).
probe-dock:
	docker compose exec -T workbench bash .devcontainer/scripts/probe-dock.sh

# Issue #12 acceptance: the dock E2E on a scratch host project — the runtime
# gate, counterpart of the static drift guard (scripts/check.sh). One command
# scaffolds a throwaway host, brings its workbench up, runs every probe
# (every harness adapter, pin fidelity, dirty-base warning), and tears down
# with no residue. Exits non-zero on any probe failure.
# See docs/harnesses/dock-e2e.md.
dock-e2e:
	scripts/dock-e2e.sh

# Issue #80: the sandbox gate. Creates a throwaway sbx microVM (shell workload
# + the ralph toolchain mixin in sandbox/ralph/, no Mac folder mounted),
# probes boundary, toolchain pins and the inner Docker Engine, removes it.
# Mac-only: needs sbx and Docker with buildx.
sandbox-e2e:
	scripts/sandbox-e2e.sh
