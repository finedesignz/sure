# Agent guards install check (skill dev:install-agent-guards)

| ID | Result | Evidence |
|---|---|---|
| 2.1 | PASS | `install.mjs . --check` prints `INSTALLED` |
| 2.2 | PASS | model-role and stop-verify hooks warn on the sample payloads; stop-verify is silent with `stop_hook_active` |
| 2.3 | PASS | all four hooks exit 0 on empty, `null` and invalid JSON input |
| 3 (live session) | NA | needs a new session in this repo; not run |
