#!/usr/bin/env bash
# Runs supervisor.sh as a launchd user agent (macOS).
# Compatible with macOS bash 3.2.
#
# Usage: ./svc.sh {install|uninstall|start|stop|restart|status|enable|disable|logs}

set -uo pipefail
cd "$(dirname "$0")" || exit 1
ROOT=$(pwd)

# Color output on a terminal. NO_COLOR turns color off.
if [ -z "${NO_COLOR:-}" ] && [ "${TERM:-dumb}" != "dumb" ]; then
  if [ -t 1 ]; then
    C_RED=$'\033[31m'; C_GREEN=$'\033[32m'; C_YELLOW=$'\033[33m'
    C_CYAN=$'\033[36m'; C_BOLD=$'\033[1m'; C_RESET=$'\033[0m'
  fi
  if [ -t 2 ]; then E_RED=$'\033[31m'; E_RESET=$'\033[0m'; fi
fi
: "${C_RED=}" "${C_GREEN=}" "${C_YELLOW=}" "${C_CYAN=}" "${C_BOLD=}" "${C_RESET=}" "${E_RED=}" "${E_RESET=}"

info() { printf '%s%s%s\n' "$C_CYAN" "$*" "$C_RESET"; }
ok()   { printf '%s%s%s\n' "$C_GREEN" "$*" "$C_RESET"; }
warn() { printf '%s%s%s\n' "$C_YELLOW" "$*" "$C_RESET"; }
failed() { printf '%sFailed: %s%s\n' "$E_RED" "${1:-Undefined error}" "$E_RESET" >&2; exit 1; }

[ "$(uname -s)" = "Darwin" ] || failed "svc.sh supports macOS launchd only"
[ "$(id -u)" -ne 0 ] || failed "do not run with sudo; launchd user agents run as your user"

# The label follows RUNNER_NAME_PREFIX, so each supervisor instance gets its own service.
PREFIX=local
GRACE=60
if [ -f supervisor.env ]; then
  # shellcheck disable=SC1091
  vals=$( set -a; . ./supervisor.env >/dev/null 2>&1
          printf '%s %s' "${RUNNER_NAME_PREFIX:-local}" "${SHUTDOWN_GRACE:-60}" )
  PREFIX=${vals%% *}
  GRACE=${vals##* }
fi
case "$GRACE" in ''|*[!0-9]*) GRACE=60 ;; esac
PREFIX=$(printf '%s' "$PREFIX" | tr -c 'A-Za-z0-9._-' '_')

SVC_NAME="local.gha-supervisor.${PREFIX}"
DOMAIN="gui/$(id -u)"
TARGET="${DOMAIN}/${SVC_NAME}"
PLIST_DIR="${HOME}/Library/LaunchAgents"
PLIST_PATH="${PLIST_DIR}/${SVC_NAME}.plist"
LOG_DIR="${HOME}/Library/Logs/${SVC_NAME}"

