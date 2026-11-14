# harden-vps

Bootstrap and harden a fresh Ubuntu or Debian VPS from a Unix-like workstation.

The main script generates a per-server SSH key, installs it, creates a
non-root `deploy` user, and runs a remote hardening pass that configures
key-only SSH, UFW, fail2ban, unattended-upgrades, Docker log rotation, swap,
journald limits, and basic sysctl settings. It is idempotent, so it can be
re-run later to repair or update a server.

No password is hardcoded or stored. If the server still accepts password SSH,
`ssh-copy-id` prompts for it once. Providers that force a password change on
first login use a separate opt-in helper.

## Prerequisites

- A fresh Ubuntu 22.04/24.04 (or Debian 12) VPS with root or sudo SSH access.
  Use an IPv4 address or hostname; IPv6 is not supported by the bootstrap yet.
- A Unix-like workstation with `bash`, `ssh`, `ssh-keygen`, `scp`, and
  `ssh-copy-id`.
- `expect` only if you need `helpers/change-forced-password.sh`.
- Outbound HTTPS from the VPS (for apt and, if enabled, the Docker repository).

If you pass an existing passphrase-protected key with `--identity`, load it into
`ssh-agent` first; the bootstrap uses batch-mode key checks.

The scripts are plain Bash and avoid macOS-specific paths. They are validated
with `bash -n`; run `shellcheck` locally if available. `expect` is not needed
for the normal path.

## Quick start

```sh
git clone https://github.com/yzlaboratory/harden-vps.git
cd harden-vps

./harden-vps-from-unix-machine.sh --host 203.0.113.10 --name myvps
# or interactively:
./harden-vps-from-unix-machine.sh
```

The script asks for confirmation, then:

1. Generates `~/.ssh/id_ed25519_<name>` if it does not already exist.
2. Tries SSH key login. If the key is not installed, it runs `ssh-copy-id`
   (interactive password prompt).
3. Copies `remote-harden-vps.sh` to the VPS and runs it as root (or via
   `sudo` when `--admin-user` is not root).
4. Adds a managed `Host <name>` block to `~/.ssh/config`.
5. Verifies `ssh <name>` and passwordless sudo as the deploy user.

After it finishes:

```sh
ssh myvps
```

### Initial access options

- **Provider already installed your key (recommended):** the script finds the
  key and skips the password step.
- **Password SSH is allowed:** the script runs `ssh-copy-id` and prompts for the
  password. Nothing is written to disk.
- **Provider forces a password change on first login:** run the opt-in helper
  first, then the main script:

  ```sh
  ./helpers/change-forced-password.sh --host 203.0.113.10
  ./harden-vps-from-unix-machine.sh --host 203.0.113.10 --name myvps
  ```

  The helper reads the current and new passwords with `read -rs` (no echo) and
  never contains a default password.

## What it changes

On the VPS, `remote-harden-vps.sh`:

- Installs/refreshes: `ufw`, `fail2ban`, `unattended-upgrades`,
  `apt-listchanges`, `curl`, `ca-certificates`, `gnupg`, `jq`, `sudo`.
- Creates the deploy user (default `deploy`), adds it to `sudo`, installs the
  supplied public key, and writes a `NOPASSWD` sudoers drop-in at
  `/etc/sudoers.d/90-harden-vps-deploy`. The same public key is also installed
  for `root` as a key-only recovery path.
- Writes `/etc/ssh/sshd_config.d/00-harden-vps.conf` with:
  - `PasswordAuthentication no`, `KbdInteractiveAuthentication no`
  - `PubkeyAuthentication yes`, `PermitRootLogin prohibit-password`
  - `MaxAuthTries 3`, `LoginGraceTime 30`
  - `X11Forwarding no`, `AllowAgentForwarding no`, `PermitTunnel no`
- Runs `sshd -t`, verifies the effective values with `sshd -T`, and only then
  reloads sshd. If validation fails, it restores the previous drop-in and
  aborts without reloading.
- Configures UFW: deny incoming, allow outgoing, allow SSH, allow 80/443, and
  enable the firewall. Brute-force protection is left to fail2ban rather than
  UFW rate limiting, so the bootstrap cannot rate-limit itself.
- Writes `/etc/fail2ban/jail.d/00-harden-vps.local` (sshd jail, systemd
  backend, 1 hour ban).
- Enables unattended security upgrades. Automatic reboot is **not** enabled.
- Installs Docker from Docker's official apt repository and writes
  `/etc/docker/daemon.json` with `json-file` log rotation (`10m` x `3`) and
  `live-restore`. Docker can be skipped with `--no-docker`.
- Creates a swapfile (default `2G`) at `/swapfile`, enables it, and adds it to
  `/etc/fstab`. Change the size with `--swap-size`, disable with
  `--swap-size 0`.
- Limits journald to `200M` persistent and `100M` runtime.
- Writes `/etc/sysctl.d/99-harden-vps.conf` with basic network and kernel
  hardening (rp_filter, syncookies, redirects, source routing, hardlink/symlink
  protection, etc.).

