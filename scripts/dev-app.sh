#!/usr/bin/env bash
# Builds the launcher with SwiftPM alone (no Xcode needed) and wraps it in an
# ad-hoc signed development bundle, build/dev/Gizlet Dev.app, with SDL 3 for
# Settings → Controllers and gizlet-card for the TF Card page. Pass --open to
# start it. Releases are built from App/ with xcodebuild (scripts/release.sh).
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
version=${GIZLET_VERSION:-0.0.0}
"${root}/scripts/fetch-sdl.sh" >/dev/null
bash "${root}/scripts/fetch-game-host.sh"
bash "${root}/scripts/fetch-card-tool.sh"
bash "${root}/scripts/fetch-lan.sh"
cd "${root}/GizletKit"
swift build -c debug --product GizletDev
bin_dir=$(swift build -c debug --show-bin-path)
binary="${bin_dir}/GizletDev"
resource_bundle="${bin_dir}/GizletKit_GizletCore.bundle"

app="${root}/build/dev/Gizlet Dev.app"
rm -rf "${app}"
mkdir -p "${app}/Contents/MacOS" "${app}/Contents/Resources"
cp "${binary}" "${app}/Contents/MacOS/Gizlet"
ditto "${resource_bundle}" "${app}/Contents/Resources/GizletKit_GizletCore.bundle"
install -m 755 "${root}/build/game-host/gizlet-game-host" "${app}/Contents/MacOS/gizlet-game-host"
install -m 755 "${root}/build/card-tool/gizlet-card" "${app}/Contents/MacOS/gizlet-card"
# Its release is signed only by the linker, for arm64; signed here like the Xcode build does.
codesign --force --options runtime --sign - "${app}/Contents/MacOS/gizlet-card"
install -m 755 "${root}/build/lan/gizlet-lan" "${app}/Contents/MacOS/gizlet-lan"
codesign --force --options runtime --sign - "${app}/Contents/MacOS/gizlet-lan"
mkdir -p "${app}/Contents/Library/LaunchDaemons"
install -m 644 "${root}/App/LaunchDaemons/io.gizlet.lan.plist" "${app}/Contents/Library/LaunchDaemons/io.gizlet.lan.plist"
mkdir -p "${app}/Contents/Frameworks"
ditto "${root}/build/sdl/SDL3.framework" "${app}/Contents/Frameworks/SDL3.framework"
iconset=$(mktemp -d)/Gizlet.iconset
mkdir -p "${iconset}"
cp "${root}"/App/Resources/Assets.xcassets/AppIcon.appiconset/icon_*.png "${iconset}/"
iconutil -c icns -o "${app}/Contents/Resources/Gizlet.icns" "${iconset}"
cat > "${app}/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>Gizlet</string>
  <key>CFBundleIconFile</key><string>Gizlet</string>
  <key>CFBundleIdentifier</key><string>io.gizlet.macos.dev</string>
  <key>CFBundleName</key><string>Gizlet Dev</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${version}</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>ja</string><string>zh-Hans</string><string>zh-Hant</string></array>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSPrincipalClass</key><string>NSApplication</string>
  <key>NSLocalNetworkUsageDescription</key><string>Gizlet finds your handhelds on this network and connects to them, so you can manage them over Wi-Fi.</string>
  <key>NSBonjourServices</key><array><string>_gizlet._tcp</string></array>
</dict>
</plist>
PLIST
codesign --force --sign - "${app}"
echo "${app}"
if [ "${1:-}" = --open ]; then open "${app}"; fi
