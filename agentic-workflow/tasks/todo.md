# Handoff: work spec #77 without the owner (state 2026-12-07)

## Retro (2026-12-07) — the owner reads this and `gh issue list --label needs-triage`

First retro with the stand-in process (MATT-WORKFLOW §6, register D10).

- #109 merged (PR #118) in one qwen iteration; review found the hidden checks are hidden from
  the mission only → #119.
- The run was blocked for hours because the model container (`restart=no`) and colima don't
  start after a reboot. The docs now say so (`docs/harnesses/sandbox.md` setup steps 0 and 5);
  the loop failing fast instead of escalating is #113.
- `make sandbox-e2e` failed twice with no visible cause, since the pi probes drop stderr → #122.
- `/retro` doesn't exist upstream yet (only a stub) → stand-in process, D10.
- `lessons.md` now holds only agent-behaviour rules; its header claimed "most recent at top",
  but entries are appended at the bottom (fixed).

Decided 2026-12-07: hidden checks must be out of qwen's reach (#119 before #110); the dlt
entries in `lessons.md` are deleted.

#119 approach A (decided by the agent, owner delegates open points 2026-12-07): Opus writes the checks only after qwen's Verify is green,
   from the acceptance criteria without the diff, runs them and deletes them; drops #109's
   refine/plan-gate/issue-body parts. Rejected: B on the Mac (breaks the mountless sandbox),
   C root-only file in the sandbox (fragile if `agent` has sudo).

GitHub issues are the source of truth; this file only says where to pick up.
Background: `docs/harnesses/sandbox.md` (decision log, last row 2026-12-06),
`agentic-workflow/UPSTREAM-DEVIATIONS.md`, spec #77.

## Mode

Owner decision 2026-12-06 (PR #111): the owner is out of the loop. An
interactive Opus session orchestrates: picks the next unblocked sub-issue of
#77, runs `agentic-workflow/ralph/sandbox.sh ekoepplin/agentic-toolbox <N>`,
reviews the PR (`/skill:code-review`, scan for gamed Verify checks as in PR
#103, behaviour test with a scratch ticket in the sandbox), merges as
`datadidact-bot` (`gh pr merge <n> --merge --admin --delete-branch`), runs the
retro (MATT-WORKFLOW §6: inbox, determinism, prune, Retro block above), next.
Call the owner only when a ticket stays stuck or there is no clear recommendation;
otherwise decide with the recommendation, record it, merge.
#108 turns this into a script.

Start prompt for a new session:

> Read agentic-workflow/tasks/todo.md and continue as the orchestrator for #77.

## Before a run

No blocker (2026-12-07): the Mac mini's one-time sbx setup is done and
`make sandbox-e2e` is green. Before each run check: `colima status`, and
`start-local-setup --status` shows `port 8000 healthy (model: qwen)`; if not,
`colima start` / `start-local-setup --qwen4`. SSH to the ZGX being up does not
mean the model is served (container has `restart=no`).

## Next, in order

1. [x] #109 hidden checks: merged 2026-12-07 (PR #118, one qwen iteration).
   Review finding: qwen can still read the checks via `gh issue view` and
   `$STATE/plan.md` -> #119 (needs-triage, owner question).
2. [ ] #110 Opus review stage (unblocked; consider #119 first: it decides
   whether the review may treat hidden checks as an anti-gaming signal)
3. [ ] #112 docs for #109/#110 (blocked by #110); then close #86 and #85
   (#85: Opus reviewed and merged instead of the owner; voice start was
   delegated), run `/skill:retro`
4. [ ] #113 stop with an infra error when the model is unreachable
5. [ ] #114 refine links split children (sub-issue + blockers). Until it lands,
   link split children by hand: `docs/agents/issue-tracker.md`
6. [ ] #94 TDD, #98 parallel runs, then #96 (after #94), #99 (after #98),
   #95 (after #86), #108 orchestrator script (after #86, #98, #113, #114)

One run at a time until #98 is merged (Opus subscription throttles parallel
refines; runs share the base checkout).

## On another Mac

The sandbox and its sbx setup are per machine. On a new Mac, first do the
one-time setup in `docs/harnesses/sandbox.md` (sbx login, policy, bot token
secret, Anthropic OAuth login, HP-ZGX tunnel on `localhost:8000`), then
`make sandbox-e2e` must be green before the first run.
