#!/usr/bin/env bash
# Keeps N ephemeral GitHub Actions runner containers alive.
# Each container registers, runs ONE job, exits. Supervisor starts a fresh one.
# Compatible with macOS bash 3.2.
#
# Usage: ./supervisor.sh [run|build|status|clean]

set -uo pipefail
cd "$(dirname "$0")"

if [ -f supervisor.env ]; then set -a; . ./supervisor.env; set +a; fi

GITHUB_API_URL=${GITHUB_API_URL:-https://api.github.com}
RUNNER_COUNT=${RUNNER_COUNT:-2}
RUNNER_LABELS=${RUNNER_LABELS:-docker-local}
RUNNER_GROUP=${RUNNER_GROUP:-}
RUNNER_NAME_PREFIX=${RUNNER_NAME_PREFIX:-local}
RUNNER_IMAGE=${RUNNER_IMAGE:-gh-runner-local:latest}
RUNNER_VERSION=${RUNNER_VERSION:-}
POLL_INTERVAL=${POLL_INTERVAL:-5}
SHUTDOWN_GRACE=${SHUTDOWN_GRACE:-60}
MAX_BACKOFF=${MAX_BACKOFF:-300}
DOCKER_RUN_ARGS=${DOCKER_RUN_ARGS:-}

LABEL="gha-supervisor=${RUNNER_NAME_PREFIX}"

# Color log lines on a terminal. NO_COLOR turns color off.
# SUPERVISOR_COLOR=always|never overrides the terminal check.
case "${SUPERVISOR_COLOR:-auto}" in
  always) use_color=1 ;;
  never)  use_color= ;;
  *)      if [ -t 2 ] && [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != "dumb" ]; then use_color=1; else use_color=; fi ;;
