# Running the ralph loop on pi

[pi](https://pi.dev/) as the execution engine for `agentic-workflow/` — the same
**think → spec → break down → triage → execute → refactor** pipeline from
`agentic-workflow/MATT-WORKFLOW.md`, with the `ralph/` execution stage driving
`pi -p` instead of `claude`.

Prerequisite: the local endpoint is up and a provider is registered in
`~/.pi/agent/models.json` — see [connecting-local-models.md](./connecting-local-models.md).

The ralph loop is mostly harness-agnostic: `agentic-workflow/ralph/lib.sh`
holds the shared part (`.env.ralph`, flag parsing, issue fetch + mission
assembly, the AFK loop), and each harness only adds its backend mapping and
launch line — `once.sh`/`afk.sh` for Claude Code, `pi-once.sh`/`pi-afk.sh` for
pi — plus its prompt (`prompt.md` / `prompt-pi.md`).

## What stays, what changes

| ralph piece | on pi |
|---|---|
| AFK loop (issue-state polling, iter cap) | **Replaced** — `pi-afk.sh` runs the execution contract below: qwen in its own worktree, harness-run Verify, PR on green, never a merge |
| Issue fetch + recent-commits + mission assembly | **Shared** (`lib.sh`) |
| `once.sh` launch line (`claude … --permission-mode acceptEdits`) | **Replaced** with `pi -a -p …` (below) |
| Backend routing via `ANTHROPIC_BASE_URL`/`AUTH_TOKEN` env vars | **Replaced** with `--model <provider>/<id>`; providers live in `models.json`, not env vars |
| `settings.ralph.json` (permission allow-list) + `acceptEdits` | **Gone** — pi has no permission prompts, so an AFK loop can never stall on approval. Optional `--tools` restriction and/or a guardrail extension instead |
| `claude --plugin-dir .` plugin-load smoke check (gate) | **Gone** — pi's skill discovery is path-based and deterministic; `scripts/check.sh` remains the gate |
| `/code-review` in the prompt | **Dropped** from qwen's own prompt (#32/#33); instead a fresh-context qwen self-review (`ralph_self_review`, `pi --no-session`, #166) runs after each green commit, before Verify, and Opus still reviews the PR |

## One-time setup

### 1. Provider entries — baseUrl depends on where pi runs

The tunnel hostname differs per environment, so each environment carries its
own `models.json`:

- **Mac host** — the tested config from
  [connecting-local-models.md](./connecting-local-models.md) (`vllm-hpzgx`,
  baseUrl `http://localhost:8000/v1`) works as-is.
- **Workbench** — the container's `~/.pi/agent/` is seeded by the dock step
  (`.devcontainer/scripts/dock.sh` §4) on every start, and its `vllm-hpzgx`
  provider already points at `http://host.docker.internal:8000/v1` (see
  [configuration.md](./configuration.md)).
  Same provider name, different baseUrl, so `pi-once.sh`'s default
  (`vllm-hpzgx`) works in both environments — no env override needed.
- **Sandbox** — the ralph mixin (`sandbox/ralph/`) ships the same two
  providers as the dock step (`pi-models.json`, kept equal by
  `scripts/check.sh`) with the `host.docker.internal` baseUrl, and its
  network policy allows only the Mac's port 8000. `make sandbox-e2e` checks
  that Qwen answers through the tunnel, and that the build sandbox
  (`<repo>-build`, created with `sandbox/build-deny-hosts`) gets
  `Blocked by` from every Anthropic host while Qwen still answers (#149).
  Opus runs through pi's `anthropic` provider on the owner's claude.ai
  subscription: the sbx proxy keeps the OAuth tokens on the Mac and writes
  only sentinels into the sandbox's `~/.pi/agent/auth.json`. Bind it once:
  create a sandbox interactively (approve the `anthropic` OAuth credential),
  then run `/login anthropic` in pi inside it.
- **llama.cpp (Flint)** — `llamacpp-hpzgx` with model `flint`, on the same
  tunnel port as vLLM (one HP-ZGX backend runs at a time). The Mac's
  `models.json` (dotfiles) carries it; the dock step seeds it in every
  workbench with the `host.docker.internal` baseUrl. Select it with
  `--backend llamacpp`. (Ollama on HP-ZGX is retired; the former `ollama`
  backend is gone.)

Verify: `pi --list-models` must list the model before ralph will resolve it.

**Colon model ids are safe**: pi resolves `provider/id` by exact match *before*
treating a trailing `:<thinking>` as a thinking level, so `qwen3.5:4b` works —
as long as the model is registered in `models.json` (an unregistered id with an
unknown colon-suffix fails instead of guessing a different model).

### 2. Skills — already wired

The vendored mattpocock-skills under `.agents/skills/` are **auto-discovered**
by pi from the project root (after project trust — the `-a` in the launch line
handles that). The base's own `skills/` directory is not a default pi
discovery location; the committed `.pi/settings.json` and the dock step's
seeded `skills[]` both point pi at it, so any skill shipped there later is
picked up with no extra flag.

Drafts never reach pi. pi scans skill directories recursively, so the
committed `.pi/settings.json` excludes `!**/in-progress/**` and
`!**/deprecated/**` — this filters the auto-discovered `.agents/skills/` (and
the base's own `skills/in-progress/`). The patterns only work there: pi matches
them relative to `.agents/`, and minimatch's `**` does not cross dot-directories,
so the same pattern in the user-level `settings.json` matches nothing. The dock
step therefore seeds the container with the flat links `install-skills.sh`
curates in `.claude/skills/` (pi follows them) instead of the raw clone.
`make probe-dock` asserts no upstream draft is exposed.

### 3. (Optional) Guardrail extension

pi runs with your user's full permissions and no per-command prompts
(pi's `security.md` docs: "Pi does not include a built-in sandbox"). For AFK runs
that is a feature — nothing stalls — but it also means `settings.ralph.json`'s
deny-force-push rule has no direct equivalent. Two levers:

- **Tool restriction** — `--tools read,edit,write,bash,grep,find,ls` (or
  `--exclude-tools`) narrows what the agent can do at all.
- **Command blocking** — a `tool_call` extension can block specific commands.
  The repo ships none (the former `ralph-guardrail.ts` was removed: as a
  project extension it also blocked merges in interactive sessions).

The return shape is `{ block: true, reason?: string, terminate?: boolean }`
(`terminate` additionally ends the agent run).

## The launch line — `pi-once.sh`

Same CLI as `once.sh` (`<issue-number> [--backend NAME] [--model NAME]`, same
`.env.ralph` support — both come from `lib.sh`). The only structural
difference: backends map to `provider/model` patterns instead of env vars:

| `--backend` | pi model pattern | default model |
|---|---|---|
| `vllm` | `vllm-hpzgx/<model>` | `$VLLM_DEFAULT_MODEL`, else `qwen` |
| `llamacpp` | `llamacpp-hpzgx/<model>` | `flint` |
| `anthropic` | `anthropic/<model>` | none — `--model` required (`pi --list-models`) |

The launch itself:

```bash
pi -a -p --model "$MODEL_PATTERN" --name "ralph #$ISSUE" "$mission"
```

`pi-afk.sh` runs it under the execution contract (next section); the two
harnesses stay selectable per issue (local qwen for routine slices, Anthropic
for the hard one).

## The execution contract — `pi-afk.sh`

Run it from the root of the **target repo** — the base itself or any docked
host project (the base is mounted at its Mac path in every workbench):

```bash
cd /Users/ekoepplin/repos/<target-repo>
/Users/ekoepplin/repos/agentic-toolbox/agentic-workflow/ralph/refine.sh <issue>       # Opus writes + stamps the plan (below)
/Users/ekoepplin/repos/agentic-toolbox/agentic-workflow/ralph/plan-stamp.sh <issue>   # or: stamp a hand-written plan
/Users/ekoepplin/repos/agentic-toolbox/agentic-workflow/ralph/pi-afk.sh <issue> [max-iters]
```

The target is the git repo of the current directory: owner/name from its
GitHub `origin`, the base branch from its default branch on GitHub. The base
only supplies the scripts, `as-bot` and `.env.ralph` (backend/model
defaults, e.g. `RALPH_MODEL=qwen3.8-flash-next-a5b`). Outside a git repo or
without a GitHub origin the scripts exit 2. A host must be onboarded first
(bot write access, ruleset, labels — #54).

1. **Stamped plans only.** The issue body must carry this shape (the format
   is defined once, in `lib.sh`; `refine.sh` writes it, see *Refine* below):

   ````markdown
   ## Execution plan
   steps, out of scope …
   ```files
   Makefile
   docs/new-page.md (new)
   ```
   ## Verify
   ```
   make check
   ```
   <!-- ralph:plan base=<sha> hash=<sha256> -->
   ````

   `agentic-workflow/ralph/plan-stamp.sh <N>` writes the marker: `base` is
   `origin/master` at stamping, `hash` covers the two sections (blank lines,
   trailing whitespace and the marker itself excluded, so edits elsewhere in
   the body don't count). `pi-once.sh` and `pi-afk.sh` exit 2 before pi starts
   when a section or the files block is missing, the plan is unstamped, it
   changed since stamping, or it is **stale**: a file in its files block
   changed on `origin/<default branch>` since `base` (re-refine it).
   They also exit 2 unless `as-bot` resolves to a bot whose token logs in as
   that same account and can push to the target (`ralph_require_bot`): qwen never runs with your own
   credentials, which on the Mac are the admin's and may bypass the ruleset.
   So run the loop **inside a workbench** docked with `BOT_*` set.
2. **Own worktree.** qwen works in `~/.cache/ralph/<owner>-<repo>/issue-<N>`
   on branch `ralph/issue-<N>`, cut from `origin/<default branch>` — the
   target's working tree and branch are never switched. Override the location
   with `RALPH_WORKTREES`.
3. **qwen only commits.** The prompt forbids push, PR and merge; the
   `master` ruleset is the control.
4. **The harness verifies.** `pi-afk.sh` snapshots the stamped plan at start
   and stops (exit 2) if the live plan's hash differs after any iteration —
   also when someone re-stamped it. After every iteration `ralph_verify` runs
   each Verify command from the snapshot in a clean, detached worktree at the
   branch head, so only committed work counts, and `ralph_scope_gate` fails
   unless every file changed since the merge-base with `origin/master`
   (deletions and renames included) is in the files block — which also stops
   qwen from editing a script a Verify command calls. Red: the output goes
   into the next iteration's mission (`# PREVIOUS ITERATION`). Use only gates
   that work in a workbench (see `docs/harnesses/dock-e2e.md`).
   Known limit: the bot token can edit and re-stamp an issue *between* runs;
   only changes during a run are detected. Refine and review running as a
   separate identity (#41) is the planned fix.
5. **Green → PR, never a merge.** The loop pushes the branch and opens a PR as
   the bot (`as-bot`), with the Verify log in the body. The ruleset requires an
   approval from someone other than the pusher.
6. **Red ×N → re-refine once.** After the last red iteration (`max-iters`,
   default 3) the loop comments the last Verify output on the issue and runs
   `refine.sh` once from the target root — Opus edits only the issue (a new
   plan, or a split into child tickets), never the branch. The loop then drops
   the red branch and runs qwen again for up to `max-iters` on the new plan.
   Still red: comment with the last Verify output + `ready-for-human`. A split
   verdict stops the run.
7. **A hint per failed hidden check.** When the hidden checks are red, the
   judge asks Opus (before the hidden-check file is deleted) for one hint line
   per failing criterion — `AC<n>: <what is missing>`: what the change still
   lacks, in terms of the ticket, never how it is checked — and puts it under
   the matching `hidden check for AC<n>: FAILED` line in `$STATE/feedback.md`.
   A hint line that quotes a failing check's command verbatim is dropped (the
   criterion line stays); if the Opus call fails or gives no usable line, the
   feedback is the criterion-only text and the judge exits 1 — the run never
   stops on a missing hint.
8. **A fresh branch when the plan changed.** The build records the hash of the
   plan it built on in `$STATE/branch.hash`. A new run (not
   `RALPH_CONTINUE=1`) whose stamped plan hash differs from the recorded one
   drops the branch and starts from `origin/<default branch>` — the re-run
   never starts on commits made for an old plan. An unchanged plan keeps the
   branch and its commits.

After a green Verify (with at least one commit), two Opus gates run before the PR opens. **Hidden checks:** Opus writes 1–3 fresh commands as one `## Hidden checks` section (`ralph_opus_hidden`, `prompt-hidden.md`, `pi --no-session`), from the acceptance criteria only, in a read-only checkout at the plan's base; they go to a temp file deleted after the run, so they are never in the issue, the plan stamp or qwen's mission. The loop runs them at the branch head; a red one counts as a review fail, and qwen's feedback names only the criterion (`hidden check for AC<n>: FAILED`, plus at most one Opus hint line per criterion), never the command. **Review** (only when the hidden checks are green): Opus reviews read-only (tools read, grep, find, ls), on the ticket, the Verify log and the diff, and ends with one `AC<n>: pass|fail` line per criterion and a final `RALPH-REVIEW: pass` or `RALPH-REVIEW: fail`. `fail` goes back to qwen as feedback; still failing after 2 review rounds, the last review is commented and the ticket gets `ready-for-human` (exit 1). `pass` → the loop opens the PR (in the two-sandbox flow the build sandbox already pushed the branch before the judge, #149; in one process the loop pushes it now), with the review in its body. A failed hidden-check Opus call (pi non-zero, 429, empty answer) is an infra error (exit 2, retryable); a well-formed answer without a valid `## Hidden checks` section, a failed review call or no `RALPH-REVIEW:` line is a review error (exit 5, PR not opened). Either way the raw Opus answer and pi stderr stay in `$STATE/hidden.raw` in the Opus sandbox, never carried to the build sandbox. The loop never merges: after a `pass`, the orchestrating Opus session merges (decision 2026-12-06, PR #111; script: #108).

The review prompt is `prompt-review.md`, not a `/skill:code-review` reference: the sandbox holds no skill files (`.agents/skills/` is gitignored, `~/.agents/` is empty), and pi expands `/skill:` only for skills it finds on disk, so a reference is plain text Opus improvises from (#167). The file carries the code-review skill's method pasted from the pinned ref in `.devcontainer/skills.lock` — the two axes, the smell baseline — plus three harness rules: the fixed point is `origin/<default>...HEAD`, the spec is the ticket and its acceptance criteria, and the spec source, the standards files and any missing criterion are never asked about. Opus has no sub-agent tool, so it works the two axes itself, Standards fully before Spec. `ralph_review` (`lib.sh`) sends the file on stdin and appends `# TICKET`, `# VERIFY LOG`, `# DIFF` and the `RALPH-REVIEW:` verdict instruction, as `ralph_opus_hidden` does with `prompt-hidden.md`. A skills.lock bump must re-paste the file: `test-review-prompt.sh` checks the pinned method's structure and that no `/skill:` reference remains.

Before Verify runs, qwen reviews its own commit (#166): after each iteration's commit, `ralph_self_review` (`lib.sh`) makes one fresh pi call (`pi --no-session` — the reviewer sees only the prompt, not the implementer's reasoning trail) as `RALPH_MODEL`, the implementer's own model, in the build sandbox, so the #149 boundary and the deny list are unchanged. The prompt is `prompt-review.md` plus the ticket and the diff `origin/<default>...HEAD`; the reply goes to `$STATE/self-review.md` and ends with `RALPH-SELF-REVIEW: clean` or `RALPH-SELF-REVIEW: findings`. On findings, the review is prepended to the `# PREVIOUS ITERATION` feedback and qwen gets the next iteration to fix it, skipping Verify that iteration (the last iteration still runs Verify); the pass runs at most once per iteration. A failed or malformed call (pi error, no `RALPH-SELF-REVIEW:` line) is non-fatal: the log says so and the loop proceeds to Verify. `test-self-review.sh` covers clean, findings, malformed and pi-error.

Exit codes: `0` green + PR open, `1` still red after the re-refine (or refine handed it to the owner) → `ready-for-human`, `2` refused, model unreachable or the hidden-check Opus call failed,
`3` green without a commit (the plan's checks don't fail on base — re-refine).
`4` re-refine split the ticket into child tickets.
`5` review error: hidden checks unavailable (Opus gave a well-formed answer without a valid `## Hidden checks` section; raw in `$STATE/hidden.raw`) or the review failed (pi error, no `RALPH-REVIEW:` line); nothing pushed.
The Claude Code variant (`once.sh` / `afk.sh`) is unchanged.
`ralph_gh` runs every `gh` call through `as-bot`, because plain `gh` is not
logged in inside a workbench.

### TDD contract

- **Refine:** for every behavioural acceptance criterion the plan names a committed test at a seam from the spec's "Testing Decisions" (or the repo's test layout), lists it in the files block (` (new)` when new) and runs it plus the existing suite in Verify. Doc/config-only criteria and repos without a test framework keep plain checks.
- **qwen:** `prompt-pi.md` references `/skill:tdd` by name (its rules are not restated, ADR 0006) and asks for the failing test to be committed before the implementation.
- **Red → green gate:** after every iteration, next to `ralph_scope_gate`, `ralph_red_green` (`lib.sh`) checks each files-block entry marked ` (new)` whose path looks like a test — a `test/`, `tests/` or `spec/` directory, or a basename `test[-_]*`, `*_test.*`, `*.test.*`, `*.spec.*`. In a detached worktree at the merge-base with only that file copied in, it runs every Verify line containing the file's path; at least one must fail, else the log says "the test proves nothing" and the iteration is red. No Verify line naming the file is red too. No new test file planned → `red-green gate: no new test file planned — skipped`. Green at the head is `ralph_verify`'s job.

### Refine — `refine.sh` (Opus)

`refine.sh <N> [--model PROVIDER/ID]` (default `$RALPH_REFINE_MODEL`, else
`anthropic/claude-opus-5-5`: pi on the owner's Anthropic subscription, tools
read/bash/grep/find/ls) runs from the target repo's root like `pi-afk.sh`.
Opus gets the ticket body, its comments (an agent brief included) and
`prompt-refine.md`, reads the code at `origin/<default branch>`, writes
`## Execution plan` + `## Verify` into the body (replacing any earlier
plan) and ends with a verdict line: `RALPH-REFINE: plan`, `split #a #b …` or
`human <reason>`. Every Verify line carries a tag — `# AC<n>` for the
acceptance criterion it proves, `# guard` for a check that must stay green.

The **plan gates** are a script, not a model (`plan_gates` in `refine.sh`):
the structural check of `lib.sh`, exactly one of each section, every listed
file exists at the base or is marked `(new)`, out of scope is stated, the plan
is within the size limit (6 files, 60 plan lines), every Verify line is
tagged, and every acceptance criterion has at least one `# AC<n>` command that
is **red on the base commit** (run in a clean worktree; guards may be green).
Green → `plan-stamp.sh` stamps it, exit 0. Red → Opus re-refines with the
findings appended (`# PREVIOUS ATTEMPT`), at most twice; then the ticket gets a
comment with the findings and `ready-for-human` (exit 1).

- **Oversized** → the gate asks for a split: Opus creates child tickets (each
  naming `#<N>` as parent) and removes the plan; the script checks both and
  comments the children on the parent (exit 0) — then `ralph_link_split` (`lib.sh`) makes each child a sub-issue of `#<N>`, turns each child's `Blocked by: #a` line into native blocked_by edges and gives every child the parent's open blockers. The split ticket stays open as their parent and closes once all its children are closed — the orchestrator closes it (see MATT-WORKFLOW §5).
- **Mac-only runtime gate** → a Verify line using `make image`, `make probe`,
  `make probe-dock`, `make dock-e2e`, `make sandbox-e2e`, `docker compose` or
  any `sbx` call (not `make -o image probe`), or a `human` verdict, sends the ticket to the owner
  at once (`ready-for-human`, exit 1) — see `docs/harnesses/dock-e2e.md`.

### Grill — `grill.sh` (Opus)

In the two-sandbox flow (`sandbox.sh`) the refine phase runs `refine.sh` with
`RALPH_REFINE_STAMP=0`, so a green plan is no longer stamped by refine — it is
left for grill. The `grill` phase (Opus sandbox) runs `grill.sh <N>` right
after a successful refine — not when a stamped plan let the run skip refine,
and not after a re-refine. Opus maps the plan's design tree, asks the whole
frontier as numbered questions and checks whether the plan (or the code at
the base) answers each one. Two outcomes:

- `RALPH-GRILL: clean` → `plan-stamp.sh` stamps the plan and the run goes on
  to build.
- `RALPH-GRILL: assumptions` → the reply is commented on the issue, the
  ticket gets `ready-for-human`, the plan stays unstamped and grill exits 1,
  so the run ends before build.

A refusal or a model error exits 2.

### Launch flags, decoded

- **`-a` / `--approve`** — trust project-local resources for this run. Without a
  saved trust decision, non-interactive pi *ignores* `.agents/skills/` and
  `.pi/` resources, so this flag is what makes the vendored skills load.
  (Project trust ≠ permissions; it only gates resource loading.)
- **`-p`** — print mode: process the prompt, exit. `--mode json` / `--mode rpc`
  are the structured variants if you ever want machine-parseable progress.
- **`--model provider/id`** — full routing; the optional `:<thinking>` suffix
  (`vllm-hpzgx/qwen:high`) sets the thinking level on the fly.
- **`--name "ralph #N"`** — labels the session file in
  `~/.pi/agent/sessions/` for post-mortems; `--no-session` to skip saving.

## Adapting `prompt.md`

Two lines change; everything else (PRE-CHECK, EXPLORATION, STAGING DISCIPLINE,
COMMIT, KANBAN) is plain git/gh and carries over verbatim.

1. **CODE REVIEW** — replace `run /code-review on your diff` with:

   > Load and follow the `code-review` skill: its SKILL.md path is listed in the
   > available-skills block of your system prompt — read that file and follow it
   > on your diff (two-axis: Standards + Spec against this issue).

   This works headless because pi puts every visible skill in the system prompt
   with its absolute path and instructs the model to `read` it when the task
   matches. (Alternative: pass `/skill:code-review` as the prompt text — pi
   expands skill commands in print mode too, including for skills marked
   `disable-model-invocation`, which are otherwise hidden from the model.)

2. **FEEDBACK LOOPS** — drop the `claude --plugin-dir .` smoke check. On pi the
   skill tree is scanned from `.agents/skills/` at startup (deterministic, once
   trusted); `scripts/check.sh` is the gate. If you want a one-time visual
   confirmation, start interactive `pi -a` and check that `/skill:` autocomplete
   lists the vendored skills.

## The rest of the pipeline on pi

Stages 1–4 and 6 are just skills, so they run on pi as-is:

| Stage | Claude Code | pi |
|---|---|---|
| Think | `/grill-with-docs` | `/skill:grill-with-docs` |
| Spec | `/to-spec` | `/skill:to-spec` |
| Break down | `/to-tickets` | `/skill:to-tickets` |
| Triage | `/triage` | `/skill:triage` |
| Refactor | `/improve-codebase-architecture` | `/skill:improve-codebase-architecture` |

Run interactive pi in the repo (trusted, `-a` or a saved trust decision) and use
the `skill:`-prefixed commands. `enableSkillCommands` is on by default.
`/code-review` and `/diagnosing-bugs` are additionally model-invocable in either
harness; the others are `disable-model-invocation` in the vendored set, and pi
honors that flag exactly like Claude Code.

## Differences to know

- **No permission prompts, ever** — pi's built-in tools run with your user's
  permissions. `acceptEdits` has no counterpart because there is nothing to
  accept. That is what makes the AFK loop simpler; use `--tools` and/or a
  guardrail extension for the guardrails you had in `settings.ralph.json`.
- **Session files** — every `pi -p` run saves a session under
  `~/.pi/agent/sessions/` by default (one file per ralph iteration).
  `--session-dir` keeps them out of the way; `--no-session` throws them away.
- **Auto-compaction is on by default** — long AFK iterations won't overflow the
  context window; the footer shows live usage (e.g. `7.3%/262k (auto)`).
- **Thinking** — `qwen` is registered as a reasoning model; tune with
  `--thinking low|medium|high` or the `:<level>` model suffix.
- **Anthropic ids** — pi's catalog ids are not Claude Code's `sonnet` / `opus`
  shorthands. Get the exact ids from `pi --list-models`.
- **`models.json` is per-environment** — the Mac's file points at
  `localhost`; a workbench is seeded with its own copy pointing at
  `host.docker.internal` (see [configuration.md](./configuration.md)). The
  provider name is the same in both, so no flag differs.

## Smoke test

```bash
# 1. Provider registered
pi --list-models                                  # -> vllm-hpzgx qwen (262.1K context)

# 2. Endpoint + print mode (provider name is vllm-hpzgx in both environments)
pi -a -p --model vllm-hpzgx/qwen --no-tools --no-session "Say the word: ready"
# -> ready

# 3. Skills discovered (model-dependent sanity check — optional)
pi -a -p --model vllm-hpzgx/qwen --no-tools --no-session \
  "List the names of the skills available to you."

# 4. One contract run on a refined scratch issue
agentic-workflow/ralph/pi-afk.sh <scratch-issue> 3 --model <served-id>
# expect: commit(s) on ralph/issue-<N>, harness Verify green, PR opened, issue still open
```

## Validation

2026-09-11 — smoke-tested on this issue (#7): the pi loop delivered it itself
via `agentic-workflow/ralph/pi-once.sh` — provider `vllm-hpzgx`, model `qwen`,
local HP-ZGX endpoint (`http://localhost:8000/v1`). A single pi run did the
whole issue end to end: issue fetch, this single-file edit, the
`scripts/check.sh` gate, and a commit whose `Closes #7` trailer auto-closes
the issue on push.

## References

- [connecting-local-models.md](./connecting-local-models.md) — endpoint + provider registration (this doc's prerequisite)
- [configuration.md](./configuration.md) — pi's config files (`models.json`, `settings.json`), host vs docked-container seeding, adding config that survives a dock
- [devcontainer-pi-support-plan.md](./devcontainer-pi-support-plan.md) — pi in the devcontainer (seeded `models.json`, pinned extensions)
- [pi-extensions.md](./pi-extensions.md) — the pinned extension set + per-extension caveats (e.g. voice mic bridge)
- `agentic-workflow/MATT-WORKFLOW.md` — the pipeline this executes
- `agentic-workflow/ralph/{lib.sh,pi-once.sh,pi-afk.sh,prompt-pi.md}` — the pi loop; `{once.sh,afk.sh,prompt.md}` — its Claude Code twin
- `agentic-workflow/ralph/{run-record.sh,test-run-record.sh}` — the per-run record and its gate (#95)
- pi docs: <https://pi.dev/docs/latest/usage> (modes & flags), <https://pi.dev/docs/latest/skills>, <https://pi.dev/docs/latest/extensions> (`tool_call`), <https://pi.dev/docs/latest/security>