Before replacing a file it backs up the previous version under
`/var/backups/harden-vps/<timestamp>/`, mirroring the original absolute path
(for example `etc/ssh/sshd_config.d/00-harden-vps.conf`).

## Options

| Option | Default | Description |
| --- | --- | --- |
| `-H, --host HOST` | prompt | VPS IP address or hostname |
| `-n, --name NAME` | derived from host | SSH config alias and key suffix |
| `-u, --admin-user USER` | `root` | Existing SSH user used for bootstrap |
| `--deploy-user USER` | `deploy` | Non-root user to create/update |
| `-p, --ssh-port PORT` | `22` | SSH port |
| `-i, --identity PATH` | `~/.ssh/id_ed25519_NAME` | Private key path |
| `--swap-size SIZE` | `2G` | `2G`, `512M`, or `0` to disable |
| `--with-docker` / `--no-docker` | Docker enabled | Install/configure Docker |
| `--upgrade` / `--no-upgrade` | upgrade enabled | Run `apt-get upgrade` |
| `-y, --yes` | off | Skip the confirmation prompt |

## Verify

From the workstation:

```sh
ssh -o BatchMode=yes myvps true
ssh myvps 'sudo -n true'
```

On the VPS:

```sh
sudo ufw status verbose
sudo fail2ban-client status sshd
sudo sshd -T | grep -E '^(passwordauthentication|permitrootlogin|port) '
swapon --show
journalctl --disk-usage
sudo docker info --format '{{.LoggingDriver}}'
```

## Recovery and rollback

The script deliberately keeps a recovery path:

- `PermitRootLogin prohibit-password` leaves root key login available. The key
  generated by the script is `~/.ssh/id_ed25519_<name>` and is installed for
  both the deploy user and `root` (key-only).
- If SSH is misconfigured, use the VPS provider's web console/recovery mode.
  Then:

  ```sh
  sudo rm /etc/ssh/sshd_config.d/00-harden-vps.conf
  sudo sshd -t
  sudo systemctl reload ssh
  sudo ufw allow 22/tcp
  ```

  If the drop-in was replaced during a previous run, restore the copy from
  `/var/backups/harden-vps/<timestamp>/etc/ssh/sshd_config.d/00-harden-vps.conf`.
- To disable the firewall during recovery: `sudo ufw disable`.
- To roll back Docker's daemon configuration, restore
  `/var/backups/harden-vps/<timestamp>/etc/docker/daemon.json` and run
  `sudo systemctl restart docker`.
- To remove the passwordless sudo grant:
  `sudo rm /etc/sudoers.d/90-harden-vps-deploy`.
- To remove the managed `~/.ssh/config` block, delete the lines between
  `# >>> harden-vps:<name> >>>` and `# <<< harden-vps:<name> <<<`.
- If you used an older version of this repo, it added an unmanaged
  `Host <name>` block to `~/.ssh/config` with `User root`. The script warns
  about it; remove that block so the managed `User deploy` block takes effect.

## Caveats

- **Docker and UFW:** Docker publishes container ports through its own
  iptables rules, which can bypass UFW's input policy. This script does not
  install `ufw-docker` or rewrite `DOCKER-USER`. Bind published ports to
  `127.0.0.1` and use a reverse proxy, or configure `ufw-docker` yourself, when
  exposing containers.
- **Passwordless sudo:** the deploy user can run any command via sudo by
  design, which is common on cloud images but means SSH key compromise equals
  root. Remove the sudoers drop-in if you prefer a sudo password (you will need
  to set one first).
- **Root key login remains enabled** (`prohibit-password`). After verifying the
  deploy user, set `PermitRootLogin no` in the drop-in and reload sshd if you
  want to remove that recovery path.
- **Automatic reboots are not enabled.** Kernel updates may require a manual
  reboot.
- **Docker changes restart Docker.** If `daemon.json` changes, the script
  restarts the Docker daemon, which restarts running containers. Log rotation
  applies to containers created after the change; recreate existing containers
  to pick it up.
- **Custom SSH port:** if the server uses socket-activated sshd
  (`ssh.socket`), a `Port` change in `sshd_config` may not take effect until the
  socket unit is reconfigured. The script also leaves port 22 open in UFW when
  a custom port is selected so you can recover; close it after verifying the
  new port.
- **`rp_filter`** can break asymmetric routing or some VPN/tunnel setups.
- **Tested for Ubuntu/Debian only.** The remote script refuses other
  distributions.
- This is baseline host hardening, not application security. It does not
  configure backups, monitoring, TLS certificates, or per-service sandboxes.

## Removed in this version

- The hardcoded `12345678` root password and forced-password `expect` flow in
  the main script.
- `PermitRootLogin yes` and the root-only SSH workflow.
- Appending SSH settings to `/etc/ssh/sshd_config`.
- The unverified `arter97/firewall.sh` gist and its daily root cron job.
  Existing servers get any root crontab lines that reference
  `/opt/firewall.sh` removed; the file itself is left in place for you to
  inspect/delete.
- macOS-specific `/Users/$USER` paths, unquoted variables, and `echo "\n..."`
  formatting.

## Future

A Windows/PowerShell entry point could call the same `remote-harden-vps.sh` over
OpenSSH.
