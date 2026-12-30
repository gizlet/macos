#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
output="$root/build/game-host/gizlet-game-host"
checksum=36939030c84f171b8163d1e8043862318cbcb3c2ee54d5d6ff59cfd4727d31fe
verify() { echo "$checksum  $1" | shasum -a 256 -c - >/dev/null; }
if [[ -f "$output" ]] && verify "$output"; then exit 0; fi
mkdir -p "$(dirname "$output")"
temporary=$(mktemp "${output}.XXXXXX")
trap 'rm -f "$temporary"' EXIT
curl --fail --location --retry 3 --output "$temporary" https://github.com/gizlet/skill/releases/download/hosted-input-v0.3.0/gizlet-game-host
verify "$temporary"
chmod 755 "$temporary"
mv "$temporary" "$output"
