#!/usr/bin/env bash
# Run as root on space-needle from inside the claude-headless directory.
# Usage: sudo ./provision-rodnik.sh <path-to-n8n-public-key>
set -euo pipefail

readonly runner_user="rodnik"
readonly n8n_public_key_path="${1:?usage: provision-rodnik.sh <path-to-n8n-public-key>}"
readonly source_directory="$(cd "$(dirname "$0")" && pwd)"

apt-get install --yes --no-install-recommends podman uidmap passt dbus-user-session systemd-container

# /home is shared between space-needle's OS installs. If rodnik's home already
# exists, recreate the account with its owner's IDs so the kennl key, Podman
# secret and state in it stay usable.
if ! id "$runner_user" >/dev/null 2>&1; then
  if [[ -d "/home/$runner_user" ]]; then
    existing_uid="$(stat -c %u "/home/$runner_user")"
    existing_gid="$(stat -c %g "/home/$runner_user")"
    getent passwd "$existing_uid" >/dev/null && { echo "UID $existing_uid is taken; resolve by hand" >&2; exit 1; }
    getent group "$existing_gid" >/dev/null && { echo "GID $existing_gid is taken; resolve by hand" >&2; exit 1; }
    groupadd --system --gid "$existing_gid" "$runner_user"
    useradd --system --uid "$existing_uid" --gid "$existing_gid" --no-create-home \
      --home-dir "/home/$runner_user" --shell /bin/bash "$runner_user"
  else
    useradd --system --create-home --shell /bin/bash "$runner_user"
  fi
fi

readonly runner_home="$(getent passwd "$runner_user" | cut -d: -f6)"
readonly runner_build_directory="$runner_home/claude-headless-build"
readonly runner_quadlet_directory="$runner_home/.config/containers/systemd"

grep --quiet "^$runner_user:" /etc/subuid || usermod --add-subuids 200000-265535 "$runner_user"
grep --quiet "^$runner_user:" /etc/subgid || usermod --add-subgids 200000-265535 "$runner_user"
loginctl enable-linger "$runner_user"
# Linger starts the user manager asynchronously; wait for /run/user/<uid>.
systemctl start "user@$(id -u "$runner_user").service"

install --directory --owner="$runner_user" --group="$runner_user" --mode=0700 \
  "$runner_home/.ssh" \
  "$runner_home/bin" \
  "$runner_home/workspaces" \
  "$runner_home/claude-state" \
  "$runner_home/pi-state" \
  "$runner_home/pi-state/.pi" \
  "$runner_home/pi-state/.pi/agent" \
  "$runner_build_directory" \
  "$runner_home/.config" \
  "$runner_home/.config/containers" \
  "$runner_quadlet_directory"

install --owner="$runner_user" --group="$runner_user" --mode=0755 \
  "$source_directory/claude-headless-ssh-command" "$runner_home/bin/claude-headless-ssh-command"

install --owner="$runner_user" --group="$runner_user" --mode=0644 \
  "$source_directory/Containerfile.claude-headless" \
  "$source_directory/run-claude-in-container" \
  "$source_directory/run-pi-in-container" \
  "$source_directory/collect-workspace-diff" \
  "$source_directory/pi-models.json" \
  "$source_directory/Containerfile.claude-egress-proxy" \
  "$source_directory/tinyproxy.conf" \
  "$source_directory/tinyproxy-allowed-hosts" \
  "$runner_build_directory/"

install --owner="$runner_user" --group="$runner_user" --mode=0644 \
  "$source_directory"/quadlets/* "$runner_quadlet_directory/"

readonly n8n_public_key="$(<"$n8n_public_key_path")"
printf 'restrict,command="%s/bin/claude-headless-ssh-command" %s\n' "$runner_home" "$n8n_public_key" \
  > "$runner_home/.ssh/authorized_keys"
chown "$runner_user:$runner_user" "$runner_home/.ssh/authorized_keys"
chmod 0600 "$runner_home/.ssh/authorized_keys"

runuser --user "$runner_user" -- bash -euo pipefail -c '
  export XDG_RUNTIME_DIR="/run/user/$(id -u)"
  export DBUS_SESSION_BUS_ADDRESS="unix:path=$XDG_RUNTIME_DIR/bus"
  cd "$HOME/claude-headless-build"
  podman build --file Containerfile.claude-headless --tag localhost/claude-headless:latest .
  podman build --file Containerfile.claude-egress-proxy --tag localhost/claude-egress-proxy:latest .
  systemctl --user daemon-reload
  systemctl --user restart claude-egress-proxy.service
'

cat <<NEXT_STEPS
Provisioned $runner_user. Remaining manual steps:
  1. Store the subscription token as a Podman secret:
       sudo machinectl shell $runner_user@ /bin/bash -c 'read -rs token && printf %s "\$token" | podman secret create claude-code-oauth-token -'
  1b. For qwen/ branches (local model through pi), store llama-swap's LLAMA_SWAP_API_KEY the same way:
       sudo machinectl shell $runner_user@ /bin/bash -c 'read -rs key && printf %s "\$key" | podman secret create llama-swap-api-key -'
  2. Give $runner_user a key for Forgejo: ssh-keygen -t ed25519 as $runner_user, add the public
     key to its Forgejo account, and add a "Host kennl" block to $runner_home/.ssh/config
     (HostName kennl.loft.hsimah.com, Port 2222, User git, IdentitiesOnly yes). The forced
     command clones and pushes through that alias; repositories are whatever the account can reach.
NEXT_STEPS
