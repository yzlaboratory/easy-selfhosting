#!/usr/bin/env bash
#
# harden-vps-from-unix-machine.sh
#
# Bootstrap and harden a fresh Ubuntu/Debian VPS from a Unix-like workstation.
# The script:
#   1. generates (or reuses) an ed25519 key for the server,
#   2. establishes initial SSH access,
#   3. copies remote-harden-vps.sh to the server,
#   4. runs it as root, and
#   5. verifies key-only access as the non-root deploy user.
#
# No password is stored or hardcoded. If the server still uses password
# authentication, ssh-copy-id prompts for it interactively. Providers that force
# a password change on first login are handled by the separate opt-in helper:
# helpers/change-forced-password.sh

set -euo pipefail

readonly SCRIPT_NAME="harden-vps"
SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
readonly SCRIPT_DIR
REMOTE_SCRIPT="${SCRIPT_DIR}/remote-harden-vps.sh"
readonly REMOTE_SCRIPT

HOST=""
NAME=""
ADMIN_USER="root"
DEPLOY_USER="deploy"
SSH_PORT="22"
SWAP_SIZE="2G"
IDENTITY=""
WITH_DOCKER=1
DO_UPGRADE=1
ASSUME_YES=0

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
Usage: harden-vps-from-unix-machine.sh [options]

Options:
  -H, --host HOST         VPS IPv4 address or hostname (required)
  -n, --name NAME         Short name for the ~/.ssh/config entry and key name
  -u, --admin-user USER   Existing SSH user used for bootstrap (default: root)
      --deploy-user USER  Non-root user to create/update (default: deploy)
  -p, --ssh-port PORT     SSH port (default: 22)
  -i, --identity PATH     SSH private key path (default: ~/.ssh/id_ed25519_NAME)
      --swap-size SIZE    Swapfile size, e.g. 2G or 512M; 0 disables (default: 2G)
      --with-docker       Install Docker and configure log rotation (default)
      --no-docker         Do not install/configure Docker
      --upgrade           Run apt-get upgrade before hardening (default)
      --no-upgrade        Do not run apt-get upgrade
  -y, --yes               Do not ask for confirmation
  -h, --help              Show this help

Examples:
  ./harden-vps-from-unix-machine.sh --host 203.0.113.10 --name myvps
  ./harden-vps-from-unix-machine.sh -H vps.example.com -n web1 --no-docker

If the provider forces a password change on first login, run:
  ./helpers/change-forced-password.sh --host 203.0.113.10
EOF
}

require_value() {
  [[ $# -ge 2 ]] || die "Missing value for $1"
}

while (($# > 0)); do
  case "$1" in
    -H | --host)
      require_value "$@"
      HOST="$2"
      shift 2
      ;;
    -n | --name)
      require_value "$@"
      NAME="$2"
      shift 2
      ;;
    -u | --admin-user)
      require_value "$@"
      ADMIN_USER="$2"
      shift 2
      ;;
    --deploy-user)
      require_value "$@"
      DEPLOY_USER="$2"
      shift 2
      ;;
    -p | --ssh-port)
      require_value "$@"
      SSH_PORT="$2"
      shift 2
      ;;
    -i | --identity)
      require_value "$@"
      IDENTITY="$2"
      shift 2
      ;;
    --swap-size)
      require_value "$@"
      SWAP_SIZE="$2"
      shift 2
      ;;
    --with-docker)
      WITH_DOCKER=1
      shift
      ;;
    --no-docker)
      WITH_DOCKER=0
      shift
      ;;
    --upgrade)
      DO_UPGRADE=1
      shift
      ;;
    --no-upgrade)
      DO_UPGRADE=0
      shift
      ;;
    -y | --yes)
      ASSUME_YES=1
      shift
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

require_cmd() {
  command -v "$1" >/dev/null 2>&1 || die "Required command not found: $1"
}

require_cmd ssh
require_cmd ssh-keygen
require_cmd scp

[[ -f "$REMOTE_SCRIPT" ]] || die "Missing remote script: $REMOTE_SCRIPT"

if [[ -z "$HOST" ]]; then
  [[ -t 0 ]] || die "--host is required when stdin is not a terminal."
  read -r -p "VPS IP address or hostname: " HOST
fi
[[ -n "$HOST" ]] || die "Host must not be empty."
[[ "$HOST" != *[[:space:]]* ]] || die "Host must not contain whitespace."
[[ "$HOST" != *:* ]] ||
  die "IPv6 addresses are not supported yet; use an IPv4 address or hostname and --ssh-port for a non-default port."
[[ "$HOST" != *@* ]] || die "Host must not contain '@'."
[[ "$HOST" =~ ^[A-Za-z0-9._-]+$ ]] ||
  die "Host may only contain letters, digits, dots, underscores, and dashes."

if [[ -z "$NAME" ]]; then
  NAME="${HOST//[.:]/-}"
fi
[[ "$NAME" =~ ^[A-Za-z0-9._-]+$ ]] ||
  die "Name may only contain letters, digits, dots, underscores, and dashes."

