#!/usr/bin/env bash
# Runs inside the container. Registers one ephemeral runner, runs one job, exits.
set -euo pipefail
cd /home/runner/actions-runner

args=(--unattended --ephemeral --replace
      --url "$GHR_URL" --token "$GHR_TOKEN"
      --name "$GHR_NAME" --labels "$GHR_LABELS" --work _work)
if [ -n "${GHR_GROUP:-}" ]; then
  args+=(--runnergroup "$GHR_GROUP")
fi

./config.sh "${args[@]}"
unset GHR_TOKEN
exec ./run.sh
