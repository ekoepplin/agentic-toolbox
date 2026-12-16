# Handoff: work spec #77 without the owner (state 2026-12-13)

## Retro (2026-12-16, #202) — the owner reads this and `gh issue list --label needs-triage`

- Merged: PR #205 (#202: a bare `RALPH_BASE_REF=<branch>` pins to
  `refs/remotes/origin/<branch>`, not the clone's stale local branch; sha and
  local-only branch unchanged). #199's fix was the default; this was the
  explicit ref. Repo's open-issue list is empty again.
- **sprungjob#90 is blocked on infra, not code:** both runs finished green
  (qwen iter 1/2, self-review clean, verify green, branch pushed at `1fb89f8`)
  and exit 2 came from an Opus **429** on the hidden-check call — #175's path
  working as designed. Opus stayed 429 for ~10 min of probing, even a "say ok"
  prompt. **Continue = rerun `sandbox.sh ekoepplin/sprungjob 90` when Opus
  answers**; the build side needs no redo.
- **Traps re-confirmed while testing:** the test's `sync` invocation needs the
  `\"\$(...)\")` quoting (single quotes make the inner shell echo the script
  text instead of running it); `sync()` prints the clone's **dir**, so a case
  must assert the clone's HEAD afterwards, not the captured output; the
  remote-tracking rewrite is `refs/remotes/**origin**/$ref`, and the first
  attempt at `refs/remotes/$ref` silently did nothing.


## Retro (2026-12-16, #95 follow-ups + #199) — the owner reads this and `gh issue list --label needs-triage`

- Merged: PR #200 (run records: the real build model, and a killed run's signal) and PR #203 (#199: base
  scripts default to `origin/<default>`, not `HEAD`).
- **#200:** `build_model` is now read back from pi-once.sh's `backend=… model=…` log line (`vllm-hpzgx/qwen:high`,
  not the driver's `qwen`). A TERM/INT/HUP records 143/130/129 at once. It used to record `exit: 0`: bash
  died and the EXIT trap saw the last command's status. A plain trap would wait for the foreground `sbx exec`,
  so `phase()` now runs it in the background and waits on it. Checked live: a backgrounded `sbx exec` keeps output
  and exit code. SIGKILL leaves no record (documented).
- **#199 was my #176 fix only half done**, and I had seen the symptom (`base scripts at a2206b1` on #166) and
  written it off. With `RALPH_BASE_REF` unset, the driver pinned to `HEAD`, a no-op in a kept clone. Live, the
  Opus sandbox's base clone was at `c6f29e2`, hours stale; the fix moved it to `730670a`. The #176 test missed it
  because its fixture clone was made after both pushes, so its local `master` was already current. **Lesson:
  a fixture must have the stale state the bug needs, not a convenient fresh one; and an odd sha in a log is a
  bug until shown otherwise.**
- **Collision:** another session (same bot) had already opened PR #201 for #199 at 06:24; I merged #203 without
  checking open PRs first. I commented on #201 and left it, and #202 (its follow-up: `RALPH_BASE_REF=<branch>`
  pins to a stale local branch) open for that session. **Before picking a ticket, check `gh pr list` for an open
  PR on it.**
- Open: #202 (owned by the other session), PR #201 (conflicts with master now).


## Retro (2026-12-16, #108 shipped, spec #77 closed) — the owner reads this and `gh issue list --label needs-triage`

- Merged: **#108** (PR #197, `orchestrate.sh`). **Spec #77 is closed**: all 17 sub-issues are done. **No open
  issues remain.**
- **The previous retro's diagnosis of #108 was wrong.** The 75-minute spin was never in committed code.
  `test-orchestrate.sh` passes on `13a9dbe` (the code at the time of the spin) and on `50a2569`, on the Mac and in the
  Linux build sandbox. What spun was qwen's uncommitted, mid-iteration-2 edit. `50a2569` closes the gap that edit was
  working on (a failed `gh pr merge` now marks the ticket handled), and every `handle` path now marks it.
  **Lesson: before fixing what a log shows, pin down which code produced it.** The reflog timestamps settled
  this in one command; the stub experiments of the last batch never could.
