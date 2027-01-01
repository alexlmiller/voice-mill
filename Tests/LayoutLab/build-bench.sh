#!/bin/bash
set -eu
cd "$(dirname "$0")/../.."
root=$(python3 scripts/apple-storage.py root)
swiftc -parse-as-library -O -module-cache-path "$root/mac-cache" -enable-bare-slash-regex \
  Shared/{Feedback,Correction,SpokenNumbers,Stats,Personal}.swift \
  Shared/Formatting/{FormattingStyle,SpokenCommands}.swift Keyboard/SpokenRepair.swift \
  Tests/LayoutLab/Bench.swift -o "$root/bench"
echo "$root/bench"
