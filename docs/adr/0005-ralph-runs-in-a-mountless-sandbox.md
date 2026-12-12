# Ralph runs in a mountless sandbox, not in the workbench

**Status:** accepted

The pi loop runs unattended: pi has no permission prompts and no sandbox of its own, and local models have run `pip install` unasked and written into other repos. The **workbench** mounts the host Docker socket (root on the Mac) and the Mac's repos, so it is no boundary. We run the loop in a **sandbox** instead: a Docker Sandboxes (`sbx`) microVM on the Mac, built from the built-in `shell` workload plus the ralph mixin (`sandbox/ralph/`), started from the Mac by `agentic-workflow/ralph/sandbox.sh`. No Mac folder is mounted. The sandbox clones the base and the target from GitHub, and a run's only output is a branch and a PR. The owner's interactive pi session stays on the Mac.

**Considered options:**

- **Workbench via SSH:** works today, but has no boundary (Docker socket, mounted repos).
- **Gondolin:** a microVM, but no Docker Engine inside, and pi's example passes the host environment into the VM.
- **Routing every pi tool call of the interactive session into an isolated environment:** dropped. Only the unattended loop needs the boundary, and routing would have meant a custom pi extension.

**Consequences:**

- **Credentials live on the Mac, not in the VM.** The sbx proxy injects them: the bot's GitHub token (global secret `github`) and the owner's claude.ai OAuth login (bound once). The VM sees only sentinels. `make sandbox-e2e` checks this.
- **The proxy authenticates every github.com request as the bot**, even one without credentials. Any process in the sandbox can push wherever the bot can, so the default-branch ruleset is the control, not the absence of a token.
- **Network is deny-by-default** (`sbx policy init balanced`) plus the mixin's rules: the Mac's `localhost:8000` (the HP-ZGX tunnel; the proxy maps `host.docker.internal` to it) and the Anthropic hosts.
- **Verify commands see the sandbox, not the workbench.** The mixin carries the base image's pinned toolchain (`scripts/check.sh` guards the pins and the pi providers), but Mac-only gates (`sbx`, `make image`, `docker compose`) cannot run in it; refine sends those tickets to the owner.
- **Opus runs through pi** (`anthropic/…`, the owner's subscription), so refine no longer calls Claude Code.
- **qwen and Opus run in separate sandboxes** (#149). The proxy injects the Anthropic login into any request to the Anthropic hosts, so any process in a sandbox that allows them can call Opus; qwen did, to regenerate the hidden checks. qwen therefore builds in `ralph-<owner>-<repo>-build`, created with sandbox-scoped deny rules for those hosts (`sandbox/build-deny-hosts`), and Opus refines and judges in `ralph-<owner>-<repo>`. `sandbox.sh` drives the phases from the Mac and hands the branch over through GitHub, so the branch is pushed before the review; the PR still opens only on a pass.
- **Fallback:** if `sbx` breaks (it is young, v0.55), the loop still runs in a workbench docked with `BOT_*` set, without the boundary.