- **What did ship as a guard:** a watchdog in `test-orchestrate.sh`'s `run_orch`. A looping run now fails the case
  after `ORCH_TEST_LIMIT` s instead of hanging the sandbox. Checked against a script that never exits: 11 of 11
  cases fail. Two traps on the way, both fixed: the dog raced its own `touch` against `wait`, and an orphaned `sleep`
  held the test's stdout open, which stretched a 3 s run to 64 s.
- **The Opus judge never ran on #108.** I reviewed it against its 7 ACs by hand (case map in PR #197). AC1 is
  proved against fake `gh` only; the first real `orchestrate.sh` run on a spec is the live check.
- **Follow-ups worth a ticket** (unfiled, small): `build_model` records `qwen` instead of `vllm-hpzgx/qwen`, so
  the run report cannot compare models; a SIGKILLed run records `exit: 0`.


## Retro (2026-12-16, closing out: #108 not shipped) — the owner reads this and `gh issue list --label needs-triage`

- **Nothing merged this batch, and that is the finding.** #108 is the last runnable ticket in the queue and I
  stopped short of shipping it.
- **I could not reproduce the infinite loop, so I did not ship a fix for it.** A bounded `ORCH_START_RETRIES`
  changed nothing under any stub I built — launcher exiting 1, 2, 3 or 7, the unfixed code behaved identically.
  Shipping it would have been a speculative fix for a failure mode I never observed.
- **What is established:** the spin's signature (169,172 `starting o/r#1` lines with no `handle` between them)
  means the ticket never entered `running` *and* was never marked handled. Only `start` failing between
  `echo $! > pid` and `running="$running $n"` does that. And `test-orchestrate.sh`'s own stub already carries
  `[ "$k" -le 10 ] || exit 9` — "a runaway restart loop must fail the test, not hang it" — so #108's author knew
  the shape and guarded the test, not the script.
- **The next move is to reproduce it for real**, not in a stub: `orchestrate.sh` against `o/r` with a
  `sandbox.sh` that is executable but fails inside `sync`, watching `running`/`handled`. Then the fix is one
  line in `start`, or the ticket's evidence is wrong.
- **The work is not lost.** #108's three commits sit in the build sandbox at
  `/home/agent/.cache/ralph/ekoepplin-agentic-toolbox/issue-108`, branch `ralph/issue-108`, head `50a2569`
  (898-line patch recovered). No PR: the ticket is `needs-triage`, its ACs are unmet, and shipping it on a guess
  about the loop is worse than leaving it.
- **Queue state then:** #108 (`needs-triage`) and #77 (the parent spec, not runnable). Everything else is closed —
  #176, #175, #95 + follow-up, #99, #166, #168, #184, #185, #186, #189, #177.
- **The shape of the sessions, for the record:** five tickets were shipped by ralph itself (#175, #99, #166,
  #184, #185) and six by hand (#176, #95 follow-up, #189, #186, #177, and the retros). The hand-written ones are
  the ones whose tests needed a sandbox or a real model call; the loop shipped the ones it could verify itself.


## Retro (2026-12-16, fourth batch: #186, #177) — the owner reads this and `gh issue list --label needs-triage`

- Merged, both by hand rather than through the loop: **#186** (PR #193 — a split parent takes `needs-triage`
  and loses `ready-for-agent`) and **#177** (PR #194 — the hidden-check section is found wherever it sits).
- **#177 was the last of the queue that the loop itself could not fix**, and it was a one-line asymmetry: the
  review gate has always taken the last `RALPH-REVIEW:` line wherever it appears, while the hidden-check gate
  demanded the heading alone. Prose around the section is now tolerated, an indented heading too, and two
  sections still fail because the loop cannot pick one.
- **AC2 was checked against the real model, not stubs** — the ticket's own repro run three times, 3 of 3 valid
  sections, plus a multi-hundred-char AC command coming back as one valid one-line command. That is the first
  ticket in this queue whose acceptance criteria asked for a live model check, and it is worth keeping as the
  pattern: a prompt bug is not proved by a stub.
- **#186 chose `needs-triage` over a new label** on purpose: `docs/agents/triage-labels.md` is a closed
  vocabulary of five roles, and "container" is not one of them. `needs-triage` is the one that means "not for
  an agent yet". The relabelling is best-effort, the same rule as #95's recording.
