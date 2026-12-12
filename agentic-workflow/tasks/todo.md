# Handoff: work spec #77 without the owner (state 2026-12-11)

## Retro (2026-12-11) — the owner reads this and `gh issue list --label needs-triage`

- Merged today: #149 (two sandboxes, qwen without Anthropic), #146 (create race), #122 (probe
  error), #129 (128 KiB prompts, PR #148), plus the #77 story update.
- #149 was a real hole, not a theory: the proxy injects the owner's Anthropic login into *any*
  request (curl with no auth got 200), so hiding pi's `auth.json` kept nothing from qwen. In the
  #129 run qwen called Opus ~7 times to regenerate the hidden checks. Only network policy
  separates the two; a sandbox-scoped deny overrides the global allow.
- The e2e failure earlier today was a busy sandbox, not a broken setup: the run overlapped the
  #129 ralph run. Run `make sandbox-e2e` only while no ralph run is active.
- Blocked on Opus quota (429): #147, #112, #143, and any run needing refine or review.
  Open backlog then: #108, #99, #95, #94/#86 (parents).
- Known rough edge: `test-long-prompt.sh` fails on the Mac (BSD grep OOM on its 200 KiB payload),
  passes under the sandbox's GNU grep. Worth its own ticket.

Open owner decisions: none.

## Retro (2026-12-07, end of shift)

- Merged then: #109, #119, #110, #113, #114 (PRs #118, #126, #128, #136, #139).
- #114's hidden-check red was real (AC3: inherit parent's blockers unconditionally); qwen
  self-fixed it in iteration 2 — the mechanism caught a spec misread, not a false alarm.
  Earlier guess of "false alarm" was wrong.
- Quota 429s still limit Opus use; #131 (transport failure = plan rejection, no back-off) is
  the fix. Sessions leak: refine and review `pi -a` runs write session files readable by qwen
  (hidden checks already `--no-session`).
- Inbox then (all since merged): #122 (e2e hides pi's stderr), #129 (128 KiB prompt limit),
  #130 (verdict parser vs Markdown), #131 (429 back-off / infra error).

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
4. [ ] #112 docs for #109/#119/#110 (2026-12-07 run died on an Anthropic 429 before the plan; #131/#113; repeat the run); then close #86 and #85
   (#85: Opus reviewed and merged instead of the owner; voice start was
   delegated), run `/skill:retro`
5. [ ] #113 stop with an infra error when the model is unreachable (blocked by Opus quota; blocked by #131 in spirit)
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
