# Agent guards install check (skill dev:install-agent-guards)

| ID | Result | Evidence |
|---|---|---|
| 2.1 | PASS | `install.mjs . --check` prints `INSTALLED` |
| 2.2 | PASS | model-role and stop-verify hooks warn on the sample payloads; stop-verify is silent with `stop_hook_active` |
| 2.3 | PASS | all four hooks exit 0 on empty, `null` and invalid JSON input |
| 3 (live session) | NA | needs a new session in this repo; not run |

## Local changes on top of the skill's files

Reinstalling the skill overwrites these.

- `lib.mjs`: a fault inside a hook now exits 0 (before: exit 1 on odd input or unwritable state).
- `context-checkpoint.mjs`: the count survives parallel tool calls, each note is raised once, and subagent calls are ignored.
- `skills-usage-log.mjs`: the search text and working directory are no longer logged (search text: length only); action and skill are logged only when they look like identifiers (skill as `pack:name`, no long hex).
- `model-role-warn.mjs`: only the model family is logged.
- The three hooks that print a warning exit on their own after writing it, without `process.exit`.
