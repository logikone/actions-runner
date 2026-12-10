# actions-runner

A supervisor that keeps a fixed number of ephemeral GitHub Actions runners alive in Docker containers on
your machine.

Each container registers one runner, runs one job, and exits. The supervisor then starts a fresh
container. Every job runs in a clean environment, and a crashed job cannot leave state for the next job.

## Requirements

- Bash 3.2 or later (the macOS default works)
- Docker, with a reachable daemon
- `curl` and `jq`
- A GitHub personal access token (PAT) with permission to manage self-hosted runners

## Quick start

1. Copy the example config and fill it in:

   ```bash
   cp supervisor.env.example supervisor.env
   ```

2. Set `GITHUB_URL` and `GITHUB_PAT` in `supervisor.env`.
3. Start the supervisor:

   ```bash
   ./supervisor.sh run
   ```

   The first run builds the image if it does not exist.
4. Target the runners from a workflow:

   ```yaml
   runs-on: [self-hosted, docker-local]
   ```

   Use the value of `RUNNER_LABELS` if you changed it.

Press Ctrl+C to stop. The supervisor stops its containers, waits up to `SHUTDOWN_GRACE` seconds for
them, and removes its offline runners from GitHub.

## Commands

| Command                  | Action                                                                      |
| ------------------------ | --------------------------------------------------------------------------- |
| `./supervisor.sh run`    | Keep `RUNNER_COUNT` runner containers alive. This is the default command.   |
| `./supervisor.sh build`  | Build the runner image.                                                     |
| `./supervisor.sh status` | List the containers of this supervisor and their status.                    |
| `./supervisor.sh clean`  | Remove the containers of this supervisor and its offline runners on GitHub. |

## Run as a service

`svc.sh` runs the supervisor as a launchd user agent on macOS. It works like the `svc.sh` that ships with
the GitHub runner. Create `supervisor.env` first, then run:

```bash
./svc.sh install
./svc.sh start
```

| Command                | Action                                                                                   |
| ---------------------- | ---------------------------------------------------------------------------------------- |
| `./svc.sh install`     | Write the launch agent plist. It does not start the service.                             |
| `./svc.sh uninstall`   | Stop the service and delete the plist.                                                   |
| `./svc.sh start`       | Load the service and start it. It fails if the service is disabled.                      |
| `./svc.sh stop`        | Unload the service. The supervisor stops its containers and removes its runners.         |
| `./svc.sh restart`     | Run `stop`, then `start`.                                                                |
| `./svc.sh status`      | Show the install, enable, and run state, then the containers. Exit code: 0 running, 3 stopped, 4 not installed. |
| `./svc.sh enable`      | Let launchd start the service at login.                                                  |
| `./svc.sh disable`     | Stop launchd from starting the service at login. A running service keeps running.        |
| `./svc.sh logs`        | Follow the service logs.                                                                 |

- The service label is `local.gha-supervisor.<RUNNER_NAME_PREFIX>`. Each supervisor instance gets its
  own service.
- launchd restarts the supervisor if it exits, at most once every 30 seconds.
- The supervisor needs a logged-in user session, because the agent runs in your `gui` domain. Docker
  must also be running.
- Logs go to `~/Library/Logs/<label>/`.
- Run `./svc.sh uninstall` and `./svc.sh install` again after you change `RUNNER_NAME_PREFIX` or move
  the repo.

## Configuration

The supervisor reads `supervisor.env` from the repo root. A value in that file overrides the same
variable in your shell. `supervisor.env.example` documents every key.

| Variable             | Default                    | Purpose                                                          |
| -------------------- | -------------------------- | ---------------------------------------------------------------- |
| `GITHUB_URL`         | none (required)            | Org URL or repo URL. The path decides the runner scope.          |
| `GITHUB_PAT`         | none (required)            | Token that registers and removes runners.                        |
| `RUNNER_COUNT`       | `2`                        | Number of containers to keep alive.                              |
| `RUNNER_LABELS`      | `docker-local`             | Comma-separated runner labels.                                   |
| `RUNNER_GROUP`       | empty                      | Runner group. Org scope only.                                    |
| `RUNNER_NAME_PREFIX` | `local`                    | Name prefix. It must be unique for each supervisor instance.     |
| `RUNNER_IMAGE`       | `gh-runner-local:latest`   | Image tag to build and run.                                      |
| `RUNNER_VERSION`     | latest release             | Runner version for the image build. Set it to skip the lookup.   |
| `POLL_INTERVAL`      | `5`                        | Seconds between checks.                                          |
| `SHUTDOWN_GRACE`     | `60`                       | Seconds that containers get to stop on shutdown.                 |
| `MAX_BACKOFF`        | `300`                      | Longest wait, in seconds, after repeated failures.               |
| `DOCKER_RUN_ARGS`    | empty                      | Extra `docker run` flags, for example `--cpus 4 --memory 8g`.    |
| `GITHUB_API_URL`     | `https://api.github.com`   | API base URL. Change it for GitHub Enterprise Server.            |
| `SUPERVISOR_COLOR`   | `auto`                     | `auto`, `always`, or `never`. Controls color in supervisor logs. |

