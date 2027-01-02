#!/usr/bin/env bash
set -euo pipefail

status_directory="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
version="${AGENT_PLEASE_VERSION:-0}"
version="${version#daemon-v}"
output_directory="${OUTPUT_DIRECTORY:-$status_directory/dist}"
identity="${MACOS_DEVELOPER_ID_IDENTITY:--}"
channel="${AGENT_PLEASE_STATUS_CHANNEL:-production}"
case "$channel" in
  production)
    app_name="Agent Please Daemon Status"
    bundle_identifier="com.atmzaiinformationtechnologyltd.agentplease.daemon.status"
    ;;
  debug)
    app_name="Agent Please Daemon Status Debug"
    bundle_identifier="com.atmzaiinformationtechnologyltd.agentplease.daemon.status.debug"
    ;;
  *)
    echo "Unknown status app channel: $channel" >&2
    exit 1
    ;;
esac
app_path="$output_directory/$app_name.app"

mkdir -p "$output_directory"
swift build --package-path "$status_directory" -c release
bin_path="$(swift build --package-path "$status_directory" -c release --show-bin-path)"

rm -rf "$app_path"
mkdir -p "$app_path/Contents/MacOS" "$app_path/Contents/Resources"
cp "$bin_path/AgentPleaseDaemonStatus" "$app_path/Contents/MacOS/AgentPleaseDaemonStatus"
chmod 0755 "$app_path/Contents/MacOS/AgentPleaseDaemonStatus"
resource_bundle="$bin_path/AgentPleaseDaemonStatus_DaemonStatus.bundle"
if [[ ! -d "$resource_bundle" ]]; then
  echo "Missing status app resource bundle: $resource_bundle" >&2
  exit 1
fi
cp -R "$resource_bundle" "$app_path/Contents/Resources/"

cat > "$app_path/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>en</string>
    <key>CFBundleExecutable</key>
    <string>AgentPleaseDaemonStatus</string>
    <key>AgentPleaseDaemonChannel</key>
    <string>$channel</string>
    <key>CFBundleDisplayName</key>
    <string>$app_name</string>
    <key>CFBundleIdentifier</key>
    <string>$bundle_identifier</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>$app_name</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleShortVersionString</key>
    <string>$version</string>
    <key>CFBundleVersion</key>
    <string>$version</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LSUIElement</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
</dict>
</plist>
EOF

if [[ "$identity" == "-" ]]; then
  codesign --force --sign - --timestamp=none "$app_path"
else
  codesign --force --options runtime --timestamp --sign "$identity" "$app_path"
fi
codesign --verify --strict --verbose=2 "$app_path"
echo "$app_path"