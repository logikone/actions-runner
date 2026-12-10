# AGENTS.md

Guidance for AI coding agents that work in this repo.

## What this repo is

A Bash supervisor that keeps N ephemeral GitHub Actions runner containers alive. See `README.md` for
usage and configuration.

The repo tracks eight files: `supervisor.sh`, `svc.sh`, `Dockerfile`, `entrypoint.sh`,
`supervisor.env.example`, `.dockerignore`, `.gitignore`, and `certs/.gitkeep`. Docs are `README.md` and this file.

`svc.sh` is this repo's own launchd wrapper for `supervisor.sh`. It is not the `svc.sh` that the
GitHub runner generates. A local checkout can still hold the runner's version until you replace it.

## Do not touch

The working directory of a local checkout can also hold an unpacked macOS runner release. Git ignores
these files. Do not edit, delete, or commit them:

- `bin/`, `externals/`, `config.sh`, `env.sh`, `run.sh`, `run-helper.*`, `safe_sleep.sh`
- `runsvc.sh`, `.path`, `.env`, `.runner`, `.credentials*`
- `_diag/`, `_work/`, and any `*.tar.gz`
- `certs/*.crt`, which hold site-specific CA certificates. Never commit them.
- `supervisor.env`, which holds a real PAT. Never read it into output, and never commit it.

Before you add a new file, check `git check-ignore -v <path>`. If the path is ignored on purpose, do not
force-add it.

## Conventions

- Shell scripts must run on macOS Bash 3.2. Do not use associative arrays, `mapfile`, `${var,,}`, or
  other Bash 4 features.
- `supervisor.sh` runs with `set -uo pipefail`, not `set -e`. The loop must survive failed commands.
  Handle errors with explicit checks.
- Quote variables. The existing unquoted `$DOCKER_RUN_ARGS` and container-name lists are intentional
  word splitting. Keep the `shellcheck disable` comment next to them.
- Log to stderr with `log` and exit with `die`.
- `entrypoint.sh` runs inside the container as the non-root `runner` user. It must unset `GHR_TOKEN`
  before `exec ./run.sh`.
- Container names and the `gha-supervisor=<prefix>` label scope what the supervisor may remove. Never
  widen a `docker rm` or `docker stop` filter beyond that label.
- New config keys need three updates: a default in `supervisor.sh`, an entry in
  `supervisor.env.example`, and a row in the `README.md` table.

## Verify a change

No test suite exists. Run these checks:

```bash
bash -n supervisor.sh entrypoint.sh
shellcheck supervisor.sh entrypoint.sh
./supervisor.sh bogus          # must print usage and exit 2
./svc.sh bogus                 # must print usage and exit 2
./supervisor.sh build          # builds the image; needs Docker and network access
```

`shellcheck` reports known findings in `supervisor.sh`: SC2164, SC1091, and SC2086 on the container-name
lists. Do not add new findings. Fix the known ones only when the user asks.

`./supervisor.sh run` and `clean` call the GitHub API and change runners on the real org or repo. Run
them only when the user asks. The `svc.sh` commands `start`, `restart`, `stop`, and `uninstall` do the
same through launchd. To test `svc.sh install`, set `HOME` to a temporary directory first, so the test
writes no plist to the real `~/Library/LaunchAgents`.

## Commits and PRs

- Use conventional commit subjects, for example `chore:`, `feat:`, or `fix:`.
- Write prose in Simplified Technical English: short, active sentences and one term for each concept.
- Do not add AI attribution lines to commits or PR descriptions.