esac
if [ -n "$use_color" ]; then
  C_DIM=$'\033[2m'; C_RED=$'\033[31m'; C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'; C_CYAN=$'\033[36m'; C_RESET=$'\033[0m'
else
  C_DIM=; C_RED=; C_GREEN=; C_YELLOW=; C_CYAN=; C_RESET=
fi

_log() { # _log COLOR MESSAGE...
  local color=$1; shift
  printf '%s%s%s %s%s%s\n' "$C_DIM" "$(date '+%H:%M:%S')" "$C_RESET" "$color" "$*" "$C_RESET" >&2
}
log()  { _log "$C_CYAN" "$@"; }    # info
ok()   { _log "$C_GREEN" "$@"; }   # success
warn() { _log "$C_YELLOW" "$@"; }  # recoverable problem or shutdown
err()  { _log "$C_RED" "$@"; }     # failure
die()  { err "ERROR: $*"; exit 1; }

need() { command -v "$1" >/dev/null 2>&1 || die "missing tool: $1"; }
need docker; need curl; need jq

require_cfg() {
  [ -n "${GITHUB_URL:-}" ] || die "GITHUB_URL not set (see supervisor.env.example)"
  [ -n "${GITHUB_PAT:-}" ] || die "GITHUB_PAT not set (see supervisor.env.example)"
  path=$(printf '%s' "$GITHUB_URL" | sed -E 's#^https?://[^/]+/##; s#/+$##')
  case "$path" in
    */*) SCOPE="repos/$path" ;;
    "")  die "GITHUB_URL needs an org or repo path" ;;
    *)   SCOPE="orgs/$path" ;;
  esac
}

api() { # api METHOD PATH
  curl -fsS -X "$1" \
    -H "Authorization: Bearer $GITHUB_PAT" \
    -H "Accept: application/vnd.github+json" \
    -H "X-GitHub-Api-Version: 2022-11-28" \
    "$GITHUB_API_URL/$2"
}

reg_token() {
  api POST "$SCOPE/actions/runners/registration-token" | jq -er .token
}

# Print the latest actions/runner version. The release lives on github.com, not on a GHES host.
# Unauthenticated calls share a 60-per-hour limit for each IP address, so send the PAT when we can.
latest_runner_version() {
  local url=https://api.github.com/repos/actions/runner/releases/latest
  local -a auth=()
  # Send the PAT to api.github.com only. GITHUB_API_URL can name another host.
  if [ -n "${GITHUB_PAT:-}" ] && [ "$GITHUB_API_URL" = "https://api.github.com" ]; then
    auth=(-H "Authorization: Bearer $GITHUB_PAT")
  fi
  local reply code body
  reply=$(curl -sSL ${auth[@]+"${auth[@]}"} -H "Accept: application/vnd.github+json" \
            -w '\n%{http_code}' "$url") || die "cannot reach $url"
  code=${reply##*$'\n'}
  body=${reply%$'\n'*}
  case "$code" in
    200) printf '%s' "$body" | jq -er .tag_name | sed 's/^v//' ;;
    401) die "GitHub rejected GITHUB_PAT (HTTP 401); fix it or set RUNNER_VERSION to skip the lookup" ;;
    403|429) die "GitHub API rate limit likely hit (HTTP $code); set GITHUB_PAT in supervisor.env or set RUNNER_VERSION to skip the lookup" ;;
    *) die "cannot resolve runner version (HTTP $code); set RUNNER_VERSION to skip the lookup" ;;
  esac
}

build_image() {
  local v="$RUNNER_VERSION"
  if [ -z "$v" ]; then
    v=$(latest_runner_version) || exit 1
  fi
  log "building $RUNNER_IMAGE (runner $v)"
  docker build --build-arg "RUNNER_VERSION=$v" -t "$RUNNER_IMAGE" . || die "build failed"
}

ours()      { docker ps    --filter "label=$LABEL" --format '{{.Names}}'; }
exited()    { docker ps -a --filter "label=$LABEL" --filter status=exited --format '{{.Names}}'; }
count_ours(){ ours | grep -c . || true; }

# Delete offline runners of this prefix from GitHub (left over after crashes/stops).
prune_runners() {
  local ids id
  ids=$(api GET "$SCOPE/actions/runners?per_page=100" 2>/dev/null \
    | jq -r --arg p "${RUNNER_NAME_PREFIX}-" \
      '.runners[] | select((.name|startswith($p)) and .status=="offline") | .id') || return 0
  for id in $ids; do
    api DELETE "$SCOPE/actions/runners/$id" >/dev/null 2>&1 && log "removed stale runner $id"
  done
}

spawn() {
  local token name
  token=$(reg_token) || { err "token request failed"; return 1; }
  name="${RUNNER_NAME_PREFIX}-$(LC_ALL=C tr -dc 'a-z0-9' </dev/urandom | head -c 8)"
  # shellcheck disable=SC2086
  docker run -d --init --name "$name" --label "$LABEL" \
    -e GHR_URL="$GITHUB_URL" -e GHR_TOKEN="$token" -e GHR_NAME="$name" \
    -e GHR_LABELS="$RUNNER_LABELS" -e GHR_GROUP="$RUNNER_GROUP" \
    $DOCKER_RUN_ARGS "$RUNNER_IMAGE" >/dev/null \
    || { err "docker run failed"; return 1; }
  ok "started $name"
}

reap() { # remove exited containers; returns 1 if any exited non-zero
  local n code bad=0
  for n in $(exited); do
    code=$(docker inspect -f '{{.State.ExitCode}}' "$n" 2>/dev/null || echo 1)
    if [ "$code" != "0" ]; then
      bad=1
      err "$n exited with code $code; last logs:"
      docker logs --tail 20 "$n" 2>&1 | sed 's/^/    /' >&2
    else
      ok "$n finished"
    fi
    docker rm "$n" >/dev/null 2>&1
  done
  return $bad
}

shutdown() {
  trap - INT TERM
  warn "shutting down; stopping runners (grace ${SHUTDOWN_GRACE}s)"
  local n; n=$(docker ps -aq --filter "label=$LABEL")
  if [ -n "$n" ]; then
    docker stop -t "$SHUTDOWN_GRACE" $n >/dev/null 2>&1
    docker rm -f $n >/dev/null 2>&1
  fi
  prune_runners
  exit 0
}

cmd_run() {
  require_cfg
  docker info >/dev/null 2>&1 || die "docker daemon not reachable"
  docker image inspect "$RUNNER_IMAGE" >/dev/null 2>&1 || build_image
  trap shutdown INT TERM
  log "scope=$SCOPE count=$RUNNER_COUNT labels=$RUNNER_LABELS"
  # leftovers from a previous crashed supervisor
  local old; old=$(docker ps -aq --filter "label=$LABEL")
  [ -n "$old" ] && docker rm -f $old >/dev/null 2>&1
  prune_runners

  local fails=0 delay running i
  while true; do
    if reap; then fails=0; else fails=$((fails + 1)); fi
    running=$(count_ours)
    i=$running
    while [ "$i" -lt "$RUNNER_COUNT" ]; do
      spawn || fails=$((fails + 1))
      i=$((i + 1))
    done
    delay=$POLL_INTERVAL
    if [ "$fails" -gt 0 ]; then
      delay=$((POLL_INTERVAL * (1 << (fails > 6 ? 6 : fails))))
      [ "$delay" -gt "$MAX_BACKOFF" ] && delay=$MAX_BACKOFF
      warn "failures=$fails, backing off ${delay}s"
    fi
    sleep "$delay" & wait $!
  done
}

cmd_status() {
  docker ps -a --filter "label=$LABEL" --format 'table {{.Names}}\t{{.Status}}'
}

cmd_clean() {
  require_cfg
  local n; n=$(docker ps -aq --filter "label=$LABEL")
  [ -n "$n" ] && docker rm -f $n >/dev/null
  prune_runners
}

case "${1:-run}" in
  run)    cmd_run ;;
  build)  build_image ;;
  status) cmd_status ;;
  clean)  cmd_clean ;;
  *) echo "usage: $0 [run|build|status|clean]" >&2; exit 2 ;;
esac
