# MATT-WORKFLOW.md

Matt Pocock workflow mapped to this repo's `agentic-workflow/ralph/` execution loop.

> **Development aid.** `agentic-workflow/` is committed but is not part of the plugin — `plugin.json` never lists it. The scripts resolve their own paths and read `.env.ralph` from this repo's root; the repo they work on is the git repo of the **current directory** (owner/name from its GitHub `origin`), so run them from the target repo's root. Shared plumbing — `.env.ralph` loading, flag parsing, issue fetch, the AFK loop — lives in `ralph/lib.sh`; each entry script only maps its backend and launches its harness.

The pipeline follows upstream's **main flow** (`/ask-matt`, "idea → ship"): **grill → (prototype) → spec → tickets → implement → retro**, with `/improve-codebase-architecture` as recurring upkeep. The `ralph/` folder replaces upstream's interactive `/implement` with an unattended loop. It does **not** pick issues from the queue: you name one issue per invocation.

Where this repo deviates from upstream, and what to do on every skills bump: `agentic-workflow/UPSTREAM-DEVIATIONS.md` (rule: `docs/adr/0006-matt-skills-stay-the-source.md`). The sandbox the loop runs in: `docs/harnesses/sandbox.md`.

Keep steps 1–4 in one unbroken context window (no clear/compact before `/to-tickets`), so grilling, spec and tickets build on the same thinking.

## 1. Think — `/grill-with-docs`

Stress-test the idea against `GLOSSARY.md` + `docs/adr/`. Updates terminology and ADRs inline as decisions crystallise. Output: shared understanding, no code yet.

## 2. Prototype detour — `/prototype` (only if needed)

When a question needs a runnable answer (state model, business logic, a UI you have to see): `/handoff` out, `/prototype` in a fresh session, `/handoff` the answer back. The prototype stays on a `prototype/<name>` branch as a primary source.

## 3. Spec — `/to-spec`

Only for multi-session builds; a small change goes straight to step 5 in the same window. Turn the grilled context into a spec published as a GitHub issue in the target repo. One spec per feature.

## 4. Break down — `/to-tickets`

Slice the spec into tracer-bullet tickets. Each ticket becomes a **sub-issue** of the spec, declares its **blocking edges** (native GitHub blocking links), and gets `ready-for-agent`: the tickets are agent-grabbable by construction. Work the **frontier**: any ticket whose blockers are all closed.

### On-ramps onto the main flow

- **`/triage`** — only for issues you **didn't** create (bug reports, raw requests). It moves them through `needs-triage` / `needs-info` → `ready-for-agent` / `ready-for-human` / `wontfix`. Don't triage tickets `/to-tickets` produced.
- **`/diagnosing-bugs`** — something is broken; see the diagnostic side-loop below.
- **`/wayfinder`** — a huge, foggy effort that no single session can hold. It charts a map of decision tickets and hands off to `/to-spec` when the way is clear.

## 5. Execute — `ralph/` loop

Upstream works tickets with `/implement` (one per fresh context) or `/implement-spec` (whole spec, parallel subagents, one integration branch). Here the `ralph/` loop does that job unattended, **one named issue per invocation**. Two variants:

- **A — Claude Code** — `once.sh` / `afk.sh`: the agent runs its own gates and commits with `Closes #<N>`. Only for this repo (see the limits below).
- **B — pi** — `refine.sh` → `pi-afk.sh`: a stricter contract for any onboarded repo. Opus first writes and stamps an execution plan (files + `## Verify` commands) into the issue; qwen then implements; the harness verifies, opens a PR on green and never merges.

### Variant A — Claude Code

**One iteration** (interactive, one claude session against one issue):

```bash
agentic-workflow/ralph/once.sh <issue-number> [--backend NAME] [--model NAME]
```

**N iterations AFK** (loop `once.sh` until the issue is `CLOSED` on GitHub or `max-iters` is hit):

