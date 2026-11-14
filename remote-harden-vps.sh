#!/usr/bin/env bash
#
# remote-harden-vps.sh
#
# Runs on a fresh Ubuntu/Debian VPS as root. It is normally copied there and
# invoked by harden-vps-from-unix-machine.sh, but it can also be run directly
# from a root shell:
#
#   sudo bash remote-harden-vps.sh \
#     --deploy-user deploy \
#     --pubkey /path/to/id_ed25519.pub
#
# The script is idempotent: re-running it replaces its own drop-in files and
# skips work that is already in place.

set -euo pipefail

readonly SCRIPT_NAME="remote-harden-vps"
readonly SSHD_DROPIN="/etc/ssh/sshd_config.d/00-harden-vps.conf"
readonly FAIL2BAN_JAIL="/etc/fail2ban/jail.d/00-harden-vps.local"
readonly AUTO_UPGRADES="/etc/apt/apt.conf.d/20auto-upgrades"
readonly DOCKER_DAEMON_JSON="/etc/docker/daemon.json"
readonly JOURNALD_DROPIN="/etc/systemd/journald.conf.d/00-harden-vps.conf"
readonly SYSCTL_FILE="/etc/sysctl.d/99-harden-vps.conf"

BACKUP_DIR="/var/backups/harden-vps/$(date -u +%Y%m%dT%H%M%SZ)"
CONFIG_CHANGED=0

DEPLOY_USER="deploy"
PUBKEY_FILE=""
SSH_PORT="22"
SWAP_SIZE="2G"
WITH_DOCKER=1
DO_UPGRADE=1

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
Usage: remote-harden-vps.sh [options]

Options:
  --deploy-user USER    Non-root user to create/update (default: deploy)
  --pubkey FILE         Public key file to install for the deploy user (required)
  --ssh-port PORT       SSH port to allow through UFW (default: 22)
  --swap-size SIZE      Swapfile size, e.g. 2G or 512M; 0 disables (default: 2G)
  --with-docker         Install Docker and configure log rotation (default)
  --no-docker           Do not install/configure Docker
  --upgrade             Run apt-get upgrade before hardening (default)
  --no-upgrade          Do not run apt-get upgrade
  -h, --help            Show this help
EOF
}

require_value() {
  [[ $# -ge 2 ]] || die "Missing value for $1"
}

while (($# > 0)); do
  case "$1" in
    --deploy-user)
      require_value "$@"
      DEPLOY_USER="$2"
      shift 2
      ;;
    --pubkey)
      require_value "$@"
      PUBKEY_FILE="$2"
      shift 2
      ;;
    --ssh-port)
      require_value "$@"
      SSH_PORT="$2"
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
    -h | --help)
      usage
      exit 0
      ;;
    *)
      die "Unknown argument: $1"
      ;;
  esac
done

if [[ $EUID -ne 0 ]]; then
  die "This script must run as root (use sudo)."
fi

if [[ ! -r /etc/os-release ]]; then
  die "Cannot read /etc/os-release; this does not look like a supported Linux system."
fi

# shellcheck source=/dev/null
. /etc/os-release
case "${ID:-}" in
  ubuntu | debian) ;;
  *) die "Unsupported OS '${ID:-unknown}'. This script supports Ubuntu and Debian." ;;
esac

[[ -n "$PUBKEY_FILE" ]] || die "--pubkey is required"
[[ -r "$PUBKEY_FILE" ]] || die "Public key file not readable: $PUBKEY_FILE"

[[ "$DEPLOY_USER" =~ ^[a-z_][a-z0-9_-]*$ ]] ||
  die "Invalid deploy user name: $DEPLOY_USER"
[[ "$DEPLOY_USER" != "root" ]] || die "The deploy user must not be root."

[[ "$SSH_PORT" =~ ^[0-9]+$ ]] || die "SSH port must be numeric."
((SSH_PORT >= 1 && SSH_PORT <= 65535)) || die "SSH port must be between 1 and 65535."

if [[ "$SWAP_SIZE" != "0" && "$SWAP_SIZE" != "none" ]]; then
  [[ "$SWAP_SIZE" =~ ^[1-9][0-9]*[MG]$ ]] ||
    die "Swap size must look like 2G or 512M (or 0/none to disable)."
