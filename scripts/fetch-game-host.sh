#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
output="$root/build/game-host/gizlet-game-host"
checksum=a6bc0e01c329eed18fadd5f114b6fbc8e18e2f670352493592cfd4e0e82776f0
verify() { echo "$checksum  $1" | shasum -a 256 -c - >/dev/null; }
if [[ -f "$output" ]] && verify "$output"; then exit 0; fi
mkdir -p "$(dirname "$output")"
temporary=$(mktemp "${output}.XXXXXX")
trap 'rm -f "$temporary"' EXIT
curl --fail --location --retry 3 --output "$temporary" https://github.com/gizlet/skill/releases/download/hosted-input-v0.2.0/gizlet-game-host
verify "$temporary"
chmod 755 "$temporary"
mv "$temporary" "$output"
