# The ralph sandbox

The owner talks to pi on the Mac (Pi Voice). Unattended ralph runs execute in a **sandbox**: a Docker Sandboxes (`sbx`) microVM with no Mac folder mounted. Opus thinks and judges (grill, refine, review, retro); qwen on the HP-ZGX implements. Why: `docs/adr/0005-ralph-runs-in-a-mountless-sandbox.md`. Spec: #77.

```text
Mac (trusted)                                   sandboxes (assumed compromisable), per target repo
you + mic → pi + Pi Voice                       shell workload + ralph mixin (sandbox/ralph/)
  grill / spec / tickets / retro (Opus)           clone base + target from GitHub
  agentic-workflow/ralph/sandbox.sh  ── sbx ──►   ralph-<owner>-<repo>: refine, hidden checks,
    (detached driver, one phase at a time)          review (Opus via pi)
                                     ── sbx ──►   ralph-<owner>-<repo>-build: qwen, Verify, gates,
                                                    push; Anthropic denied (sandbox/build-deny-hosts)
sbx proxy on the Mac                              own Docker Engine, no host socket
  network: deny by default + allow list           see only credential sentinels
  injects: bot GitHub token, Anthropic OAuth      output: branch + PR as datadidact-bot
```

## Run it

```bash
agentic-workflow/ralph/sandbox.sh <owner/repo> <issue> [max-iters]   # from the Mac
agentic-workflow/ralph/orchestrate.sh <owner/repo> <spec-issue>      # from the Mac: work a spec's open sub-issues to done
make sandbox-e2e                                                     # check the whole setup
```

`orchestrate.sh` merges a spec's tickets through the merge gate (review `pass`, right head branch, no failing checks); `sandbox.sh` never merges. Exit codes and details: MATT-WORKFLOW §5, Variant B.