```bash
agentic-workflow/ralph/afk.sh <issue-number> [max-iters] [--backend NAME] [--model NAME]
```

`afk.sh` polls `gh issue view <n> --json state` between iterations and exits 0 when the state is `CLOSED`. Default `max-iters` is `10`.

### Backend & model selection

`once.sh` and `afk.sh` route claude to one of three backends. Pick the one that matches the model you want:

| `--backend` | Endpoint                                 | Example `--model` values                                         |
|-------------|------------------------------------------|------------------------------------------------------------------|
| `vllm`      | `host.docker.internal:8000` (SSH tunnel) | whatever the backend serves: `qwen`, `qwen3.8-flash-next-a5b` (`curl -s host.docker.internal:8000/v1/models`) |
| `llamacpp`  | `host.docker.internal:8000` (SSH tunnel, llama.cpp instead of vLLM) | `flint` (default)                                  |
| `anthropic` | api.anthropic.com                         | `sonnet`, `opus`                                                 |

Resolution order for both `--backend` and `--model`:

1. **CLI flag** — `--backend vllm --model qwen`
2. **`.env.ralph`** in the repo root (git-ignored) — e.g. `RALPH_BACKEND=vllm` and `RALPH_MODEL=qwen`, one per line
3. **Built-in default** — `vllm` + `$VLLM_DEFAULT_MODEL` (which is `qwen` in this devcontainer)

The scripts set `ANTHROPIC_BASE_URL` and `ANTHROPIC_AUTH_TOKEN` themselves, so a plain shell works — no wrapper session needed.

### Examples

```bash
# Default: vllm + qwen, up to 10 iters on issue #42
agentic-workflow/ralph/afk.sh 42

# Single iteration, anthropic sonnet
agentic-workflow/ralph/once.sh 42 --backend anthropic --model sonnet

# Flash-Next backend, capped at 5 iters
agentic-workflow/ralph/afk.sh 42 5 --backend vllm --model qwen3.8-flash-next-a5b

# Anthropic opus for a hard issue
agentic-workflow/ralph/afk.sh 42 --backend anthropic --model opus

# Project-wide default via .env.ralph (no flags needed afterwards)
printf 'RALPH_BACKEND=vllm\nRALPH_MODEL=qwen\n' > .env.ralph
agentic-workflow/ralph/afk.sh 42
```

Each iteration follows `agentic-workflow/ralph/prompt.md`:

1. Reads the target issue body + last 5 commits
2. Pre-checks whether acceptance criteria are already satisfied (closes the issue if so)
3. Explores, then implements — surgical, in-scope changes only
4. Runs the plugin gates (`scripts/check.sh`, plus a `claude --plugin-dir .` load check), then `/code-review` on the diff, before commit
5. Stages only files in scope; one atomic conventional commit with `Closes #<N>`
6. Either closes the issue or comments progress

The kanban card is moved manually — this repo has no `move-issue.sh`.

**Limits of variant A** (as of `prompt.md` today):

- `prompt.md` hard-codes `--repo ekoepplin/agentic-toolbox` and this repo's plugin gates, so variant A is only correct when run in this repo.
- It commits on the current branch but never pushes or opens a PR. `Closes #<N>` only fires once the commit reaches `master`, and the `master` ruleset (PR + 1 approval) refuses a direct push. So `afk.sh` does not see the issue close on its own; push the commit through a PR yourself. Watch the pre-check: a later iteration may find the criteria met by the unpushed local commit and close the issue early.

### Variant B — pi (refine → execute → PR)

**From the Mac, in a sandbox (the default way):** one command runs refine and the loop for one ticket inside a Docker Sandboxes microVM. No Mac folder is mounted, and credentials stay on the Mac (`docs/adr/0005-ralph-runs-in-a-mountless-sandbox.md`):

```bash
agentic-workflow/ralph/sandbox.sh <owner/repo> <issue-number> [--refine] [max-iters]
```

