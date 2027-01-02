#!/usr/bin/env bash
set -euo pipefail

daemon_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
project_directory="$(cd "$daemon_directory/.." && pwd)"
version="${AGENT_PLEASE_VERSION:-$(cat "$project_directory/VERSION")}"
version="${version#daemon-v}"
output_directory="${OUTPUT_DIRECTORY:-$daemon_directory/dist}"
daemon_binary="${DAEMON_BINARY:?Set DAEMON_BINARY to the Apple Silicon daemon executable.}"
identity="${MACOS_DEVELOPER_ID_IDENTITY:-Developer ID Application}"
skip_notarization="${SKIP_NOTARIZATION:-${AGENT_PLEASE_RELEASE_DRY_RUN:-false}}"
key_id="${APP_STORE_CONNECT_API_KEY_ID:-9HST3S269W}"
issuer_id="${APP_STORE_CONNECT_API_ISSUER_ID:-0dd957d2-ba66-40a7-99a2-fd8eaade0ce5}"
key_path="${APP_STORE_CONNECT_API_KEY_PATH:-}"
dmg_name="AgentPleaseDaemon-macOS.dmg"

if [[ ! -f "$daemon_binary" ]]; then
  echo "Daemon binary not found: $daemon_binary" >&2
  exit 1
fi

work_directory="$(mktemp -d "${TMPDIR:-/tmp}/agent-please-daemon-installer.XXXXXX")"
key_directory=""
trap 'rm -rf "$work_directory" ${key_directory:+"$key_directory"}' EXIT

if [[ -z "$key_path" && -n "${APP_STORE_CONNECT_API_PRIVATE_KEY:-}" ]]; then
  key_directory="$(mktemp -d "${TMPDIR:-/tmp}/agent-please-notary-key.XXXXXX")"
  key_path="$key_directory/AuthKey_${key_id}.p8"
  printf '%s' "$APP_STORE_CONNECT_API_PRIVATE_KEY" > "$key_path"
  chmod 600 "$key_path"
fi
key_path="${key_path:-$HOME/.config/agent-please/AuthKey_9HST3S269W.p8}"

if [[ "$skip_notarization" != "true" && ! -f "$key_path" ]]; then
  echo "Notarization requires an App Store Connect API key." >&2
  echo "Run: mise run agent-please-ios-signing-restore" >&2
  exit 1
fi

echo "Building the Apple Silicon installer application..."
installer_binary="$work_directory/AgentPleaseDaemonInstaller"
swiftc \
  -O \
  -swift-version 6 \
  -target arm64-apple-macosx14.0 \
  -o "$installer_binary" \
  "$daemon_directory/installer/Sources/DaemonInstaller/"*.swift

status_app_directory="$work_directory/status-app"
AGENT_PLEASE_VERSION="$version" \
  OUTPUT_DIRECTORY="$status_app_directory" \
  MACOS_DEVELOPER_ID_IDENTITY="$identity" \
  "$daemon_directory/statusbar/scripts/build-app.sh"

app_path="$work_directory/Install Agent Please Daemon.app"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp "$installer_binary" "$app_path/Contents/MacOS/AgentPleaseDaemonInstaller"
cp "$daemon_binary" "$app_path/Contents/Resources/agent-please-daemon"
cp -R "$status_app_directory/Agent Please Daemon Status.app" \
  "$app_path/Contents/Resources/Agent Please Daemon Status.app"
chmod 0755 \
  "$app_path/Contents/MacOS/AgentPleaseDaemonInstaller" \
  "$app_path/Contents/Resources/agent-please-daemon"

cat > "$app_path/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>AgentPleaseDaemonInstaller</string>
    <key>CFBundleIdentifier</key>
    <string>com.atmzaiinformationtechnologyltd.agentplease.daemon.installer</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Install Agent Please Daemon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$version</string>
    <key>CFBundleVersion</key>
    <string>$version</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

if [[ "$identity" == "-" ]]; then
  signing_arguments=(--sign - --timestamp=none)
else
  signing_arguments=(--sign "$identity" --timestamp)
fi

codesign \
  --force \
  --options runtime \
  "${signing_arguments[@]}" \
  "$app_path/Contents/Resources/agent-please-daemon"
codesign \
  --force \
  --options runtime \
  "${signing_arguments[@]}" \
  "$app_path"
codesign --verify --strict --verbose=2 "$app_path"

if [[ "$skip_notarization" != "true" ]]; then
  app_archive="$work_directory/AgentPleaseDaemonInstaller.zip"
  ditto -c -k --keepParent "$app_path" "$app_archive"
  xcrun notarytool submit "$app_archive" \
    --key "$key_path" \
    --key-id "$key_id" \
    --issuer "$issuer_id" \
    --wait
  xcrun stapler staple "$app_path"
fi

mkdir -p "$output_directory"
dmg_staging="$work_directory/dmg"
mkdir -p "$dmg_staging"
cp -R "$app_path" "$dmg_staging/"
cat > "$dmg_staging/Read Me.txt" <<EOF
Agent Please Daemon $version

1. Open "Install Agent Please Daemon".
2. Click Install and complete the passkey sign-in in your browser.
3. Use the Devices surface on the web, iPhone, or Android to control this Mac.

The installer copies the daemon into your user Library, registers a per-user
LaunchAgent, installs the menu-bar status app, and grants remote task control
to your Agent Please account.
EOF

dmg_path="$output_directory/$dmg_name"
rm -f "$dmg_path"
diskutil image create from \
  --format UDZO \
  --volumeName "Agent Please Daemon $version" \
  "$dmg_staging" \
  "$dmg_path"
codesign --force "${signing_arguments[@]}" "$dmg_path"

if [[ "$skip_notarization" != "true" ]]; then
  xcrun notarytool submit "$dmg_path" \
    --key "$key_path" \
    --key-id "$key_id" \
    --issuer "$issuer_id" \
    --wait
  xcrun stapler staple "$dmg_path"
  xcrun stapler validate "$app_path"
  xcrun stapler validate "$dmg_path"
  spctl --assess --type execute --verbose=2 "$app_path"
  spctl --assess --type open --context context:primary-signature --verbose=2 "$dmg_path"
fi

(
  cd "$output_directory"
  shasum -a 256 "$dmg_name" > "$dmg_name.sha256"
)
echo "Installer: $dmg_path"
