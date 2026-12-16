# UPSTREAM-DEVIATIONS.md

Where this repo's agentic workflow deviates from the vendored **mattpocock-skills** (pinned in `.devcontainer/skills.lock`). The rule (`docs/adr/0006-matt-skills-stay-the-source.md`): Matt's skills are the source; we deviate only in the harness, and every deviation gets a row here. Our prompts **reference** a vendored skill (`/skill:tdd`) instead of restating it, so an upstream change reaches us without an edit. The one exception is a prompt that runs where the skill cannot be loaded: `ralph/prompt-review.md` pastes the `code-review` skill (#167, row D5).

Pinned upstream: `mattpocock-skills = fe3b143` (update this line on every bump).

## Register

| # | Area | Upstream (Matt) | Ours | Why | To return to upstream | Ref |
|---|---|---|---|---|---|---|
| D1 | Implement | `/implement` (one ticket, fresh context) or `/implement-spec` (subagents, integration branch), interactive | `ralph/` loop: `refine.sh` → `pi-afk.sh`, unattended, one named ticket per run, PR on green; `sandbox.sh` never merges, `orchestrate.sh` merges a spec's tickets after the merge gate | The implementer is a weaker local model (qwen) running AFK; the harness, not the model, decides "green" | If a strong model implements interactively: use `/implement` as is | MATT-WORKFLOW §5 |
| D2 | Plan | Tickets from `/to-tickets` are the contract | Opus adds `## Execution plan` (files block) + `## Verify` (tagged commands) to the ticket, gated by a script and stamped (hash); qwen can't change it | qwen follows a literal plan; the gates prove each AC check is red on the base | Drop with D1 | ralph-on-pi.md → Refine |
| D3 | Implement prompt | `/implement` skill text | `ralph/prompt-pi.md` (own text: plan steps, Verify, staging discipline, no push) | Harness rules qwen must follow | Reduce to `/skill:implement` + harness rules only | #96 |
| D4 | TDD | `tdd` skill: failing test first at agreed seams, tests stay in the repo | Refine plans a committed test at an agreed seam for each behavioural AC; qwen gets `/skill:tdd` by reference and commits the failing test before the implementation; **ours:** `ralph_red_green` checks each new planned test file fails on base + test alone (skipped when none is planned); green at the head stays Verify's job | A weak model can write tests that pass by construction | Drop the red → green gate if review reliably catches tautological tests | #94, #142, #143 |
| D5 | Review | `code-review` skill, run by the implementer after committing | Opus reviews qwen's diff (read-only) with the skill's method **pasted into `ralph/prompt-review.md`** — the sandbox has no skill files, so `/skill:` would be inert text (#167); re-paste on every `skills.lock` bump after a green Verify and green hidden checks, before the PR; **ours:** verdict line `RALPH-REVIEW: pass` or `RALPH-REVIEW: fail`, `fail` → feedback to qwen, still `fail` after 2 review rounds (2-round limit) → `ready-for-human`; no verdict → exit 5 | The implementer reviewing its own work adds little signal for a weak model | Let the implementer run `code-review` itself (upstream) when the implementer is strong | #110 |
| D6 | Hidden checks | none | Opus writes 1–3 checks as a `## Hidden checks` section after a green Verify, from the acceptance criteria at the base, into a temp file qwen never sees (`--no-session`); run at the branch head, red counts as a review fail, feedback names the criterion (plus an Opus hint), never the command; refine no longer writes them | Guards against optimising for the known checks | Drop if review alone catches gaming | #109, #119 |
| D7 | Escalation | none (interactive) | red after the last iteration → one Opus re-refine → still red → `ready-for-human`; Opus never implements | Owner rule: qwen implements, Opus thinks and judges | Drop with D1 | #79 |
| D8 | Where it runs | not specified | Sandbox (sbx microVM, no Mac folder), started by `ralph/sandbox.sh` | Isolation for AFK runs | none needed: environment, not workflow | ADR 0005 |
| D9 | Run records | none | `ralph/run-record.sh`: one JSON line per launcher run in `~/.cache/ralph/runs.jsonl` plus the same summary as a ticket comment; `run-record.sh report` prints the table. Best effort — a recording failure never changes the run's exit code | Judge qwen over time | Drop when no longer needed | #95 |
| D10 | Retro | `/retro` planned, but only a non-functional stub (`stub/retro-skill`), not in the pinned set | Manual Opus stand-in: inbox → determinism → prune → summary in `todo.md`, proposals as `needs-triage` issues | The skill doesn't exist yet; insights were scattered over lessons, logs and issues | Use `/retro` as soon as it ships in a pinned ref | MATT-WORKFLOW §6 |

Not deviations: grill, prototype, spec, tickets, triage and `/improve-codebase-architecture` run as upstream skills, unchanged (MATT-WORKFLOW §1–4, §6).

## On every upstream bump (`skills.lock`)

1. Read the upstream diff between the pinned ref and the new one (`git -C .agents/skills/mattpocock-skills log --stat <old>..<new>`), above all `implement`, `implement-spec`, `tdd`, `code-review`, `to-tickets`, `triage`.
2. Walk the register: for each row, does upstream now cover it? Then drop or shrink the deviation (its "To return to upstream" column) in the same PR or a follow-up ticket.
3. Check that skills we reference by name (`tdd`, `code-review`, `implement`) still exist under that name; rename references if upstream renamed them. Re-paste `ralph/prompt-review.md` from the new ref's `code-review/SKILL.md` (it is a copy, so it does not move on its own).
4. Update the "Pinned upstream" line above and MATT-WORKFLOW if the flow changed.