fi

command -v sshd >/dev/null 2>&1 ||
  die "sshd is not installed; refusing to change SSH configuration."

apt_update() {
  log "Refreshing package lists"
  DEBIAN_FRONTEND=noninteractive apt-get update -y
}

apt_install() {
  log "Installing packages: $*"
  DEBIAN_FRONTEND=noninteractive apt-get install -y \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold \
    "$@"
}

apt_upgrade() {
  log "Upgrading installed packages"
  DEBIAN_FRONTEND=noninteractive apt-get upgrade -y \
    -o Dpkg::Options::=--force-confdef \
    -o Dpkg::Options::=--force-confold
}

# Copy an existing file into this run's backup directory so an operator can
# recover the previous configuration. The absolute path is mirrored below the
# backup directory to avoid basename collisions.
backup_file() {
  local file="$1"
  [[ -e "$file" ]] || return 0
  local dest="$BACKUP_DIR/${file#/}"
  install -d -m 0700 "$(dirname "$dest")"
  cp -a "$file" "$dest"
}

restore_file() {
  local file="$1"
  local backup="$BACKUP_DIR/${file#/}"
  if [[ -e "$backup" ]]; then
    cp -a "$backup" "$file"
  else
    rm -f "$file"
  fi
}

# Write stdin to a file only if the content changed. Sets CONFIG_CHANGED=1 when
# it writes, so callers can decide whether a service needs restarting.
install_config() {
  local path="$1"
  local mode="$2"
  local tmp
  tmp="$(mktemp)"
  cat >"$tmp"
  if [[ -f "$path" ]] && cmp -s "$tmp" "$path"; then
    chmod "$mode" "$path"
    rm -f "$tmp"
    return 0
  fi
  backup_file "$path"
  install -D -m "$mode" "$tmp" "$path"
  rm -f "$tmp"
  CONFIG_CHANGED=1
  return 0
}

create_deploy_user() {
  log "Ensuring deploy user '$DEPLOY_USER' exists"

  if ! id -u "$DEPLOY_USER" >/dev/null 2>&1; then
    useradd --create-home --shell /bin/bash \
      --comment "harden-vps deploy user" "$DEPLOY_USER"
  fi

  usermod --shell /bin/bash "$DEPLOY_USER"
  groupadd -f sudo
  usermod -aG sudo "$DEPLOY_USER"

  local sudoers_file="/etc/sudoers.d/90-harden-vps-${DEPLOY_USER}"
  install_config "$sudoers_file" 0440 <<EOF
# Managed by harden-vps. Remove this file to require a password for sudo.
${DEPLOY_USER} ALL=(ALL) NOPASSWD:ALL
EOF
  if ! visudo -cf "$sudoers_file" >/dev/null; then
    restore_file "$sudoers_file"
    die "Generated sudoers file failed validation: $sudoers_file"
  fi

  install_key_for_user "$DEPLOY_USER"
  # Keep root key access as a recovery path. Password login for root is still
  # disabled by the sshd drop-in (PermitRootLogin prohibit-password).
  install_key_for_user root
}