xml() { printf '%s' "$1" | sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g'; }

installed() { [ -f "$PLIST_PATH" ]; }
loaded()    { launchctl print "$TARGET" >/dev/null 2>&1; }
disabled()  { launchctl print-disabled "$DOMAIN" 2>/dev/null \
                | grep -E "\"${SVC_NAME}\" => (disabled|true)" >/dev/null; }

need_installed() { installed || failed "not installed; run ./svc.sh install"; }

cmd_install() {
  installed && failed "already installed at ${PLIST_PATH}; run ./svc.sh uninstall first"
  [ -x ./supervisor.sh ] || failed "supervisor.sh not found or not executable in ${ROOT}"
  [ -f supervisor.env ] || failed "supervisor.env not found; copy supervisor.env.example and fill it in"

  # launchd starts agents with a minimal PATH. Put the docker directory on it.
  local docker_bin svc_path
  docker_bin=$(command -v docker) || failed "docker not found in PATH"
  svc_path="$(dirname "$docker_bin"):/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

  mkdir -p "$PLIST_DIR" "$LOG_DIR" || failed "cannot create ${PLIST_DIR} or ${LOG_DIR}"
  info "Creating ${PLIST_PATH}"
  # ExitTimeOut must exceed SHUTDOWN_GRACE, or launchd kills the supervisor mid-shutdown.
  cat > "$PLIST_PATH" <<EOF || failed "cannot write ${PLIST_PATH}"
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$(xml "$SVC_NAME")</string>
  <key>ProgramArguments</key>
  <array>
    <string>$(xml "${ROOT}/supervisor.sh")</string>
    <string>run</string>
  </array>
  <key>WorkingDirectory</key>
  <string>$(xml "$ROOT")</string>
  <key>EnvironmentVariables</key>
  <dict>
    <key>PATH</key>
    <string>$(xml "$svc_path")</string>
  </dict>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <true/>
  <key>ThrottleInterval</key>
  <integer>30</integer>
  <key>ExitTimeOut</key>
  <integer>$((GRACE + 30))</integer>
  <key>ProcessType</key>
  <string>Background</string>
  <key>StandardOutPath</key>
  <string>$(xml "${LOG_DIR}/supervisor.out.log")</string>
  <key>StandardErrorPath</key>
  <string>$(xml "${LOG_DIR}/supervisor.err.log")</string>
</dict>
</plist>
EOF
  if command -v plutil >/dev/null 2>&1; then
    plutil -lint "$PLIST_PATH" >/dev/null || { rm -f "$PLIST_PATH"; failed "generated plist is invalid"; }
  fi
  ok "svc install complete: ${SVC_NAME}"
  echo "Run ./svc.sh start to start it now. launchd also starts it at login."
}

cmd_uninstall() {
  need_installed
  cmd_stop
  rm -f "$PLIST_PATH" || failed "cannot delete ${PLIST_PATH}"
  ok "uninstalled ${SVC_NAME}; logs remain in ${LOG_DIR}"
}

cmd_start() {
  need_installed
  disabled && failed "service is disabled; run ./svc.sh enable first"
  if loaded; then
    info "starting ${SVC_NAME} (already loaded)"
    launchctl kickstart "$TARGET" || failed "kickstart failed"
  else
    info "starting ${SVC_NAME}"
    launchctl bootstrap "$DOMAIN" "$PLIST_PATH" || failed "bootstrap failed for ${PLIST_PATH}"
  fi
  cmd_status || true
}

cmd_stop() {
  need_installed
  if loaded; then
    info "stopping ${SVC_NAME} (waits up to $((GRACE + 30))s for runners to stop)"
    launchctl bootout "$TARGET" || failed "bootout failed for ${TARGET}"
  else
    warn "${SVC_NAME} is not running"
  fi
}

cmd_restart() {
  cmd_stop
  cmd_start
}

cmd_enable() {
  need_installed
  launchctl enable "$TARGET" || failed "enable failed"
  ok "enabled ${SVC_NAME}: launchd starts it at login. Run ./svc.sh start to start it now."
}

cmd_disable() {
  need_installed
  launchctl disable "$TARGET" || failed "disable failed"
  warn "disabled ${SVC_NAME}: launchd will not start it at login."
  echo "A running service keeps running. Run ./svc.sh stop to stop it."
}

# Exit status: 0 running, 3 installed but stopped, 4 not installed.
cmd_status() {
  printf '%sstatus %s:%s\n' "$C_BOLD" "$SVC_NAME" "$C_RESET"
  if ! installed; then
    printf '  %snot installed%s\n' "$C_RED" "$C_RESET"
    return 4
  fi
  echo "  plist:   ${PLIST_PATH}"
  if disabled; then printf '  enabled: %sno%s\n' "$C_YELLOW" "$C_RESET"; else printf '  enabled: %syes%s\n' "$C_GREEN" "$C_RESET"; fi
  if loaded; then
    launchctl print "$TARGET" 2>/dev/null \
      | grep -E '^\s*(state|pid|last exit code|runs) =' | sed 's/^[[:space:]]*/  /' \
      | sed -e "s/= running$/= ${C_GREEN}running${C_RESET}/" -e "s/= not running$/= ${C_YELLOW}not running${C_RESET}/"
    echo "  logs:    ${LOG_DIR}"
    if command -v docker >/dev/null 2>&1; then
      echo "  containers:"
      ./supervisor.sh status 2>&1 | sed 's/^/    /'
    fi
    return 0
  fi
  printf '  state = %sstopped%s\n' "$C_YELLOW" "$C_RESET"
  return 3
}

cmd_logs() {
  mkdir -p "$LOG_DIR" && touch "${LOG_DIR}/supervisor.out.log" "${LOG_DIR}/supervisor.err.log"
  exec tail -n 50 -F "${LOG_DIR}/supervisor.out.log" "${LOG_DIR}/supervisor.err.log"
}

usage() {
  echo "usage: $0 {install|uninstall|start|stop|restart|status|enable|disable|logs}" >&2
  exit 2
}

case "${1:-}" in
  install)   cmd_install ;;
  uninstall) cmd_uninstall ;;
  start)     cmd_start ;;
  stop)      cmd_stop ;;
  restart)   cmd_restart ;;
  status)    cmd_status ;;
  enable)    cmd_enable ;;
  disable)   cmd_disable ;;
  logs)      cmd_logs ;;
  *)         usage ;;
esac
