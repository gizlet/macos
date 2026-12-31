#!/usr/bin/env bash
# The CI check: builds the app with xcodebuild, runs every test, and checks
# the release tools. Needs Xcode 16 or later. No credentials: builds are
# signed ad hoc.
set -euo pipefail

root=$(cd "$(dirname "$0")/.." && pwd)
cd "${root}"
derived=build/ci
arch=$(uname -m)
mkdir -p build

xcodebuild -version

# SDL 3, which the app embeds for Settings → Controllers, and its helpers.
scripts/fetch-sdl.sh
bash scripts/fetch-game-host.sh
GIZLET_CARD_TOOL= bash scripts/fetch-card-tool.sh
GIZLET_LAN_BIN= bash scripts/fetch-lan.sh

# e2fsprogs makes, checks and reads the card images of the gizlet-card end-to-end tests.
command -v brew >/dev/null || { echo 'error: Homebrew is needed to install e2fsprogs for the end-to-end tests' >&2; exit 1; }
e2fsprogs=$(brew --prefix)/opt/e2fsprogs/sbin
if [ ! -x "${e2fsprogs}/mke2fs" ] || [ ! -x "${e2fsprogs}/e2fsck" ] || [ ! -x "${e2fsprogs}/debugfs" ]; then
    HOMEBREW_NO_AUTO_UPDATE=1 HOMEBREW_NO_INSTALL_CLEANUP=1 brew install e2fsprogs
fi

# The project is generated from project.yml; a stale one fails the check.
if command -v xcodegen >/dev/null; then
    xcodegen generate --quiet
    git diff --exit-code --stat -- Gizlet.xcodeproj ||
        { echo '::error::Gizlet.xcodeproj does not match project.yml; run xcodegen generate and commit it.'; exit 1; }
fi

rm -rf "${derived}/tests.xcresult"
set +e
# TEST_RUNNER_ variables reach the tests without the prefix: the end-to-end
# tests run the pinned gizlet-card and fail, not skip, when anything is missing.
TEST_RUNNER_GIZLET_REQUIRE_CARD_E2E=1 \
TEST_RUNNER_GIZLET_CARD_TOOL="${root}/build/card-tool/gizlet-card" \
TEST_RUNNER_GIZLET_MKE2FS="${e2fsprogs}/mke2fs" \
TEST_RUNNER_GIZLET_E2FSCK="${e2fsprogs}/e2fsck" \
TEST_RUNNER_GIZLET_DEBUGFS="${e2fsprogs}/debugfs" \
xcodebuild test \
    -project Gizlet.xcodeproj -scheme Gizlet \
    -destination "platform=macOS,arch=${arch}" \
    -derivedDataPath "${derived}" \
    -resultBundlePath "${derived}/tests.xcresult" \
    CODE_SIGN_IDENTITY=- > build/ci-test.log 2>&1
status=$?
set -e
grep -E '(Test run|✘|error:|\*\* TEST|End to end)' build/ci-test.log || true
[ "${status}" = 0 ] || { tail -n 80 build/ci-test.log; exit "${status}"; }

# The universal Release build that releases sign.
set +e
xcodebuild build \
    -project Gizlet.xcodeproj -scheme Gizlet -configuration Release \
    -destination 'generic/platform=macOS' \
    -derivedDataPath "${derived}" \
    ARCHS='arm64 x86_64' ONLY_ACTIVE_ARCH=NO CODE_SIGN_IDENTITY=- > build/ci-build.log 2>&1
status=$?
set -e
grep -E '(error:|warning:|\*\* BUILD)' build/ci-build.log || true
[ "${status}" = 0 ] || { tail -n 80 build/ci-build.log; exit "${status}"; }
app="${derived}/Build/Products/Release/Gizlet.app"
test -x "${app}/Contents/MacOS/gizlet-game-host"
codesign --verify --strict "${app}/Contents/MacOS/gizlet-game-host"
archs=$(lipo -archs "${app}/Contents/MacOS/Gizlet")
[[ " ${archs} " == *" arm64 "* && " ${archs} " == *" x86_64 "* ]] || { echo "error: not universal: ${archs}" >&2; exit 1; }
sdl="${app}/Contents/Frameworks/SDL3.framework/SDL3"
[ -f "${sdl}" ] || { echo "error: SDL3.framework is not embedded" >&2; exit 1; }
sdl_archs=$(lipo -archs "${sdl}")
[[ " ${sdl_archs} " == *" arm64 "* && " ${sdl_archs} " == *" x86_64 "* ]] || { echo "error: SDL3 is not universal: ${sdl_archs}" >&2; exit 1; }
codesign --verify --strict "${app}"
codesign --verify --strict "${app}/Contents/Frameworks/SDL3.framework"
test -x "${app}/Contents/MacOS/gizlet-card"
codesign --verify --strict "${app}/Contents/MacOS/gizlet-card"
card_archs=$(lipo -archs "${app}/Contents/MacOS/gizlet-card")
[[ " ${card_archs} " == *" arm64 "* && " ${card_archs} " == *" x86_64 "* ]] || { echo "error: gizlet-card is not universal: ${card_archs}" >&2; exit 1; }
test -x "${app}/Contents/MacOS/gizlet-lan"
codesign --verify --strict "${app}/Contents/MacOS/gizlet-lan"
lan_archs=$(lipo -archs "${app}/Contents/MacOS/gizlet-lan")
[[ " ${lan_archs} " == *" arm64 "* && " ${lan_archs} " == *" x86_64 "* ]] || { echo "error: gizlet-lan is not universal: ${lan_archs}" >&2; exit 1; }
test -f "${app}/Contents/Library/LaunchDaemons/io.gizlet.lan.plist"
plutil -lint "${app}/Contents/Library/LaunchDaemons/io.gizlet.lan.plist" >/dev/null

# Gizlet.app must never link ScreenCaptureKit (that permission surface stays isolated in GizletBridge).
if otool -L "${app}/Contents/MacOS/Gizlet" | grep -q ScreenCaptureKit; then
    echo 'error: Gizlet.app must not link ScreenCaptureKit' >&2
    exit 1
fi

# Standalone GizletBridge CLI build & unit tests (outside Gizlet.app).
swift build --package-path GizletKit --product GizletBridge
swift test --package-path GizletKit --filter 'GizletBridgeTests|AppLaunchTests'

# Release tooling.
for script in scripts/*.sh; do bash -n "${script}"; done
python3 -I -m unittest discover -s devops -p 'test_*.py'
echo 'CI passed.'
