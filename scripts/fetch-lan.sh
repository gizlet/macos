#!/usr/bin/env bash
# Puts gizlet-lan, the Virtual LAN daemon (https://github.com/gizlet/lan,
# MIT OR Apache-2.0), in build/lan/. It downloads the pinned universal release
# and checks its SHA-256; the app embeds it beside its executable and signs it
# with the app alongside Contents/Library/LaunchDaemons/io.gizlet.lan.plist.
#
# GIZLET_LAN_BIN=/path/to/gizlet-lan uses a local build instead, for
# development only: it is not checked against the pin.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
output="$root/build/lan/gizlet-lan"
version=v0.2.0
url=https://github.com/gizlet/lan/releases/download/${version}/gizlet-lan-macos
checksum=0599e8331974d64722efc550350219b873b1a23d56169ef31d0b75660e0b2de7

# The Launcher hosts through gizlet-lan's per-LAN protocol: the bundled daemon must be at least
# LanControl.minimumDaemonVersion, or the app could never host.
check_protocol() {
    local need have
    need=$(sed -n 's/.*minimumDaemonVersion = "\([0-9.]*\)".*/\1/p' "$root/GizletKit/Sources/GizletCore/LanClient.swift")
    have=$("$1" --version | awk '{print $2}')
    if [[ -z "$need" || -z "$have" || "$(printf '%s\n%s\n' "$need" "$have" | sort -V | head -1)" != "$need" ]]; then
        echo "error: $1 is gizlet-lan ${have:-?}; the Launcher needs ${need:-?} or later" >&2
        exit 1
    fi
}

mkdir -p "$(dirname "$output")"
if [[ -n "${GIZLET_LAN_BIN:-}" ]]; then
    install -m 755 "$GIZLET_LAN_BIN" "$output"
    echo "Using the local gizlet-lan at $GIZLET_LAN_BIN (not the pinned ${version})." >&2
    check_protocol "$output"
    exit 0
fi
verify() { echo "$checksum  $1" | shasum -a 256 -c - >/dev/null; }
if [[ -f "$output" ]] && verify "$output"; then check_protocol "$output"; exit 0; fi
temporary=$(mktemp "${output}.XXXXXX")
trap 'rm -f "$temporary"' EXIT
curl --fail --location --retry 3 --output "$temporary" "$url"
verify "$temporary"
chmod 755 "$temporary"
check_protocol "$temporary"
mv "$temporary" "$output"
