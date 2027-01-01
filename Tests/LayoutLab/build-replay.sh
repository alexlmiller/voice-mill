#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
root=$(python3 scripts/apple-storage.py root)
compile=(swiftc -parse-as-library -O -module-cache-path "$root/mac-cache")
"${compile[@]}" -enable-bare-slash-regex Shared/{Correction,Feedback,SpokenNumbers,Stats,Personal}.swift \
  Tests/FormatLab/Baseline.swift -o "$root/cleanup"
"${compile[@]}" Tests/FormatLab/Apple.swift -o "$root/prose"
if [[ "${1:-}" == --speech ]]; then
  "${compile[@]}" Vendor/Parakeet/*.swift Tests/FormatLab/Speech.swift -o "$root/speech"
fi
echo "$root"
