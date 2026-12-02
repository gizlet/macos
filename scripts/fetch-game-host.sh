#!/usr/bin/env bash
set -euo pipefail
root=$(cd "$(dirname "$0")/.." && pwd)
output="$root/build/game-host/gizlet-game-host"
checksum=761e0eae02767864b03444cc8888ef06ea8ac272e64b211d4af0d44d46734e3c
verify() { echo "$checksum  $1" | shasum -a 256 -c - >/dev/null; }
if [[ -f "$output" ]] && verify "$output"; then exit 0; fi
mkdir -p "$(dirname "$output")"
temporary=$(mktemp "${output}.XXXXXX")
trap 'rm -f "$temporary"' EXIT
curl --fail --location --retry 3 --output "$temporary" https://github.com/gizlet/skill/releases/download/hosted-input-v0.1.0/gizlet-game-host
verify "$temporary"
chmod 755 "$temporary"
mv "$temporary" "$output"
