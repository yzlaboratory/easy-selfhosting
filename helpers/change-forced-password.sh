#!/usr/bin/env bash
#
# change-forced-password.sh
#
# Opt-in helper for VPS providers that force a root password change on the
# first SSH login. The main hardening script does not handle this flow and never
# hardcodes a password. Run this helper once, then run
# harden-vps-from-unix-machine.sh.
#
# This helper uses expect only for the interactive password-change dialogue. It
# reads every password with `read -rs` (no echo) and passes them to expect via
# environment variables, not command-line arguments.

set -euo pipefail

readonly SCRIPT_NAME="change-forced-password"

log() {
  printf '[%s] %s\n' "$SCRIPT_NAME" "$*" >&2
}

warn() {
  printf '[%s] WARNING: %s\n' "$SCRIPT_NAME" "$*" >&2
}

die() {
  printf '[%s] ERROR: %s\n' "$SCRIPT_NAME" "$*" >&2
  exit 1
}

usage() {
  cat <<'EOF'
Usage: change-forced-password.sh [options]

Options:
  -H, --host HOST       VPS IP address or hostname (required)
  -u, --user USER       SSH user (default: root)
  -p, --ssh-port PORT   SSH port (default: 22)
  -h, --help            Show this help
EOF
}

require_value() {
  [[ $# -ge 2 ]] || die "Missing value for $1"
}

HOST=""
USER_NAME="root"
SSH_PORT="22"

while (($# > 0)); do
  case "$1" in
    -H | --host)
      require_value "$@"
      HOST="$2"
      shift 2
      ;;
    -u | --user)
      require_value "$@"
      USER_NAME="$2"
      shift 2
      ;;
    -p | --ssh-port)
      require_value "$@"
      SSH_PORT="$2"
      shift 2
      ;;
    -h | --help)
      usage
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

command -v expect >/dev/null 2>&1 ||
  die "expect is required. Install it (macOS: brew install expect; Debian/Ubuntu: apt-get install expect)."
command -v ssh >/dev/null 2>&1 || die "ssh is required."

if [[ -z "$HOST" ]]; then
  [[ -t 0 ]] || die "--host is required when stdin is not a terminal."
  read -r -p "VPS IP address or hostname: " HOST
fi
[[ -n "$HOST" ]] || die "Host must not be empty."
[[ "$USER_NAME" =~ ^[a-z_][a-z0-9_-]*$ ]] || die "Invalid SSH user name."
[[ "$SSH_PORT" =~ ^[0-9]+$ ]] || die "SSH port must be numeric."
((SSH_PORT >= 1 && SSH_PORT <= 65535)) || die "SSH port must be between 1 and 65535."

[[ -t 0 ]] || die "This helper needs an interactive terminal."

printf 'Provider-forced password change for %s@%s\n' "$USER_NAME" "$HOST"
printf 'Passwords are read without echo and are never written to disk.\n\n'

read -rs -p "Current password: " HVPS_CURRENT
printf '\n'
read -rs -p "New password: " HVPS_NEW
printf '\n'
read -rs -p "Retype new password: " HVPS_CONFIRM
printf '\n'

[[ -n "$HVPS_CURRENT" ]] || die "Current password must not be empty."
[[ -n "$HVPS_NEW" ]] || die "New password must not be empty."
((${#HVPS_NEW} >= 8)) || die "New password must be at least 8 characters."
[[ "$HVPS_NEW" == "$HVPS_CONFIRM" ]] || die "New passwords do not match."
[[ "$HVPS_NEW" != "$HVPS_CURRENT" ]] || die "New password must differ from the current password."

export HVPS_HOST="$HOST"
export HVPS_USER="$USER_NAME"
export HVPS_PORT="$SSH_PORT"
export HVPS_CURRENT HVPS_NEW

cleanup() {
  unset HVPS_CURRENT HVPS_NEW HVPS_CONFIRM
  unset HVPS_HOST HVPS_USER HVPS_PORT
}
trap cleanup EXIT

log "Connecting to ${USER_NAME}@${HOST}:${SSH_PORT}"
log "If the server does not force a password change, this helper is unnecessary."

expect <<'EOF'
set timeout 45
log_user 1

set host    $env(HVPS_HOST)
set user    $env(HVPS_USER)
set port    $env(HVPS_PORT)
set current $env(HVPS_CURRENT)
set new     $env(HVPS_NEW)

spawn ssh \
  -o StrictHostKeyChecking=accept-new \
  -o PreferredAuthentications=password,keyboard-interactive \
  -o PubkeyAuthentication=no \
  -o NumberOfPasswordPrompts=1 \
  -p $port \
  "$user@$host"

expect {
    -re "(?i)current (unix )?password:" {
        send "$current\r"
        exp_continue
    }
    -re "(?i)retype new password:" {
        send "$new\r"
        exp_continue
    }
    -re "(?i)new password:" {
        send "$new\r"
        exp_continue
    }
    -re "(?i)password:" {
        send "$current\r"
        exp_continue
    }
    -re "\[#$%\] $" {
        send "exit\r"
        exp_continue
    }
    timeout {
        puts stderr "\nTimed out waiting for the password-change dialogue."
        exit 1
    }
    eof {
        # Normal end of session.
    }
}
EOF

log "Password change dialogue finished."
log "Next: run ./harden-vps-from-unix-machine.sh --host ${HOST} --name <name>"
