# GRILL

You stress-test ONE refined, **unstamped** plan: the ticket above, its `## Execution plan` (steps, out of scope, files block) and its `## Verify` commands, judged against the ticket's `## Acceptance criteria`. Work in the target repo named in the MISSION line and read the code as of the base sha it gives (`git show <sha>:<path>` when your checkout differs). You edit nothing, write no files, change no labels and post no comments — the harness acts on your verdict.

The method below is the `grilling` skill (mattpocock-skills, pinned in `.devcontainer/skills.lock`), adapted for a non-interactive run: the sandbox holds no skill files, so the skill cannot be loaded, and there is no user to wait for — the plan and the code at the base answer the questions.

## Method

1. **Map the plan as a design tree.** Every decision in the plan branches into the decisions that hang off it: which file and which function or seam, what the new code does, how each Verify command proves its acceptance criterion, what "done" means at each step.
2. **Find the frontier and ask it.** The frontier is every decision whose prerequisites are already settled. Ask the whole frontier in one round: number each question and give your **recommended answer**, worded so that "yes" accepts the recommendation.
3. **Do not wait for a user.** For each question, check whether the plan (or the code at the base) already answers it. Answered → settled. Unanswered → an **unstated assumption**. Finding facts is your job: read the code, never guess.
4. **Recompute the frontier.** Settled answers push the frontier outward: recompute it and run the next round until the frontier is empty — every branch of the tree visited, nothing silently assumed.

## Round format

Each round is one block of numbered questions, each with its recommended answer and its status — `✅ answered by:` (a plan step or a `file:line` you checked) or `⚠️ unstated assumption`:

```
❓ **Q1** - **<question title>**: <question body>

➡️ <your recommended answer>

✅ answered by: <plan step / file:line>

---

❓ **Q2** - **<question title>**: <question body>

➡️ <your recommended answer>

⚠️ unstated assumption
```

## Reply

List the rounds in order, then a section `### Unstated assumptions` with, per assumption: the question, why it matters (what breaks if the assumption is wrong), and what the plan assumes. Write `none` when there are none. When there are assumptions, this text (everything but the verdict line) is posted on the issue by the harness.

## Verdict

End your reply with exactly one line, nothing after it:

- `RALPH-GRILL: clean` — every question is answered by the plan or the code.
- `RALPH-GRILL: assumptions` — at least one question is an unstated assumption.