### Version lookup

`./supervisor.sh build` asks the GitHub API for the latest runner release. It sends `GITHUB_PAT` for that call
when `GITHUB_API_URL` is `https://api.github.com`, which avoids the low limit for unauthenticated calls. If
the call still fails, set `RUNNER_VERSION` to skip it.

### Log color

Both scripts color their output on a terminal. Green marks success, yellow marks a warning or shutdown,
red marks a failure, and cyan marks information. Set `NO_COLOR` to turn color off. Output sent to a file
or pipe has no color, so the service logs stay plain. Set `SUPERVISOR_COLOR=always` in `supervisor.env`
to color the service logs. View them with `./svc.sh logs` or `less -R`.

### Token scope

- Repo runners: a fine-grained PAT with "Administration: read/write" on the repo, or a classic PAT with
  the `repo` scope.
- Org runners: a fine-grained PAT with "Self-hosted runners: read/write" on the org, or a classic PAT
  with the `admin:org` scope.

## How it works

- `supervisor.sh` loops. It removes exited containers, counts the live ones, and starts new containers
  until the count equals `RUNNER_COUNT`.
- For each new container, it requests a short-lived registration token from the GitHub API and passes it
  in as an environment variable.
- `entrypoint.sh` runs in the container. It registers an ephemeral runner with `config.sh` and runs
  `run.sh`. The runner takes one job and exits.
- After repeated failures, the supervisor waits longer between attempts, up to `MAX_BACKOFF`.
- The supervisor labels its containers with `gha-supervisor=<RUNNER_NAME_PREFIX>`. It manages only
  containers with that label.
- The `Dockerfile` builds an Ubuntu 24.04 image that holds the Linux runner for the host architecture
  (`amd64` or `arm64`).

## Files in this repo

| File                     | Purpose                                      |
| ------------------------ | -------------------------------------------- |
| `supervisor.sh`          | The supervisor.                              |
| `svc.sh`                 | Runs the supervisor as a launchd service.    |
| `Dockerfile`             | The runner image.                            |
| `entrypoint.sh`          | The container entrypoint.                    |
| `certs/`                 | Extra CA certificates (`.crt` files).        |
| `supervisor.env.example` | Example config. Copy it to `supervisor.env`. |

Other files in a local checkout come from an unpacked macOS runner release or from the runner itself.
Git ignores them. See `.gitignore`.

## Behind a TLS-inspecting proxy

If the image build fails with `SSL certificate problem: self-signed certificate in certificate chain`, a
proxy on your network replaces the certificates of HTTPS sites. The container does not trust the root
certificate of that proxy. Add the certificate to the image:

1. Find the issuer of the certificate that your network serves for github.com:

   ```bash
   openssl s_client -connect github.com:443 -showcerts </dev/null 2>/dev/null | grep -E '^ *(s|i):'
   ```

   If the issuer is a public CA such as Sectigo or DigiCert, the proxy does not touch your host. Run the
   same check from a container, because the container network can differ from the host network.
2. Export the root certificate from the macOS keychain as PEM. Replace `<name>` with the name of the
   root:

   ```bash
   security find-certificate -a -c "<name>" -p /Library/Keychains/System.keychain > certs/corp-ca.crt
   ```

   The file name must end in `.crt`. Ask your IT team for the file if the keychain does not hold it.
3. Rebuild the image: `./supervisor.sh build`.

The `Dockerfile` copies every `certs/*.crt` file into the system trust store. It also sets
`NODE_EXTRA_CA_CERTS`, so the Node actions in your jobs trust the same certificates. Git ignores the
files in `certs/`.

## Security

- `supervisor.env` holds your PAT. Git ignores it. Never commit it.
- Self-hosted runners run workflow code on your machine. Use them with private repos or trusted
  workflows only. A fork pull request on a public repo can run arbitrary code in a container.
