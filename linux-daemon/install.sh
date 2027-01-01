#!/bin/sh
set -eu

repository="agent-please/agent-please"
version="${AGENT_PLEASE_DAEMON_VERSION:-latest}"
install_directory="${AGENT_PLEASE_INSTALL_DIR:-$HOME/.local/bin}"

case "$(uname -m)" in
  x86_64) architecture="x86_64" ;;
  aarch64|arm64) architecture="aarch64" ;;
  *) echo "Unsupported Linux architecture: $(uname -m)" >&2; exit 1 ;;
esac

asset="agent-please-daemon-linux-${architecture}.tar.gz"
if [ "$version" = "latest" ]; then
  download_url="https://github.com/${repository}/releases/latest/download/${asset}"
else
  download_url="https://github.com/${repository}/releases/download/${version}/${asset}"
fi

temporary_directory="$(mktemp -d)"
trap 'rm -rf "$temporary_directory"' EXIT HUP INT TERM

echo "Downloading Agent Please Daemon for Linux (${architecture})..."
curl -fsSL "$download_url" -o "$temporary_directory/$asset"
curl -fsSL "$download_url.sha256" -o "$temporary_directory/$asset.sha256"
(
  cd "$temporary_directory"
  expected_checksum="$(cut -d ' ' -f 1 < "$asset.sha256")"
  echo "$expected_checksum  $asset" | sha256sum -c -
)
tar -xzf "$temporary_directory/$asset" -C "$temporary_directory"
mkdir -p "$install_directory"
install -m 0755 "$temporary_directory/agent-please-daemon" "$install_directory/agent-please-daemon"

echo "Signing in to Agent Please..."
"$install_directory/agent-please-daemon" login
echo "Approving remote control for this device..."
"$install_directory/agent-please-daemon" approve-remote-access

service_environment="HOME,AGENT_PLEASE_DAEMON_CHANNEL,AGENT_PLEASE_DATA_DIR,AGENT_PLEASE_API_BASE_URL,AGENT_PLEASE_WEB_BASE_URL,AGENT_PLEASE_DEVICE_NAME"
echo "Installing the system service..."
if [ "$(id -u)" -eq 0 ]; then
  if [ -z "${SUDO_USER:-}" ]; then
    echo "Run the installer as a non-root user with sudo, or set SUDO_USER to the service account." >&2
    exit 1
  fi
  "$install_directory/agent-please-daemon" install
else
  sudo --preserve-env="$service_environment" "$install_directory/agent-please-daemon" install
fi

case ":$PATH:" in
  *":$install_directory:"*) ;;
  *) echo "Add $install_directory to PATH to run agent-please-daemon from a terminal." ;;
esac
echo "Agent Please Daemon is installed and ready in Devices."