- **A lesson from the #177 test**: `ralph_strip_hidden` drops everything from the heading on, including prose
  after the block. I first asserted the opposite and burned three test cycles. It is correct as written — a
  ticket body has nothing after its Hidden checks section — so the test moved the marker before the section.
- Open backlog: **#108** (stuck in the infinite loop, `needs-triage`, evidence on the ticket) and #77 (the
  parent spec, not runnable). Everything else this queue held is closed.


## Retro (2026-12-16, third batch: #185, #189, #108) — the owner reads this and `gh issue list --label needs-triage`

- Merged: **#185** (PR #191 — grill wired into `sandbox.sh`; #168 and #184's children both landed, so the
  spec's grill work is done), **#189** (PR #190 — `column(1)` is not in the DHI sandbox image; found by refine
  while planning #185, fixed by me).
- **#189 was mine.** #95's `report` piped into `column -t`, which is Debian's `bsdextrautils` and is absent
  from the sandbox image, so `test-run-record.sh` failed on a clean master there. #185's Verify had to shim a
  `cat` named `column` to get past it. The report now writes raw TSV and formats only when `column` is on PATH;
  the test runs the report on a minimal PATH and fails on master. **A test that only runs on the Mac does not
  guard the sandbox.**
- **#185's first failure was the hidden check, not the code.** Two review rounds with `AC3: FAILED`, handed to
  the owner — and all three named suites passed on that exact commit, on my machine and in the sandbox. The
  judge invented a criterion the AC does not carry (#177's family). On the rebuild after the plan changed, the
  same ticket went green first iteration. Comment left on #185.
- **#108 is stuck and is now `needs-triage`.** Iteration 2 spun for 75 minutes at 52% CPU: `test-orchestrate.sh`
  ran the real `orchestrate.sh o/r 10` against its stub `gh`, `start 1` failed, and the `while :; do` loop at
  `orchestrate.sh:308` re-started it forever — 169,172 identical `orchestrate: starting o/r#1` lines before I
  killed it. A ticket that cannot start never leaves `queue`. Evidence and both fixes are on the ticket.
- **A SIGKILL records `exit: 0`.** The killed #108 run left `{"exit":0,"iterations":0,"pr":""}`. The green fix
  keeps it out of the rate, but the field is still a lie; a `TERM`/`INT` trap recording 130/143 would fix it.
- **Two more things worth keeping:** #166's self-review has now fired on two tickets and produced findings on
  one (missing trailing newlines, fixed in the same run); and refine keeps refusing to copy a ticket's `/skill:`
  prompt reference even when the ticket asks for one.
- Open backlog: **#108** (stuck, `needs-triage` — the loop fix and the test fix are on the ticket), **#186**,
  **#177**, #77 (the parent spec, not runnable).

## Retro (2026-12-15, second batch: #99, #166, #168→#184) — the owner reads this and `gh issue list --label needs-triage`

- Merged: **#99** (PR #182, first iteration), **#166** (PR #183, first iteration), **#184** (PR #187, second
  iteration). Every one of them was **built by ralph** — no hand-written code in this batch.
- **#99 needed no resume.** Its plan was stamped at `a2206b1` and no planned file had moved, so the launcher's
  new `check` phase found it usable and skipped refine — AC1 exercised on a real ticket for the first time.
- **#166 (the Qwen self-review) paid for itself in the very next run.** On #184 it returned `findings` after
  iteration 1 (three new files missing trailing newlines), qwen fixed them, iteration 2 was clean. That is the
  pre-filter catching a cheap mistake before the Opus judge instead of after.
- **Refine chose the right prompt for #166 on its own.** The ticket asked for `/skill:code-review` *by
  reference*; the stamped plan used `prompt-review.md` (the pasted skill from #167) instead. Worth keeping in
  mind when reading old tickets: their prompts may be inert, and refine has learned not to copy them.
- **#168 was split, not built** (exit 2, plan over the size limit) into #184 (script half, done) and #185
  (wiring it into `sandbox.sh`, open). The split linked and commented correctly.
- **Filed #186:** a split parent keeps `ready-for-agent`, so the next run would refine it a second time. The
  children are the runnable units; the parent needs a container label. Best-effort labeling, exit code
  unchanged.
- **#95's report is now trustworthy** (the green fix, PR #180): 9 records, 4 green, and the four non-green are
  exactly the two killed #99 runs and the #168/#184 splits.
- Open backlog then: **#185** (wire grill into `sandbox.sh`; #184's `grill.sh` and `RALPH_REFINE_STAMP=0` are ready
  for it), #108, #186, #177 (hidden-check judge on contract tickets — it is `needs-triage`, and #175 made the
  failure at least legible), #77 (the parent spec, not runnable).

