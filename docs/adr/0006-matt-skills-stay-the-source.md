# Matt's skills stay the source; deviations live in the harness and in a register

**Status:** accepted

The agentic workflow follows the vendored mattpocock-skills (grill → spec → tickets → implement → review → retro). The owner wants upstream changes to land here with as little effort as possible. So we deviate from those skills only where the harness needs it: a local model implements unattended in a sandbox. Every deviation is recorded in `agentic-workflow/UPSTREAM-DEVIATIONS.md`, with what upstream does, why we differ and how to return. Our prompts call vendored skills by reference (`/skill:tdd`, `/skill:implement`) instead of copying their text, so a changed skill takes effect without an edit here. A prompt that runs where the skill cannot be loaded is the exception: the ralph sandbox holds no skill files, so `ralph/prompt-review.md` carries the `code-review` skill's text (UPSTREAM-DEVIATIONS D5, #167).

**Consequences:**

- A new harness rule goes into the ralph scripts or a short prompt section, never into a fork of a skill. If a rule changes how a skill behaves, it gets a register row first.
- Every bump of `.devcontainer/skills.lock` walks the register's checklist, and deviations that upstream now covers are dropped.
- Skill names we reference are a dependency: an upstream rename breaks a reference, and the bump checklist checks for that.