**Never run `pi-afk.sh` by hand inside a sandbox.** `sandbox.sh` is the only entry point: it refreshes the sandbox's clone on every phase, resolves the base scripts' commit and picks which sandbox each phase runs in. A kept clone is otherwise a store of commits, not a checkout that follows master — running it by hand used an 8-day-old script that ignored `RALPH_PHASE` and started qwen in the Opus sandbox (#176). A script with no phase support now refuses instead of falling through to the full loop.

It starts the target's two sandboxes or creates them: `ralph-<owner>-<repo>` for Opus and `ralph-<owner>-<repo>-build` for qwen, which cannot reach Anthropic (#149). Inside each it clones or fetches the base and the target, then runs `refine.sh` and the phases of `pi-afk.sh` (build with qwen, judge with Opus, re-refine) one at a time from a detached driver on the Mac, and exits with the loop's code. On green, the PR URL is the last line on stdout. The sandbox is kept between runs and recreated when `sandbox/ralph/` changes. Prerequisite: `make sandbox-e2e` green (sbx set up, bot token, Anthropic subscription bound, HP-ZGX tunnel up). `RALPH_BASE_REF=<branch>` runs the scripts from a base branch instead of its default branch.

A run skips refine when the ticket already carries a usable plan — stamped, unchanged and not stale, the conditions `pi-afk.sh` checks (`ralph_require_plan`, via `RALPH_PHASE=check`) — and says so (`skipped refine`), so a restart doesn't make Opus plan again. Otherwise refine runs as before. `--refine` forces a fresh refine (#99).

#### Run records (#95)

Every launcher run, green or not, appends one JSON line to `~/.cache/ralph/runs.jsonl` and posts the same summary as a comment on the ticket: the repo and issue, start and duration, the three model ids (refine, build, review), refine attempts, build iterations, review rounds, the hidden-check result, the exit code and the PR URL. `owner_rework` is not written by the loop — add it by hand after the merge. The table over the log, for judging qwen across 10–20 tickets:

```bash
agentic-workflow/ralph/run-record.sh report ~/.cache/ralph/runs.jsonl
```

Recording is best effort: a missing `jq`, an unwritable log or a failed comment is reported on stderr and never changes the run's exit code. Point it elsewhere with `RALPH_RUNS_LOG=<path>`. The build model is the one `pi-once.sh` resolved and logged inside the build sandbox (`vllm-hpzgx/qwen:high`, not the driver's `qwen`); the driver's own value stays only when no build ran. A run stopped by `TERM`, `INT` or `HUP` stops its phase and records `exit` 143, 130 or 129 at once. `SIGKILL` cannot be trapped and leaves no record.

#### Parallel runs

The frontier — the open tickets whose blockers are all closed — can be worked in parallel: one `sandbox.sh` call per unblocked ticket, each in its own terminal. Which tickets may run together is the tracker's decision, from the blocking edges `/to-tickets` writes; the launcher does not compute it. Each run checks the base scripts out in its own worktree (`~/runs/<key>.base`, removed afterwards), ralph's per-ticket worktrees keep the target work apart, and a mixin change is refused while a run is active (exit 2).

Limits: one HP-ZGX model server serves all qwen runs, so each concurrent run gets slower; and the Opus subscription throttles concurrent refines (on 2026-12-06 two of three runs got no first response within 7 minutes). Start two or three runs, not the whole frontier.