## Retro (2026-12-15, #176 + #175 + #95 follow-up) — the owner reads this and `gh issue list --label needs-triage`

- Merged, one ticket at a time: **#176** (PR #178, `8b912e7`), **#175** (PR #179, built *by ralph itself* —
  see below), the #95 follow-up (PR #180, `c65de56`). #99 is still open: its judge never ran.
- **#176 was the enabler.** A kept sandbox clone sits on a detached HEAD, so `sync`'s `git fetch` never moved
  it: every phase ran the scripts of a commit days old. `sync` now pins the clone to the ref the run asked for,
  the target clone to `origin/<default branch>`, and `pi-afk.sh` refuses an unknown `RALPH_PHASE` instead of
  falling through to the full loop. The refusal is written out in `pi-afk.sh`, not delegated to `lib.sh`, so an
  old `lib.sh` cannot defeat it. MATT-WORKFLOW §5 now says `sandbox.sh` is the only entry point.
- **First real ralph run, and it worked end to end:** #175 went refine → build → judge → PR #179 in 604 s with
  no owner involvement. The stamped plan was followed exactly; the diff is the plan's four files. The launcher
  path is now proven, which is the thing #176 was blocking.
- **#175 was built by ralph, not by hand** — the first ticket in this repo the loop shipped itself, after the
  judge-safety fix landed. Judge: `ralph_opus_hidden` distinguishes a failed model call (exit 2, retryable) from
  a well-formed answer with no valid section (exit 5), and keeps the raw answer plus pi stderr in
  `$STATE/hidden.raw`, which `sandbox.sh` never carries to the build sandbox.
- **#95's report was wrong on its first real data** and the fix is small: `green` counted `exit == 0`, so two
  killed #99 runs counted as wins and the table read 3 of 3 green with `hidden red` at 0%. Green is now exit 0
  *and* a PR. **Lesson:** a metric that has never seen data has not been tested. Every number in that table was
  plausible; one of them was a lie.
- **Still open, and it is the comparison #95 exists for:** `build_model` is recorded as `qwen` while the real
  model string is `vllm-hpzgx/qwen` (resolved inside `pi-once.sh`), so the per-build-model table cannot tell
  `qwen` from `qwen:high`. The driver, not `report`, has to record what the build actually ran.
- Open backlog then: **#99** (branch `ralph/issue-99` at `28408ed`, Verify green, judge never ran — resume it with
  `agentic-workflow/ralph/sandbox.sh ekoepplin/agentic-toolbox 99`; do **not** run `pi-afk.sh` by hand in a
  sandbox, see MATT-WORKFLOW §5), #108, #166, #168.

## Retro (2026-12-13, #95) — the owner reads this and `gh issue list --label needs-triage`

- Merged: #95 (PR #173, `3dcfc24`). Every launcher run now leaves one JSON record in
  `~/.cache/ralph/runs.jsonl` and comments the same summary on the ticket; `agentic-workflow/ralph/run-record.sh
  report <log>` prints the table. The driver writes it once, on every exit path.
- **The counts come back from the run's own log**, not from the loop: pi-afk.sh's
  `green after iter <n>`, the driver's `── judge in` line and `hidden checks red on <sha>`. Two consequences the
  tests now pin rather than hide: after a re-refine the record holds the iterations of the *last* build, and a
  split found by the re-refine leaves `refine_attempts` at 1 because the run ends before that refine counts.
- `owner_rework` is deliberately not written by the loop — it is the one field that needs a human after the
  merge, so it stays out of the record until someone adds it.
- Not verified against a real model: Opus is still 429 in the sandbox for the whole session, so no ralph run
  started. The first real run's record is the actual check; the log will be empty until then.
