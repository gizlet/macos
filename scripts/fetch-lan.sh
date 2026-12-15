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
version=v0.1.0
url=https://github.com/gizlet/lan/releases/download/${version}/gizlet-lan-macos
checksum=567cb242a22238cc5cae8b23fe81bc8878d5f254946c5535e6530f0076c7ae69

mkdir -p "$(dirname "$output")"
if [[ -n "${GIZLET_LAN_BIN:-}" ]]; then
    install -m 755 "$GIZLET_LAN_BIN" "$output"
    echo "Using the local gizlet-lan at $GIZLET_LAN_BIN (not the pinned ${version})." >&2
    exit 0
fi
verify() { echo "$checksum  $1" | shasum -a 256 -c - >/dev/null; }
if [[ -f "$output" ]] && verify "$output"; then exit 0; fi
temporary=$(mktemp "${output}.XXXXXX")
trap 'rm -f "$temporary"' EXIT
curl --fail --location --retry 3 --output "$temporary" "$url"
verify "$temporary"
chmod 755 "$temporary"
mv "$temporary" "$output"
