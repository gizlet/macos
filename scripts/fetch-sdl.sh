#!/usr/bin/env bash
# Downloads SDL 3, which Settings → Controllers reads controllers with, checks
# it against its pinned SHA-256 and keeps its universal macOS framework in
# build/sdl/SDL3.framework, where the app target and dev-app.sh embed it from.
# Does nothing when that version is already there.
set -euo pipefail

version=3.4.22
sha256=9f5e89a9280b25ed82fc74f647d56fc75e5aac10da3e79851db43c9725365231

root=$(cd "$(dirname "$0")/.." && pwd)
out=${root}/build/sdl
framework=${out}/SDL3.framework
if [ -f "${framework}/SDL3" ] && [ "$(cat "${out}/version" 2>/dev/null)" = "${version}" ]; then
    exit 0
fi

work=$(mktemp -d)
cleanup() {
    hdiutil detach "${work}/mount" -quiet 2>/dev/null || true
    rm -rf "${work}"
}
trap cleanup EXIT
curl -fsSL --retry 3 -o "${work}/SDL3.dmg" "https://github.com/libsdl-org/SDL/releases/download/release-${version}/SDL3-${version}.dmg"
echo "${sha256}  ${work}/SDL3.dmg" | shasum -a 256 -c - >/dev/null
hdiutil attach -nobrowse -readonly -noautoopen -mountpoint "${work}/mount" "${work}/SDL3.dmg" >/dev/null
rm -rf "${out}"
mkdir -p "${out}"
ditto "${work}/mount/SDL3.xcframework/macos-arm64_x86_64/SDL3.framework" "${framework}"
# The app loads the library at run time; it needs neither headers nor CMake files.
rm -rf "${framework}/Headers" "${framework}/Versions/A/Headers" "${framework}/Versions/A/Resources/CMake"
codesign --force --sign - "${framework}"
echo "${version}" > "${out}/version"
echo "${framework}"