- **jq traps worth remembering** (cost most of this ticket): `jq -s` slurps JSONL into one array, `join` on a
  nested array fails, a filter passed as a jq argument is evaluated against the *caller's* input (so `rate($sel)`
  silently indexed the wrong thing), and an apostrophe inside a single-quoted jq filter closes it. Prefer inline
  arithmetic in defs over filter-valued parameters.
- Open backlog then: #99 (branch pushed, judge blocked on quota), #108, #166, #168. *(Superseded by the
  2026-12-15 retro above: #95 landed, and its report needed one follow-up fix.)*

## Retro (2026-12-13, #167) — the owner reads this and `gh issue list --label needs-triage`

- Merged: #167 (PR #171, `9e927c9`). The Opus review no longer sends `/skill:code-review` as text.
  `ralph_review` reads the new `agentic-workflow/ralph/prompt-review.md`: the code-review skill's method pasted
  from the pinned ref (`fe3b143`), plus three harness rules replacing what the skill would ask the user (the
  fixed point is `origin/<default>...HEAD`, the spec is the ticket, nothing is ever asked). Opus has no sub-agent
  tool, so it works Standards before Spec itself. `test-review-prompt.sh` is the new gate.
- **The paste is a copy, not a link:** every `skills.lock` bump must re-paste `prompt-review.md`. That is now
  step 3 of the bump checklist in `agentic-workflow/UPSTREAM-DEVIATIONS.md`, and row D5 records the deviation.
  This walks back ADR 0006's "prompts reference, never copy" — the exception is a prompt that runs where the
  skill cannot be loaded.
- #166 (Qwen self-review) can now build on a real skill structure; its prompt still needs the same paste, since
  `/skill:code-review` would be inert there too.
- Not verified against a real model: the sandbox Opus probe returned 429 for the whole session, so no ralph run
  was started. The change is prompt text plus a file read, covered by the stub tests; the next real run's review
  output should now carry `## Standards` and `## Spec` sections.
- Open backlog then: #95, #99 (branch pushed, judge blocked on quota), #108, #166, #168.

Open owner decisions: none.

## Retro (2026-12-13) — the owner reads this and `gh issue list --label needs-triage`

- Merged today: #148 (128 KiB prompts, PR #148), #150 (e2e gotcha), #156 (#146 create race + #122 probe error), #157 (todo handoff), #159 (GLOSSARY + ralph-on-pi two sandboxes), #160 (#158 test-long-prompt Mac fix), #161 (#147 hidden-check hints + fresh branch), #162 (#112 docs), #163 (docs: push before judge), #164 (#143 TDD prompts + docs), #165 (pi-mirror-host-models).
- Closed: #85, #86, #94, #96, #151, #153 (not planned / overtaken / done).
- #147 fixed the hidden-check feedback: Opus writes one hint line per failing criterion (never the command), and a changed plan drops the branch. Both doc tickets (#112, #143) that had failed twice now passed on Qwen's first iteration.
- #143 added the TDD contract: refine plans a committed test at an agreed seam for every behavioural AC, Qwen commits the failing test first, and `ralph_red_green` checks each new test fails on base + test alone.
- **Critical finding:** the code-review skill is NOT loaded in the sandbox. `.agents/skills/` is gitignored, `~/.agents/` is empty in the sandbox. Pi only expands `/skill:` for skills on disk. So `/skill:code-review` in the review prompt is just text Opus sees and improvises from. The review works because Opus is smart, not because the skill's two-axis structure is followed. This affects #166, #167, #168.
- Filed #166 (Qwen self-review pass), #167 (paste the code-review skill into the review prompt), #168 (grill phase: Opus stress-tests the plan for unstated assumptions before build).
- #99 (skip refine when the plan is usable) ran but hit Opus 429 at the judge phase. The branch `ralph/issue-99` is pushed at `28408ed`, Verify green. Resume it with `agentic-workflow/ralph/sandbox.sh ekoepplin/agentic-toolbox 99` (see the 2026-12-15 retro; the `sbx exec … pi-afk.sh` command written here earlier was withdrawn by #176).
- Opus quota recovered around 17:20 UTC after ~45 minutes of 429s. The earlier outage (16:36–17:22) blocked #99's judge and three other runs.

Open owner decisions: none.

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

