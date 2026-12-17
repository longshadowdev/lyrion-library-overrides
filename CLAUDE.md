@AGENTS.md

## Claude Code notes

- Before finishing a change, run `scripts/check.sh`. If the change touches behaviour, also run
  `scripts/smoke-test.sh` and show the result.
- To try something interactively, run `scripts/dev-server.sh start`, then use
  `scripts/lms.sh ...` queries, and stop with `scripts/dev-server.sh stop`. Don't leave servers
  running.
- When unsure how an LMS API behaves, read its source in `.lms/slimserver` (run
  `scripts/lms-checkout.sh` to get it) rather than guessing. `docs/lms-api-cheatsheet.md` lists where things are.
