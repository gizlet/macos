#!/usr/bin/env bash
# Puts gizlet-card, the helper that reads and writes a Gizlet OS card's ext4
# data partition (https://github.com/gizlet/card-tool, GPL-2.0), in
# build/card-tool/. It downloads the pinned release and checks its SHA-256;
# the app embeds it beside its executable and signs it with the app.
#
# GIZLET_CARD_TOOL=/path/to/gizlet-card uses a local build instead, for
# development only: it is not checked against the pin.
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
output="$root/build/card-tool/gizlet-card"
version=v0.1.0
url=https://github.com/gizlet/card-tool/releases/download/${version}/gizlet-card-macos
# PLACEHOLDER until gizlet/card-tool v0.1.0 is published: replace these zeros
# with the SHA-256 of gizlet-card-macos from that release's SHA256SUMS.
checksum=0000000000000000000000000000000000000000000000000000000000000000
placeholder=0000000000000000000000000000000000000000000000000000000000000000

mkdir -p "$(dirname "$output")"
if [[ -n "${GIZLET_CARD_TOOL:-}" ]]; then
    install -m 755 "$GIZLET_CARD_TOOL" "$output"
    echo "Using the local gizlet-card at $GIZLET_CARD_TOOL (not the pinned ${version})." >&2
    exit 0
fi
if [[ "$checksum" == "$placeholder" ]]; then
    rm -f "$output"
    echo "::warning::gizlet-card ${version} is not pinned yet (placeholder SHA-256 in scripts/fetch-card-tool.sh); building without it." >&2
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