[[ "$ADMIN_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] ||
  die "Invalid admin user name."
[[ "$DEPLOY_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] ||
  die "Invalid deploy user name."
[[ "$DEPLOY_USER" != "root" ]] || die "The deploy user must not be root."
[[ "$SSH_PORT" =~ ^[0-9]+$ ]] || die "SSH port must be numeric."
((SSH_PORT >= 1 && SSH_PORT <= 65535)) || die "SSH port must be between 1 and 65535."

if [[ "$SWAP_SIZE" != "0" && "$SWAP_SIZE" != "none" ]]; then
  [[ "$SWAP_SIZE" =~ ^[1-9][0-9]*[MG]$ ]] ||
    die "Swap size must look like 2G or 512M (or 0/none to disable)."
fi

if [[ -z "$IDENTITY" ]]; then
  IDENTITY="${HOME}/.ssh/id_ed25519_${NAME}"
fi

log "Host:        ${HOST}"
log "SSH user:    ${ADMIN_USER} (bootstrap) -> ${DEPLOY_USER} (deploy)"
log "SSH port:    ${SSH_PORT}"
log "Key:         ${IDENTITY}"
log "Swap:        ${SWAP_SIZE}"
log "Docker:      $([[ "$WITH_DOCKER" -eq 1 ]] && echo yes || echo no)"
log "Apt upgrade: $([[ "$DO_UPGRADE" -eq 1 ]] && echo yes || echo no)"

if ((ASSUME_YES == 0)); then
  [[ -t 0 ]] || die "Refusing to run non-interactively without --yes."
  read -r -p "Proceed with hardening ${HOST}? [y/N] " answer
  [[ "$answer" =~ ^[Yy]$ ]] || die "Aborted."
fi

mkdir -p "${HOME}/.ssh"
chmod 0700 "${HOME}/.ssh"

if [[ -f "$IDENTITY" ]]; then
  log "Using existing SSH key: ${IDENTITY}"
else
  log "Generating SSH key: ${IDENTITY}"
  ssh-keygen -t ed25519 -a 100 -f "$IDENTITY" -N "" -C "harden-vps:${NAME}"
  chmod 0600 "$IDENTITY"
fi

[[ -f "${IDENTITY}.pub" ]] || die "Public key not found: ${IDENTITY}.pub"

SSH_OPTS=(
  -o StrictHostKeyChecking=accept-new
  -o ConnectTimeout=15
  -o ServerAliveInterval=30
  -o IdentitiesOnly=yes
  -p "$SSH_PORT"
)

# Try the key first. If it is not installed yet, ssh-copy-id performs an
# interactive password login. This script never sees or stores the password.
if ! ssh "${SSH_OPTS[@]}" -i "$IDENTITY" -o BatchMode=yes \
  "${ADMIN_USER}@${HOST}" true 2>/dev/null; then
  require_cmd ssh-copy-id
  log "Key login is not available yet; copying the public key."
  log "You may be prompted for the ${ADMIN_USER} password."
  if ! ssh-copy-id -i "${IDENTITY}.pub" -p "$SSH_PORT" \
    -o StrictHostKeyChecking=accept-new "${ADMIN_USER}@${HOST}"; then
    die "Could not install the key. If the host key changed, run 'ssh-keygen -R ${HOST}' and retry. If the provider forces a password change on first login, run helpers/change-forced-password.sh first, then re-run this script."
  fi
  ssh "${SSH_OPTS[@]}" -i "$IDENTITY" -o BatchMode=yes \
    "${ADMIN_USER}@${HOST}" true ||
    die "Key login still failed after ssh-copy-id."
fi

log "SSH key login works for ${ADMIN_USER}@${HOST}"

# Add or refresh a clearly delimited entry in ~/.ssh/config. Existing entries
# written by older versions of this script are left alone; the warning below
# tells the operator how to clean them up.
SSH_CONFIG="${HOME}/.ssh/config"
touch "$SSH_CONFIG"
chmod 0600 "$SSH_CONFIG"

begin_marker="# >>> harden-vps:${NAME} >>>"
end_marker="# <<< harden-vps:${NAME} <<<"

if grep -qF "$begin_marker" "$SSH_CONFIG"; then
  tmp_config="$(mktemp "${TMPDIR:-/tmp}/harden-vps-config.XXXXXX")"
  awk -v begin="$begin_marker" -v end="$end_marker" '
    $0 == begin { skip = 1; next }
    $0 == end   { skip = 0; next }
    !skip       { print }
  ' "$SSH_CONFIG" >"$tmp_config"
  mv "$tmp_config" "$SSH_CONFIG"
  chmod 0600 "$SSH_CONFIG"
elif grep -qE "^[[:space:]]*Host[[:space:]]+${NAME}([[:space:]]|$)" "$SSH_CONFIG"; then
  warn "An unmanaged Host ${NAME} entry already exists in ${SSH_CONFIG}."
  warn "SSH uses the first matching entry; remove or update the old entry if 'ssh ${NAME}' does not use ${DEPLOY_USER}."
fi

# Keep the appended block on its own line even if the existing file has no
# trailing newline.
if [[ -s "$SSH_CONFIG" ]] && [[ "$(tail -c 1 "$SSH_CONFIG" | wc -l | tr -d ' ')" == "0" ]]; then
  printf '\n' >>"$SSH_CONFIG"
fi

{
  printf '%s\n' "$begin_marker"
  printf 'Host %s\n' "$NAME"
  printf '  HostName %s\n' "$HOST"
  printf '  User %s\n' "$DEPLOY_USER"
  printf '  Port %s\n' "$SSH_PORT"
  printf '  IdentityFile "%s"\n' "$IDENTITY"
  printf '  IdentitiesOnly yes\n'
  printf '  AddKeysToAgent yes\n'
  printf '  ServerAliveInterval 60\n'
  printf '%s\n' "$end_marker"
} >>"$SSH_CONFIG"

REMOTE_SCRIPT_NAME="harden-vps-remote.$$.sh"
REMOTE_PUBKEY_NAME="harden-vps-key.$$.pub"
REMOTE_SCRIPT_PATH="/tmp/${REMOTE_SCRIPT_NAME}"
REMOTE_PUBKEY_PATH="/tmp/${REMOTE_PUBKEY_NAME}"

SCP_OPTS=(
  -o StrictHostKeyChecking=accept-new
  -o ConnectTimeout=15
  -o IdentitiesOnly=yes
  -P "$SSH_PORT"
)

log "Copying the hardening script to the server"
scp "${SCP_OPTS[@]}" -i "$IDENTITY" \
  "$REMOTE_SCRIPT" "${ADMIN_USER}@${HOST}:${REMOTE_SCRIPT_PATH}"
scp "${SCP_OPTS[@]}" -i "$IDENTITY" \
  "${IDENTITY}.pub" "${ADMIN_USER}@${HOST}:${REMOTE_PUBKEY_PATH}"

remote_args=(
  --deploy-user "$DEPLOY_USER"
  --pubkey "$REMOTE_PUBKEY_PATH"
  --ssh-port "$SSH_PORT"
  --swap-size "$SWAP_SIZE"
)
if ((WITH_DOCKER == 1)); then
  remote_args+=(--with-docker)
else
  remote_args+=(--no-docker)
fi
if ((DO_UPGRADE == 1)); then
  remote_args+=(--upgrade)
else
  remote_args+=(--no-upgrade)
fi

printf -v remote_args_q '%q ' "${remote_args[@]}"

if [[ "$ADMIN_USER" == "root" ]]; then
  remote_command="bash $(printf '%q' "$REMOTE_SCRIPT_PATH") ${remote_args_q}"
else
  remote_command="sudo bash $(printf '%q' "$REMOTE_SCRIPT_PATH") ${remote_args_q}"
fi

if [[ -t 0 ]]; then
  tty_opt=(-t)
else
  tty_opt=(-T)
fi

log "Running remote hardening (this may take several minutes)"
ssh "${SSH_OPTS[@]}" -i "$IDENTITY" "${tty_opt[@]}" \
  "${ADMIN_USER}@${HOST}" "$remote_command"

# Verify the new account before declaring success. This also proves that the
# NOPASSWD sudoers drop-in works.
log "Verifying key-only access as ${DEPLOY_USER}"
if ssh "${SSH_OPTS[@]}" -i "$IDENTITY" -o BatchMode=yes -o IdentitiesOnly=yes \
  "${DEPLOY_USER}@${HOST}" 'sudo -n true'; then
  log "Verified: ssh ${DEPLOY_USER}@${HOST} and passwordless sudo work."
else
  warn "Could not verify ${DEPLOY_USER}@${HOST} with the uploaded key."
  warn "Use the provider console or root key login to inspect /var/log/auth.log before disconnecting."
fi

# Best-effort cleanup of the temporary files on the server.
ssh "${SSH_OPTS[@]}" -i "$IDENTITY" -o BatchMode=yes \
  "${ADMIN_USER}@${HOST}" \
  "rm -f $(printf '%q' "$REMOTE_SCRIPT_PATH") $(printf '%q' "$REMOTE_PUBKEY_PATH")" \
  >/dev/null 2>&1 || warn "Could not remove temporary files from the server."

printf '\n'
log "Done."
cat <<EOF

Try it now:
  ssh ${NAME}

Useful checks on the server:
  sudo ufw status verbose
  sudo fail2ban-client status sshd
  sudo sshd -T | grep -E '^(passwordauthentication|permitrootlogin|port) '
  swapon --show
  journalctl --disk-usage

Recovery:
  Root key login is still allowed (PermitRootLogin prohibit-password). If you
  lose deploy access, log in as root with ${IDENTITY} or use the provider
  console, then inspect:
    /etc/ssh/sshd_config.d/00-harden-vps.conf
    /var/backups/harden-vps/
EOF