**The orchestrator (`orchestrate.sh`, #108)** works the frontier without the owner: `agentic-workflow/ralph/orchestrate.sh <owner/repo> <spec-issue>` queues the spec's open sub-issues (list order, filtered to `ready-for-agent` with no open blocker, re-checked every round so a merge unblocks the tickets behind it), runs `sandbox.sh` per ticket in parallel up to `ORCH_PARALLEL` (default 2) and acts on the exit code: 0 through the merge gate (the PR body's `RALPH-REVIEW:` verdict parses as `pass`, the head is `ralph/issue-<n>`, no failing check) merges with `--admin --delete-branch`; 1 and 5 hand the ticket to the owner (`ready-for-human` with the reason); 2 with a rate limit backs off and restarts (max 2); 3 restarts once; a `split into #a #b` comment puts the children in the frontier and the parent closes with its last child; anything else is skipped. After a merged PR that touched `agentic-workflow/ralph/` or `sandbox/`, `make sandbox-e2e` runs before the next ticket; red stops the run. `make check` runs first as the baseline. One Markdown report (merged, owner, splits, skipped, spec closed or not) goes to stdout and to `~/.cache/ralph/orchestrate-<owner>-<repo>-<spec>.md`. Proven offline by `test-orchestrate.sh` against fake `gh`, `make` and `sandbox.sh`.

**Inside a workbench (fallback):**

Run inside a workbench docked with `BOT_*` set: the pi scripts exit 2 unless `as-bot` resolves to a bot account with write access to the target repo. Run from the target repo's root; a host repo must be onboarded first (bot access, ruleset, labels) — by hand today; `ralph-onboard.sh`, which `lib.sh`'s error message names, does not exist yet (#54).

```bash
# 1. Plan: Opus writes "## Execution plan" (files block) + "## Verify" into the issue,
#    script gates check it, plan-stamp.sh stamps it
agentic-workflow/ralph/refine.sh <issue-number> [--model PROVIDER/ID]   # default: anthropic/claude-opus-5-5 (pi)

#    or stamp a hand-written plan
agentic-workflow/ralph/plan-stamp.sh <issue-number>

# 2. Execute: qwen implements, the harness verifies, PR on green
agentic-workflow/ralph/pi-afk.sh <issue-number> [max-iters] [--backend NAME] [--model NAME]   # default 3 iters

#    single iteration in the current directory, no verify/PR (debugging)
agentic-workflow/ralph/pi-once.sh <issue-number> [--backend NAME] [--model NAME]
```

`refine.sh` exits `0` when the plan is stamped (or the ticket was split into child tickets because the plan exceeds 6 files / 60 lines), `1` when the ticket went to the owner (`ready-for-human`: gates still red after 2 re-refines, a Verify gate that only runs on the Mac, or Opus routed it there), and `2` when the model is unreachable or the model call still fails after its retries (nothing changed). A failed model call (429, overload, pi error, no output) is retried with back-off (`RALPH_INFRA_RETRIES`, default 3; `RALPH_BACKOFF_SECONDS`, default 60, doubling) and never counts as a plan attempt.

A split ticket stays open as the parent of its children: `refine.sh` links them as sub-issues with native blockers (`ralph_link_split` in `lib.sh`). It also stops being runnable — `ready-for-agent` becomes `needs-triage` — because a parent is a container, not a work item, and leaving the runnable label on it lets the next run refine it again and split it twice (#186). The relabelling is best-effort: a failing label call only logs to stderr, and the run's exit code is unchanged. The split ticket closes once all its children are closed — neither GitHub nor the harness does that automatically: the orchestrator closes the split ticket once its last child is closed (`gh issue comment <N>`, then `gh issue close <N>`).

`pi-afk.sh` refuses (exit 2) an unstamped, edited or stale plan, then loops: qwen commits in its own worktree `~/.cache/ralph/<owner>-<repo>/issue-<N>` on branch `ralph/issue-<N>` (override the location with `RALPH_WORKTREES`); after each iteration the harness runs the Verify commands in a clean checkout of the branch plus a scope gate (only planned files changed). Red output feeds the next iteration.

After a green Verify (with at least one commit), two Opus gates run before the PR opens. **Hidden checks:** Opus writes 1–3 fresh commands as one `## Hidden checks` section (`ralph_opus_hidden`, `prompt-hidden.md`, `pi --no-session`), from the acceptance criteria only, in a read-only checkout at the plan's base; they go to a temp file deleted after the run, so they are never in the issue, the plan stamp or qwen's mission. The loop runs them at the branch head; a red one counts as a review fail, and qwen's feedback names only the criterion (`hidden check for AC<n>: FAILED`, plus at most one Opus hint line per criterion), never the command. **Review** (only when the hidden checks are green): Opus reviews read-only (tools read, grep, find, ls), on the ticket, the Verify log and the diff, and ends with one `AC<n>: pass|fail` line per criterion and a final `RALPH-REVIEW: pass` or `RALPH-REVIEW: fail`. `fail` goes back to qwen as feedback; still failing after 2 review rounds, the last review is commented and the ticket gets `ready-for-human` (exit 1). `pass` → the loop opens the PR (in the two-sandbox flow the build sandbox already pushed the branch before the judge, #149; in one process the loop pushes it now), with the review in its body. No valid hidden-check answer, a failed review call or no `RALPH-REVIEW:` line is a review error (exit 5, PR not opened). The loop never merges and `sandbox.sh` never merges: the orchestrator (`orchestrate.sh`, #108) merges a spec's tickets, after the merge gate (decision 2026-12-06, PR #111).

| Exit | Meaning |
|---|---|
| `0` | green — branch pushed, PR open, awaiting review |
| `1` | still red after max iterations, one Opus re-refine (`refine.sh`) and a fresh qwen run — issue labelled `ready-for-human`, last Verify output commented (also when the re-refine hands the ticket to the owner) |
| `2` | refused (no/edited/stale plan, no bot identity, bad flags) or model unreachable (pi connection error, or the qwen `/models` precheck failed; labels and plan untouched) |
| `3` | green without any commit — the plan's Verify does not fail on the base; re-refine |
| `4` re-refine split | the re-refine split the ticket into child tickets, commented on the parent — run the children |
| `5` | review error — hidden checks unavailable (Opus gave no valid `## Hidden checks` section) or the review failed (pi error, no `RALPH-REVIEW:` line); nothing pushed |

Opus never implements on this path: it re-refines the issue, writes the hidden checks and reviews, and commits nothing. The Claude Code variant (`once.sh` / `afk.sh`) is unchanged.

**TDD contract.** Refine (`prompt-refine.md`) plans, for every behavioural acceptance criterion, a committed test at a seam from the spec's "Testing Decisions" (or the repo's test layout), lists it in the files block (` (new)` when new) and gives it a Verify line; doc/config-only criteria and repos without a test framework keep plain checks. qwen gets `/skill:tdd` by reference and commits the failing test before the implementation (`prompt-pi.md`). After every iteration the red → green gate (`ralph_red_green` in `lib.sh`) takes each files-block entry marked ` (new)` whose path looks like a test (a `test/`, `tests/` or `spec/` directory, or a basename `test[-_]*`, `*_test.*`, `*.test.*`, `*.spec.*`), copies only that file onto the merge-base, and runs the Verify lines that name it: at least one must fail there, else the run is red ("the test proves nothing"); a test no Verify line names is red too. With no new test file planned the gate is skipped. Green at the head stays Verify's job. Deviation D4 in `UPSTREAM-DEVIATIONS.md`.

Backends map to pi providers: `vllm` → `vllm-hpzgx/<model>` (default `qwen`), `llamacpp` → `llamacpp-hpzgx/<model>` (default `flint`), `anthropic` → `anthropic/<model>` (`--model` required). Plan format, gates and launch flags in detail: `docs/harnesses/pi-agent-harness/ralph-on-pi.md`.

## 6. Retro — `/retro`

After a build, especially one that went sideways, run `/retro` in the same session (or point it at the ralph session log). It suggests changes to the agent's **environment**, not the code: mechanical mistakes become deterministic checks (e.g. in `scripts/check.sh` or a Verify block), judgement calls become coding standards, missing pointers go into `CLAUDE.md` / `ralph/prompt*.md`.

**Status 2026-12-07:** `/retro` is not in the pinned skill set (`mattpocock-skills = fe3b143`). Upstream has only a non-functional idea dump on the branch `stub/retro-skill`. Until it ships, Opus runs the stand-in below (register row D10). It borrows the stub's principles: propose, never apply; turn repeated judgement into checks; prune, not only add; don't promote one session's quirk to a rule.

**When:** after each merged ticket and at the end of a session.

**Inputs** (only what is new since the last Retro block in `agentic-workflow/tasks/todo.md`): `agentic-workflow/tasks/lessons.md`, the decision log in `docs/harnesses/sandbox.md`, the open `needs-triage` issues, and the run logs/review findings of the session.

**Steps:**

1. **Inbox:** every problem seen in the inputs has a `needs-triage` issue. Open the missing ones; merge duplicates (comment, close one).
2. **Determinism:** a mistake or judgement that recurred (twice, or once with an owner correction) becomes an issue for a check (`scripts/check.sh`, a gate, a Verify line, a preflight), not a new prose rule.
3. **Prune:** a lesson or note now covered by a check or a doc is removed or shortened; a lesson that belongs to another project moves out. Do it in a PR.
4. **Summary:** replace the Retro block at the top of `todo.md`: date, at most 5 bullets, each with its issue number, plus the open owner decisions.

**Limits:** confirmed facts go straight into the docs. New rules for `CLAUDE.md` or `ralph/prompt*.md` are proposed as `needs-triage` issues; the owner (or `/triage`) decides. `/triage` then turns accepted issues into `ready-for-agent` tickets.

## Codebase health — `/improve-codebase-architecture`

Not tied to a slice: run it whenever there is a spare moment. It surveys for deepening opportunities (shallow modules, tight coupling); picking one is a new idea that enters the main flow at step 1. `/codebase-design` is the bench for designing the chosen module.

---

## Diagnostic side-loop

When ralph (or you) hits a hard bug, drop into `/diagnosing-bugs` — tight feedback loop that goes red on this bug → minimise → hypothesise → instrument → fix → regression test. Result feeds back into the current issue, not a new one. Afterwards run `/retro` to ask what would have prevented the bug; if there is no good seam to lock it down, that is a job for `/improve-codebase-architecture`.

## What's missing / worth knowing

- `agentic-workflow/ralph/once.sh` runs `claude` with `--permission-mode acceptEdits` so the agent writes/edits without prompting, plus `--settings agentic-workflow/ralph/settings.ralph.json` (passed only if the file exists) — the allow-list of `git`/`gh`/`claude`/`scripts/check.sh` commands that keeps an AFK loop from stalling on permission prompts, with force-push denied. Make sure the issue scope is what you want before launching.
- `afk.sh` exits when `gh issue view <n>` reports `state == "CLOSED"`, or after `max-iters` (default 10). Ctrl-C otherwise.
- The script logs the resolved backend + model at start of each iteration: `ralph: backend=vllm model=qwen issue=#42`. Quick way to confirm routing.
- Local backends (`vllm` / `llamacpp`) require the HP-ZGX SSH tunnel to be up and the matching server running on port 8000 (one at a time). Diagnose with `check-vllm` (defined in `.devcontainer/claude-aliases.sh`). Ollama on HP-ZGX is retired; the former `ollama` backend is gone.
- Feedback gates are this plugin repo's own: `scripts/check.sh` (the `plugin.json` ↔ `skills/` drift guard, also `make check`) plus a `claude --plugin-dir .` load check. There is no unit-test framework; issues that touch the image or the dock step also need `make probe` / `make dock-e2e`.
- The kanban board is not wired into ralph — there is no `move-issue.sh` in this repo, so move cards by hand.
