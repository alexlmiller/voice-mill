#!/bin/bash
set -euo pipefail
scratch="$(python3 scripts/apple-storage.py root)"
work="$scratch/format-37"
lab="$PWD/Tests/FormatLab"
mkdir -p "$work"/{source,modules}
ref="$(git rev-parse '1f20cd2d3be1403e8fe59b6fe711825bf9a58e04^{commit}')"
[[ "$ref" == 1f20cd2d3be1403e8fe59b6fe711825bf9a58e04 ]] || { echo "Unexpected build 37 snapshot" >&2; exit 1; }
git archive "$ref" Shared/{Correction,Feedback,Stats,Personal,Calibration}.swift \
  Vendor/Parakeet Tools/model.json Keyboard/English/context_model.bin Tests/context_probe.py |
  tar -xf - -C "$work/source"
(cd "$work/source" && shasum -a 256 -c "$lab/reference.sha256" >/dev/null)
compile=(swiftc -parse-as-library -O -whole-module-optimization -module-cache-path "$work/modules")
"${compile[@]}" -enable-bare-slash-regex "$work"/source/Shared/{Correction,Feedback,Stats,Personal}.swift \
  "$lab/Baseline.swift" -o "$work/baseline"
if [[ "${1:-}" == all ]]; then
  "${compile[@]}" "$work"/source/Vendor/Parakeet/*.swift "$lab/Speech.swift" -o "$work/speech"
fi
if [[ "${2:-}" == 1 ]]; then
  "${compile[@]}" "$lab/Apple.swift" -o "$work/apple"
fi