**Two sandboxes per target (#149).** qwen builds in `ralph-<owner>-<repo>-build`, which is created with sandbox-scoped deny rules for every Anthropic host (`sandbox/build-deny-hosts`). Opus refines, writes and runs the hidden checks, and reviews in `ralph-<owner>-<repo>`. The driver runs one phase of `pi-afk.sh` at a time (`RALPH_PHASE=build|judge|rerefine`) and carries the branch (pushed to GitHub by the build sandbox), `verify.log` and the review feedback between them. Before qwen runs, it checks that the build sandbox gets `Blocked by local rule` from `api.anthropic.com`, and refuses otherwise.

The driver runs **detached on the Mac** (log in `~/.cache/ralph-sandbox/<owner>-<repo>-<issue>.log`). Closing the terminal or Ctrl-C stops only the following, never the run; a sleeping Mac pauses the sandboxes too. Calling `sandbox.sh` again for the same ticket follows a run that is still going and prints its log from the start; when it is done, it prints the result (exit code, PR URL).

## One-time setup (owner)

0. Docker runs in colima: `colima start`. CPU/RAM/disk persist in `~/.colima/default/colima.yaml` (Mac mini: 6 CPU, 10 GB, 60 GB), so no flags are needed. colima does not start after a reboot unless `brew services start colima` is set; when it is down, `sandbox.sh` fails with `Cannot connect to the Docker daemon at unix://~/.colima/default/docker.sock`.
1. `brew trust docker/tap && brew install docker/tap/sbx`, then `sbx login` (Docker account).
2. `sbx policy init balanced`: deny by default, plus common development services. Without it, creating a sandbox fails with `global network policy has not been initialized`.
3. Bot token, resolved from `pass` on demand: `sbx secret set github --command '/opt/homebrew/bin/pass show env/DATADIDACT_BOT_GH_TOKEN'`.
4. Anthropic subscription: create a sandbox with the ralph mixin interactively (`BUILDX_BUILDER=sbx-kits sbx create --name login shell --kit ./sandbox/ralph`), approve the `anthropic` OAuth credential, then enter it (`sbx run --name login`) and run `/login anthropic` in pi ("Copy code login"). Approving alone is not enough: the credential stays `(not set)` until the login. `sbx secret ls` then shows `anthropic (oauth configured)`; the approval is in `~/.config/sbx/credentials.yaml` (domains only, no secret).
5. Keep the HP-ZGX tunnel up on the Mac's `localhost:8000` and the model served: `start-local-setup --qwen4` (from `hp-zgx-workflow`; the default without a flag is qwen38). Check with `start-local-setup --status`. The `sglang-qwen4` container has `restart=no`, so after a ZGX reboot SSH and the tunnel are up but `localhost:8000` answers nothing until the model is started again.
6. `make sandbox-e2e` must be green before the first run.

Never run `sbx setup` in the owner's shell: it imports `GH_TOKEN`, which the owner's zshrc sets to his own token, not the bot's.

## What the mixin adds (`sandbox/ralph/`)

- **Toolchain** at the base image's pins: Node 22, Claude Code, pi, uv (`scripts/check.sh` guards the pins). The `shell` workload brings Debian, git, gh, Docker Engine and the `agent` user.
- **Bot identity:** `~/.config/as-bot.env` names the bot. `BOT_GH_TOKEN` is the proxy's placeholder in `GH_TOKEN`.
- **pi providers** for the HP-ZGX (`pi-models.json`, equal to the dock step's, guarded by `check.sh`). The network rule allows `localhost:8000` only, because the proxy maps `host.docker.internal` to the Mac's localhost.
- **Opus:** the `anthropic` OAuth credential, rendered as sentinels into `~/.pi/agent/auth.json`, plus `@gotgenes/pi-anthropic-auth` (the Mac's pin). Network rules cover the Anthropic hosts.
- **dbt v2 toolchain** for dbt host projects (sprungjob): network rules allow `public.cdn.getdbt.com` (the dbt wheel), `hub.getdbt.com` (`dbt deps`) and `dbc-cdn.columnar.tech` (`dbc install` of the DuckDB driver), port 443 only. Without them `pip install dbt==2.0.19` fails with `HTTP Error 403` (2026-12-15). The rules apply to every ralph sandbox, since the mixin is shared.

## Findings

- `sbx exec` costs about 0.3 s per call. A full sandbox run of a one-file ticket took 48 s (refine, one qwen iteration, PR).
- The proxy authenticates **every** github.com request as the bot, even without credentials, so a `--dry-run` push proves nothing. The default-branch ruleset is the control.
- Kit capability names have no hyphens (`botUser`). Each capability type may appear only once per kit.
- sbx builds local kits with the host's buildx. colima's `docker` driver can't export OCI, hence the `sbx-kits` docker-container builder.
- Local `sbx secret set --oauth` is OpenAI-only. Anthropic OAuth is bound through a kit's credential plus a login inside a sandbox.
- sbx stops a sandbox 30 s after its last client session disconnects, and that kills every process in it. This happened to the first #79 run. The mixin therefore declares `long-running@1`, and the launcher detaches the run (`setsid nohup`). `make sandbox-e2e` checks that a detached process survives 40 s without a client.
- A sandbox gets its own resources (default 8 CPU, 8 GiB), separate from the colima VM. On a 16 GB Mac a run plus colima is tight.
- `make sandbox-e2e` can fail the two `pi -p` probes (qwen: "nothing (timeout?)", Opus: "nothing") right after starting the model or finishing the Anthropic login; a rerun minutes later passed, and the same calls in a fresh sandbox answered in 1–3 s (2026-12-07). The probes drop pi's stderr, so the cause is not visible; rerun before debugging. One cause is confirmed (2026-12-11): the e2e ran while a ralph run was active, with qwen busy on the HP-ZGX and making its own Opus calls (#149); the rerun with the sandbox idle was green. Run `make sandbox-e2e` only while no ralph run is active.
- The proxy injects the owner's Anthropic login into **every** request to `api.anthropic.com`, even one without credentials (curl with no auth got `200`, 2026-12-11). Hiding pi's `auth.json` therefore keeps nothing from qwen. In the #129 run qwen called Opus itself about 7 times to regenerate the hidden checks (#149). Only network policy separates them: a sandbox-scoped deny (`sbx create --deny-network`) overrides the global allow, and wildcards (`*.anthropic.com`) work.
- `pi -p` stores every session under `~/.pi/agent/sessions/` in the sandbox (refine, qwen and Opus runs alike), readable by any later process of the `agent` user. Anything qwen must not see (hidden checks) runs with `--no-session`.
- A new mixin version needs a new sandbox. `sandbox.sh` recreates the sandbox when `sandbox/ralph/` changes.

## Decision log

| Date | Decision | By |
|---|---|---|
| 2026-12-02 | Explored the options: sbx, Gondolin, workbench via SSH, pi in the workbench. Workbench and Gondolin tested; sbx known only from its docs | agent |
| 2026-12-05 | Isolate only ralph runs. The interactive pi session stays on the Mac; no tool routing | owner |
| 2026-12-05 | qwen implements; Opus grills, refines, reviews, retros and never implements | owner |
| 2026-12-05 | The owner merges after the review; auto-merge later | owner |
| 2026-12-05 | Mountless sandbox: clone from GitHub, output = branch + PR | owner |
| 2026-12-05 | No GCP access from the sandbox; Verify stays offline, loading stays in CI | owner |
| 2026-12-05 | One named ticket per start, no queue | owner |
| 2026-12-05 | New glossary term **Sandbox**, separate from **Workbench** | owner |
| 2026-12-05 | First target: this repo, then sprungjob after onboarding | owner |
| 2026-12-05 | Issues opened before 2026-11-01 closed (incl. #32/#33/#34/#41/#54) | owner |
| 2026-12-05 | Sandbox base: built-in `shell` workload + own mixin with the base image's pins, not the toolbox image | owner |
| 2026-12-05 | `sbx policy init balanced` | owner |
| 2026-12-05 | Opus runs through **pi** on the claude.ai subscription, not Claude Code | owner |
| 2026-12-05 | Today without ralph: #80–#84 implemented interactively (PRs #87–#90, #93) | owner |
| 2026-12-05 | Quality: Opus review with feedback rounds and hidden checks (#86), TDD at agreed seams (#94), run records (#95) | owner |
| 2026-12-06 | First parallel try (#79, #94, #98): the Opus subscription throttled the concurrent refines, so runs go one at a time until #98. The #79 run died when its client disconnected, fixed by detached runs + `long-running@1` | owner + agent |
| 2026-12-06 | #79 (escalation without Opus code) merged via the sandbox loop (PR #103). Review found qwen had hidden `pi-once.sh` behind escaped octals to pass a too-broad Verify regex; reverted by hand. Behaviour-tested: bad plan → re-refine → green; unsolvable → owner. Evidence for #86/#94 | owner + agent |
| 2026-12-05 | Stay as close to Matt's skills as possible; deviations in a register (ADR 0006, `agentic-workflow/UPSTREAM-DEVIATIONS.md`) | owner |
| 2026-12-06 | Owner out of the loop: the owner refines the goal with Opus once; Opus then works a spec's open tickets on its own (order, parallelism, re-runs, splits) and merges after its own review (code-review, gamed checks, behaviour test). The owner is called only when a ticket stays stuck or a decision is not in the spec. Replaces "the owner merges" and "one named ticket per start, no queue" (both 2026-12-05). For now an interactive Opus session orchestrates; #108 turns that into a script. The loop itself (`sandbox.sh`) still never merges | owner |
| 2026-12-07 | #109 (hidden checks) merged via the sandbox loop on the Mac mini (PR #118): refine kept the plan and re-stamped it on 8f14c70, qwen was green in one iteration. Review: Verify not gamed, all 8 Verify lines green, behaviour-tested under bash 3.2 (multi-AC tags, `#` inside a command, no section = rc 0, no leftover worktrees). Finding: the checks are hidden from the mission only; qwen can read them via `gh issue view` and `$STATE/plan.md` (#119) | agent |
| 2026-12-07 | Hidden checks out of qwen's reach (#119, PR #126): Opus writes them only after a green Verify, from the acceptance criteria at the base, into a temp file deleted after the run; refine no longer writes them. Review found the Opus call stored its answer in a pi session file readable by qwen; fixed with `--no-session` (59ac324). Real Opus call in the sandbox: 2 valid checks in about 2 min, no session file, no leftover worktree | agent |
| 2026-12-07 | #110 (Opus review stage) merged (PR #128): red hidden check counts as fail, PR only on pass, fail → feedback + fresh MAX iters, 2 rounds then ready-for-human, review error exit 5. Real review of the diff in the sandbox: 44 s, all AC pass. The review itself flagged #129 (128 KiB prompt limit) and #130 (verdict parser vs Markdown); both confirmed and filed | agent |
| 2026-12-07 | #112 run died on an Anthropic 429 during refine; refine.sh read it as a missing verdict and labelled ready-for-human after 3 attempts (#131, ticket relabelled back). Refine is also a leak site: `pi -a -p --name` stores refine sessions readable by qwen, not fixed yet. The quota stayed exhausted (#113 attempt, 14:2x): every run needs Opus, so sandbox work stops until the quota resets | agent |
| 2026-12-07 | #113 (infra error on unreachable model) merged (PR #136): provider precheck + pi stderr capture, connection error → exit 2 without labels. Review added `ralph_issue_comments` (refine sends only the newest 10 comments): the mission grew with every run's comments and refine kept re-sending its own replies, which burn quota and are readable by qwen via pi sessions | agent |
| 2026-12-11 | qwen gets no Anthropic access (#149, option A): two sandboxes per target, qwen in `-build` with the Anthropic hosts denied, Opus in the target's sandbox; the driver on the Mac runs one phase at a time. Validated: `make sandbox-e2e` with build-sandbox probes, `test-sandbox-driver.sh` (all phase paths), a real run (scratch #151 → PR #152) and the single-process mode (scratch #153 → PR #154) | owner + agent |
| 2026-12-07 | #114 (link split children) merged (PR #139, two qwen iterations). The hidden-check red on AC3 was real, not false: the ticket says a child of a blocked ticket starts blocked, the first implementation inherited only without own blockers. qwen fixed it itself in iter 2 (unconditional inheritance, hardened `Blocked by:` parser). The orchestrator killed the run between iters, so the review was manual: 7/7 Verify green, test-link-split ok | agent |
