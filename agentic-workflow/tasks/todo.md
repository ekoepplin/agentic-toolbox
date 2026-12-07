# Handoff: work spec #77 without the owner (state 2026-12-07)

## Retro (2026-12-07, after #119) — the owner reads this and `gh issue list --label needs-triage`

- #109 (PR #118) and #119 (PR #126) merged, one qwen iteration each. Hidden checks are now
  written by Opus only after a green Verify and deleted after the run (approach A, decided by
  the agent under the owner's delegation; B on the Mac and C root-only file rejected).
- Review of #126 found a second leak: `pi -p` stores sessions under `~/.pi/agent/sessions`,
  readable by qwen; fixed with `--no-session` (59ac324), documented in `docs/harnesses/sandbox.md`.
- Watch: Opus writes hidden checks from the acceptance criteria only, so it guesses interfaces
  (for #110 it hedged between two call signatures). If a run goes red on a hidden check while
  the behaviour is right, open an issue (false red); not seen yet.
- Still in the inbox: #122 (sandbox-e2e hides pi's stderr). Model/colima not starting after a
  reboot is documented; the loop failing fast is #113.
- Mechanism: one inbox (`needs-triage`) + this block (CLAUDE.md §6, MATT-WORKFLOW §6, D10);
  dlt entries removed from `lessons.md`.

Open owner decisions: none.

GitHub issues are the source of truth; this file only says where to pick up.
Background: `docs/harnesses/sandbox.md` (decision log),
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
2. [x] #119 hidden checks out of qwen's reach: merged 2026-12-07 (PR #126, approach A).
3. [ ] #110 Opus review stage (unblocked)
4. [ ] #112 docs for #109/#119/#110 (blocked by #110); then close #86 and #85
   (#85: Opus reviewed and merged instead of the owner; voice start was
   delegated), run `/skill:retro`
5. [ ] #113 stop with an infra error when the model is unreachable
6. [ ] #114 refine links split children (sub-issue + blockers). Until it lands,
   link split children by hand: `docs/agents/issue-tracker.md`
7. [ ] #94 TDD, #98 parallel runs, then #96 (after #94), #99 (after #98),
   #95 (after #86), #108 orchestrator script (after #86, #98, #113, #114)

One run at a time until #98 is merged (Opus subscription throttles parallel
refines; runs share the base checkout).

## On another Mac

The sandbox and its sbx setup are per machine. On a new Mac, first do the
one-time setup in `docs/harnesses/sandbox.md` (sbx login, policy, bot token
secret, Anthropic OAuth login, HP-ZGX tunnel on `localhost:8000`), then
`make sandbox-e2e` must be green before the first run.