```
Continue the ralph backlog (spec #77). Read the Retro block above, then
`gh issue list --state open --label ready-for-agent`. Pick the next unblocked
ticket, run `agentic-workflow/ralph/sandbox.sh ekoepplin/agentic-toolbox <N>`,
review the PR, merge as datadidact-bot, run the retro, and update this file.
```

## Current state (2026-12-13)

**Master:** `3dcfc24` (Merge pull request #173 from ekoepplin/ralph/issue-95).

**Open issues (all `ready-for-agent`):**
- #77 (parent spec)
- ~~#95 (record each ralph run)~~ — merged, PR #173
- #99 (skip refine when the plan is usable) — **partially done**, branch `ralph/issue-99` at `28408ed`, Verify green, judge blocked by Opus 429
- #108 (orchestrator: work a spec's tickets to done)
- #166 (Qwen self-review pass in the build sandbox)
- ~~#167 (paste the code-review skill into the review prompt)~~ — merged, PR #171
- #168 (grill phase: Opus stress-tests the plan before build)

**Remote branches:**
- `origin/master` (the only protected branch)
- `origin/ralph/issue-99` (partially done, judge blocked)
- `origin/ralph/issue-147` (merged via PR #161)
- `origin/docs/push-before-judge` (merged via PR #163)
- `origin/fix/158-long-prompt-mac` (merged via PR #160)
- `origin/pi-mirror-host-models` (merged via PR #165)

**Sandboxes (both running, detached):**
- `ralph-ekoepplin-agentic-toolbox` (Opus: refine, hidden checks, review)
- `ralph-ekoepplin-agentic-toolbox-build` (Qwen: implement)

**Opus quota:** recovered around 17:20 UTC on 2026-12-13 after ~45 minutes of 429s. The earlier outage blocked #99's judge and three other runs.

**Critical finding:** the code-review skill is NOT loaded in the sandbox. `.agents/skills/` is gitignored, `~/.agents/` is empty in the sandbox. Pi only expands `/skill:` for skills on disk. So `/skill:code-review` in the review prompt is just text Opus sees and improvises from. The review works because Opus is smart, not because the skill's two-axis structure is followed. This affects #166, #167, #168. **#167 fixed the Opus review** (`prompt-review.md` carries the skill text); #166 and #168 still reference skills that are not on disk.

## Next steps

1. **#99 (resume the judge):** the branch is pushed, Verify green. Resume it through the launcher:
   ```bash
   agentic-workflow/ralph/sandbox.sh ekoepplin/agentic-toolbox 99
   ```
   **Not** by hand in the sandbox: the old note here said
   `sbx exec … RALPH_PHASE=judge … pi-afk.sh 99`, which ran a kept clone's 8-day-old script, ignored the phase and
   started qwen in the Opus sandbox (#176). That command is withdrawn.

2. ~~**#167 (paste the code-review skill)**~~ — done and merged (PR #171), implemented directly rather than through a sandbox run: it is prompt text and a file read, with no model calls in its tests.

3. **#166 (Qwen self-review):** needs the same paste for its own prompt (`/skill:code-review` is inert in the build sandbox too); `prompt-review.md` is now the model for how to do it. Run after #167.

4. **#168 (grill phase):** new capability, not a fix. Run after #167 and #166.

5. **#108 (orchestrator):** the big one. It turns the manual orchestration into a script. Run after #99.

6. **#95 (record each run):** independent, can run anytime.

## Known rough edges

- **Opus quota:** 429 storms block refine, hidden checks, and review. The e2e model probes also fail during a 429 storm. Check quota before starting a run: `sbx exec ralph-ekoepplin-agentic-toolbox bash -c 'timeout 60 pi -p --model anthropic/claude-opus-5-5 --no-tools --no-session "Say ready" 2>&1 | grep -v -e UNDICI -e trace-warn | tail -1'`. If it returns 429, wait.
- **test-long-prompt.sh:** fixed on the Mac (#160, PR #160). It now finds the AC line by its marker and compares in bash, not with grep on the 200 KiB line.
- **Skills not loaded:** the sandbox has no skills on disk. All skill references in prompts (`/skill:code-review`, `/skill:tdd`, `/skill:grilling`) are just text. The model improvises. #167 and #166 fix this by pasting the SKILL.md content.
