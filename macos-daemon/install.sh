#!/bin/sh
set -eu

repository="agent-please/agent-please"
version="${AGENT_PLEASE_DAEMON_VERSION:-latest}"
install_directory="${AGENT_PLEASE_INSTALL_DIR:-$HOME/.local/bin}"

case "$(uname -m)" in
  arm64|aarch64) architecture="aarch64" ;;
  *) echo "Agent Please Daemon for macOS requires Apple Silicon." >&2; exit 1 ;;
esac

asset="agent-please-daemon-macos-${architecture}.tar.gz"
if [ "$version" = "latest" ]; then
  download_url="https://github.com/${repository}/releases/latest/download/${asset}"
else
  download_url="https://github.com/${repository}/releases/download/${version}/${asset}"
fi

temporary_directory="$(mktemp -d)"
trap 'rm -rf "$temporary_directory"' EXIT HUP INT TERM

echo "Downloading Agent Please Daemon for macOS (${architecture})..."
curl -fsSL "$download_url" -o "$temporary_directory/$asset"
curl -fsSL "$download_url.sha256" -o "$temporary_directory/$asset.sha256"
(
  cd "$temporary_directory"
  expected_checksum="$(cut -d ' ' -f 1 < "$asset.sha256")"
  echo "$expected_checksum  $asset" | shasum -a 256 -c -
)
tar -xzf "$temporary_directory/$asset" -C "$temporary_directory"
mkdir -p "$install_directory"
install -m 0755 "$temporary_directory/agent-please-daemon" "$install_directory/agent-please-daemon"

echo "Signing in to Agent Please..."
"$install_directory/agent-please-daemon" login
echo "Approving remote control for this device..."
"$install_directory/agent-please-daemon" approve-remote-access
echo "Installing the per-user LaunchAgent..."
"$install_directory/agent-please-daemon" install

status_app="$temporary_directory/Agent Please Daemon Status.app"
if [ -d "$status_app" ]; then
  status_directory="$HOME/Applications"
  mkdir -p "$status_directory"
  rm -rf "$status_directory/Agent Please Daemon Status.app"
  ditto "$status_app" "$status_directory/Agent Please Daemon Status.app"
  open -n "$status_directory/Agent Please Daemon Status.app"
fi

case ":$PATH:" in
  *":$install_directory:"*) ;;
  *) echo "Add $install_directory to PATH to run agent-please-daemon from a terminal." ;;
esac
echo "Agent Please Daemon is installed and ready in Devices."