install_key_for_user() {
  local user="$1"
  local user_home user_group
  user_home="$(getent passwd "$user" | awk -F: '{print $6}')"
  user_group="$(id -gn "$user")"
  [[ -n "$user_home" && -d "$user_home" ]] ||
    die "Could not determine home directory for $user"

  install -d -m 0700 -o "$user" -g "$user_group" "$user_home/.ssh"
  local authorized_keys="$user_home/.ssh/authorized_keys"
  touch "$authorized_keys"
  chown "$user:$user_group" "$authorized_keys"
  chmod 0600 "$authorized_keys"

  local key added=0
  while IFS= read -r key || [[ -n "$key" ]]; do
    key="${key%$'\r'}"
    [[ -z "$key" || "$key" == \#* ]] && continue
    [[ "$key" =~ ^(ssh|ecdsa|sk)- ]] ||
      die "Refusing to install invalid public key from $PUBKEY_FILE"
    if ! grep -qxF -- "$key" "$authorized_keys"; then
      printf '%s\n' "$key" >>"$authorized_keys"
      added=1
    fi
  done <"$PUBKEY_FILE"

  grep -qE '^(ssh|ecdsa|sk)-' "$authorized_keys" ||
    die "No valid public key was installed for $user"

  if ((added == 1)); then
    log "Installed public key for $user"
  else
    log "Public key already present for $user"
  fi
}

remove_legacy_firewall_cron() {
  command -v crontab >/dev/null 2>&1 || return 0
  if ! crontab -l -u root 2>/dev/null | grep -qF '/opt/firewall.sh'; then
    return 0
  fi

  log "Removing legacy /opt/firewall.sh entries from root's crontab"
  local tmp
  tmp="$(mktemp)"
  crontab -l -u root 2>/dev/null | grep -vF '/opt/firewall.sh' >"$tmp" || true
  if [[ -s "$tmp" ]]; then
    crontab -u root "$tmp"
  else
    crontab -r -u root 2>/dev/null || true
  fi
  rm -f "$tmp"
}

configure_ufw() {
  log "Configuring UFW"
  ufw default deny incoming >/dev/null
  ufw default allow outgoing >/dev/null
  ufw logging low >/dev/null

  ufw allow "${SSH_PORT}/tcp" comment 'OpenSSH' >/dev/null
  if [[ "$SSH_PORT" != "22" ]]; then
    # Keep the standard port as a temporary recovery path when moving SSH.
    ufw allow 22/tcp comment 'OpenSSH recovery' >/dev/null
  fi
  ufw allow 80/tcp comment 'HTTP' >/dev/null
  ufw allow 443/tcp comment 'HTTPS' >/dev/null

  ufw --force enable >/dev/null
  log "UFW enabled (SSH/${SSH_PORT}, 80/tcp, 443/tcp)"
}

configure_ssh() {
  log "Configuring SSH drop-in"

  local include_line
  include_line='Include /etc/ssh/sshd_config.d/*.conf'
  if ! grep -Eq '^[[:space:]]*Include[[:space:]]+/etc/ssh/sshd_config\.d/\*\.conf([[:space:]]|$)' /etc/ssh/sshd_config; then
    die "/etc/ssh/sshd_config does not include the drop-in directory. Add '${include_line}' and re-run."
  fi

  install -d -m 0755 /etc/ssh/sshd_config.d
  install -d -m 0755 /run/sshd
  backup_file "$SSHD_DROPIN"

  CONFIG_CHANGED=0
  install_config "$SSHD_DROPIN" 0644 <<EOF
# Managed by harden-vps. Re-run the hardening script to update this file.
# The leading 00- makes this file win over cloud-init and other drop-ins.
Port ${SSH_PORT}
PubkeyAuthentication yes
PasswordAuthentication no
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PermitRootLogin prohibit-password
MaxAuthTries 3
MaxSessions 10
LoginGraceTime 30
X11Forwarding no
AllowAgentForwarding no
PermitTunnel no
ClientAliveInterval 300
ClientAliveCountMax 2
UseDNS no
EOF

  if ! sshd -t; then
    warn "sshd rejected the new configuration; restoring the previous file"
    restore_file "$SSHD_DROPIN"
    sshd -t || true
    die "SSH configuration validation failed; sshd was not reloaded."
  fi

  # sshd uses the first value it sees. Verify the effective configuration, not
  # just that the file parses, so an Include ordering problem cannot lock us out.
  local effective
  if ! effective="$(sshd -T -f /etc/ssh/sshd_config 2>/dev/null)"; then
    warn "Could not read the effective sshd configuration; restoring"
    restore_file "$SSHD_DROPIN"
    sshd -t || true
    die "Effective SSH configuration check failed; sshd was not reloaded."
  fi
  local ok=1
  grep -qx 'passwordauthentication no' <<<"$effective" || ok=0
  grep -qx 'pubkeyauthentication yes' <<<"$effective" || ok=0
  grep -qx 'kbdinteractiveauthentication no' <<<"$effective" || ok=0
  grep -Eq '^permitrootlogin (prohibit-password|without-password)$' <<<"$effective" || ok=0
  grep -qx "port ${SSH_PORT}" <<<"$effective" || ok=0

  if ((ok == 0)); then
    warn "Effective sshd configuration does not match the drop-in; restoring"
    restore_file "$SSHD_DROPIN"
    sshd -t || true
    die "Effective SSH configuration verification failed; sshd was not reloaded."
  fi

  if ! reload_ssh; then
    warn "Failed to reload sshd; restoring the previous configuration"
    restore_file "$SSHD_DROPIN"
    sshd -t || true
    reload_ssh || true
    die "Could not reload sshd safely."
  fi

  if [[ "$SSH_PORT" != "22" ]] && systemctl is-active --quiet ssh.socket 2>/dev/null; then
    warn "ssh.socket is active; a custom Port may not take effect until the socket unit is configured."
    warn "Port 22 remains open in UFW as a recovery path."
  fi

  log "SSH configured and reloaded (key-only authentication)"
}

reload_ssh() {
  if systemctl is-active --quiet ssh.service 2>/dev/null; then
    systemctl reload ssh
  elif systemctl is-active --quiet sshd.service 2>/dev/null; then
    systemctl reload sshd
  elif systemctl is-active --quiet ssh.socket 2>/dev/null; then
    # Socket-activated sshd does not read Port changes on a plain reload.
    systemctl restart ssh.socket
  else
    warn "Could not find an active ssh/sshd unit to reload"
    return 1
  fi
}

configure_fail2ban() {
  log "Configuring fail2ban"

  install -d -m 0755 /etc/fail2ban/jail.d
  backup_file "$FAIL2BAN_JAIL"

  local fail2ban_ports="$SSH_PORT"
  if [[ "$SSH_PORT" != "22" ]]; then
    fail2ban_ports="22,${SSH_PORT}"
  fi

  CONFIG_CHANGED=0
  install_config "$FAIL2BAN_JAIL" 0644 <<EOF
# Managed by harden-vps.
[DEFAULT]
bantime = 1h
findtime = 10m
maxretry = 5
backend = systemd
ignoreip = 127.0.0.1/8 ::1

[sshd]
enabled = true
port = ${fail2ban_ports}
backend = systemd
EOF

  if ! fail2ban-client -t >/dev/null 2>&1; then
    warn "fail2ban rejected the generated jail; restoring the previous file"
    restore_file "$FAIL2BAN_JAIL"
    die "fail2ban configuration validation failed."
  fi

  systemctl enable fail2ban >/dev/null 2>&1 || true
  if ! systemctl restart fail2ban; then
    restore_file "$FAIL2BAN_JAIL"
    systemctl restart fail2ban || true
    die "fail2ban did not start. Check: journalctl -u fail2ban"
  fi
  systemctl is-active --quiet fail2ban ||
    die "fail2ban did not start. Check: journalctl -u fail2ban"
  log "fail2ban enabled for the sshd jail"
}

configure_unattended_upgrades() {
  log "Configuring unattended-upgrades"

  CONFIG_CHANGED=0
  install_config "$AUTO_UPGRADES" 0644 <<'EOF'
// Managed by harden-vps.
APT::Periodic::Update-Package-Lists "1";
APT::Periodic::Unattended-Upgrade "1";
APT::Periodic::AutocleanInterval "7";
EOF

  systemctl enable --now unattended-upgrades.service >/dev/null 2>&1 || true
  systemctl enable --now apt-daily.timer >/dev/null 2>&1 || true
  systemctl enable --now apt-daily-upgrade.timer >/dev/null 2>&1 || true
  log "Automatic security updates enabled (automatic reboot is not enabled)"
}

configure_docker() {
  if ((WITH_DOCKER == 0)); then
    log "Skipping Docker installation"
    return 0
  fi

  if ! command -v docker >/dev/null 2>&1; then
    log "Installing Docker from the official repository"

    install -d -m 0755 /etc/apt/keyrings
    local keyring="/etc/apt/keyrings/docker.asc"
    if [[ ! -s "$keyring" ]]; then
      curl -fsSL --retry 3 --retry-delay 2 \
        "https://download.docker.com/linux/${ID}/gpg" -o "$keyring"
      chmod a+r "$keyring"
    fi
    if ! gpg --batch --show-keys --with-colons "$keyring" >/dev/null 2>&1; then
      rm -f "$keyring"
      die "The Docker GPG key at $keyring is not a valid OpenPGP key."
    fi

    local arch codename
    arch="$(dpkg --print-architecture)"
    codename="${UBUNTU_CODENAME:-${VERSION_CODENAME:-}}"
    [[ -n "$codename" ]] || die "Could not determine the distribution codename."

    CONFIG_CHANGED=0
    install_config /etc/apt/sources.list.d/docker.list 0644 <<EOF
deb [arch=${arch} signed-by=${keyring}] https://download.docker.com/linux/${ID} ${codename} stable
EOF
    apt_update

    apt_install docker-ce docker-ce-cli containerd.io \
      docker-buildx-plugin docker-compose-plugin
  else
    log "Docker is already installed"
  fi

  install -d -m 0755 /etc/docker

  local desired tmp
  desired='{"log-driver":"json-file","log-opts":{"max-size":"10m","max-file":"3"},"live-restore":true}'
  tmp="$(mktemp)"

  if [[ -s "$DOCKER_DAEMON_JSON" ]]; then
    if ! jq -e . "$DOCKER_DAEMON_JSON" >/dev/null 2>&1; then
      rm -f "$tmp"
      die "Existing $DOCKER_DAEMON_JSON is not valid JSON; refusing to overwrite it."
    fi
    if ! jq -e 'type == "object"' "$DOCKER_DAEMON_JSON" >/dev/null 2>&1; then
      rm -f "$tmp"
      die "Existing $DOCKER_DAEMON_JSON is not a JSON object; refusing to overwrite it."
    fi
    jq --argjson desired "$desired" '. * $desired' \
      "$DOCKER_DAEMON_JSON" >"$tmp"
  else
    printf '%s\n' "$desired" | jq . >"$tmp"
  fi

  if ! jq -e . "$tmp" >/dev/null 2>&1; then
    rm -f "$tmp"
    die "Generated Docker daemon configuration is not valid JSON."
  fi

  CONFIG_CHANGED=0
  if [[ -f "$DOCKER_DAEMON_JSON" ]] && cmp -s "$tmp" "$DOCKER_DAEMON_JSON"; then
    rm -f "$tmp"
  else
    backup_file "$DOCKER_DAEMON_JSON"
    install -D -m 0644 "$tmp" "$DOCKER_DAEMON_JSON"
    rm -f "$tmp"
    CONFIG_CHANGED=1
  fi

  systemctl enable docker >/dev/null 2>&1 || true
  if ((CONFIG_CHANGED == 1)); then
    if ! systemctl restart docker; then
      warn "Docker failed to start with the new daemon.json; restoring the previous file"
      restore_file "$DOCKER_DAEMON_JSON"
      systemctl restart docker || true
      die "Docker did not start with the generated configuration."
    fi
  else
    systemctl start docker
  fi
  systemctl is-active --quiet docker ||
    die "Docker did not start. Check: journalctl -u docker"
  log "Docker installed with json-file log rotation (10m x 3)"
}

ensure_swap_fstab() {
  if ! grep -qE '^[[:space:]]*/swapfile[[:space:]]' /etc/fstab; then
    printf '/swapfile none swap sw 0 0\n' >>/etc/fstab
  fi
}

configure_swap() {
  if [[ "$SWAP_SIZE" == "0" || "$SWAP_SIZE" == "none" ]]; then
    log "Skipping swapfile creation"
    return 0
  fi

  local mb
  case "$SWAP_SIZE" in
    *G) mb=$((10#${SWAP_SIZE%G} * 1024)) ;;
    *M) mb=$((10#${SWAP_SIZE%M})) ;;
    *) die "Unsupported swap size: $SWAP_SIZE" ;;
  esac
  ((mb > 0)) || die "Swap size must be greater than zero."

  if swapon --show=NAME --noheadings 2>/dev/null | grep -qx '/swapfile'; then
    local active_mb
    active_mb=$(($(stat -c %s /swapfile) / 1024 / 1024))
    if ((active_mb == mb)); then
      log "Swapfile is already active at the requested size"
      ensure_swap_fstab
      return 0
    fi
    log "Resizing active /swapfile from ${active_mb}M to ${SWAP_SIZE}"
    swapoff /swapfile
    rm -f /swapfile
  fi

  if [[ -n "$(swapon --show --noheadings 2>/dev/null)" ]]; then
    log "Another swap device is active; leaving swap configuration alone"
    return 0
  fi

  if [[ -f /swapfile ]]; then
    local current_mb
    current_mb=$(($(stat -c %s /swapfile) / 1024 / 1024))
    if ((current_mb != mb)); then
      log "Recreating /swapfile at ${SWAP_SIZE}"
      rm -f /swapfile
    fi
  fi

  if [[ ! -f /swapfile ]]; then
    local avail_mb
    avail_mb="$(df -Pm / | awk 'NR == 2 {print $4}')"
    if [[ "$avail_mb" =~ ^[0-9]+$ ]] && ((avail_mb < mb + 512)); then
      die "Not enough free disk space for a ${SWAP_SIZE} swapfile (need about $((mb + 512))M, have ${avail_mb}M)."
    fi
    log "Creating ${SWAP_SIZE} swapfile"
    if ! fallocate -l "$SWAP_SIZE" /swapfile 2>/dev/null; then
      dd if=/dev/zero of=/swapfile bs=1M count="$mb" status=none
    fi
  fi

  chmod 0600 /swapfile
  mkswap /swapfile >/dev/null
  swapon /swapfile
  ensure_swap_fstab
  log "Swapfile active at /swapfile (${SWAP_SIZE})"
}

configure_journald() {
  log "Configuring journald limits"

  install -d -m 0755 /etc/systemd/journald.conf.d
  CONFIG_CHANGED=0
  install_config "$JOURNALD_DROPIN" 0644 <<'EOF'
# Managed by harden-vps.
[Journal]
SystemMaxUse=200M
SystemKeepFree=1G
RuntimeMaxUse=100M
MaxRetentionSec=1month
Compress=yes
EOF

  if ((CONFIG_CHANGED == 1)); then
    systemctl restart systemd-journald
  fi
  log "journald limited to 200M persistent / 100M runtime"
}

configure_sysctl() {
  log "Applying sysctl hardening"

  CONFIG_CHANGED=0
  install_config "$SYSCTL_FILE" 0644 <<'EOF'
# Managed by harden-vps.
kernel.kptr_restrict = 2
kernel.dmesg_restrict = 1
kernel.yama.ptrace_scope = 1
fs.protected_hardlinks = 1
fs.protected_symlinks = 1
fs.suid_dumpable = 0

net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.tcp_syncookies = 1
net.ipv4.tcp_rfc1337 = 1
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv4.conf.all.secure_redirects = 0
net.ipv4.conf.default.secure_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.conf.all.accept_source_route = 0
net.ipv6.conf.all.accept_source_route = 0
net.ipv4.conf.all.log_martians = 1
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.icmp_ignore_bogus_error_responses = 1

vm.swappiness = 10
vm.vfs_cache_pressure = 50
EOF

  if ! sysctl -p "$SYSCTL_FILE" >/dev/null 2>&1; then
    warn "Some sysctl values could not be applied; review $SYSCTL_FILE"
  fi
  log "Sysctl hardening applied"
}

print_summary() {
  printf '\n'
  log "Hardening complete."
  log "Deploy user: ${DEPLOY_USER}"
  log "SSH port:   ${SSH_PORT}"
  log "Backups:    ${BACKUP_DIR}"
  printf '\n'
  cat <<EOF
Next steps:
  1. From your workstation, verify key-only access:
       ssh ${DEPLOY_USER}@<server>
  2. Verify sudo works without a password (intentional; see README):
       sudo -n true
  3. Root password login is disabled; root key login remains available as a
     recovery path (PermitRootLogin prohibit-password).
EOF
  if [[ "$SSH_PORT" != "22" ]]; then
    cat <<EOF
  4. SSH was moved to port ${SSH_PORT}. Verify it works before closing port 22
     in UFW (the script leaves 22 open as a temporary recovery path).
EOF
  fi
}

main() {
  apt_update
  if ((DO_UPGRADE == 1)); then
    apt_upgrade
  fi
  apt_install ufw fail2ban unattended-upgrades apt-listchanges \
    curl ca-certificates gnupg jq sudo

  remove_legacy_firewall_cron
  create_deploy_user
  configure_ufw
  configure_ssh
  configure_fail2ban
  configure_unattended_upgrades
  configure_docker
  configure_swap
  configure_journald
  configure_sysctl
  print_summary
}

main "$@"
