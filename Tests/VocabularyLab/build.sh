#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
root=$(python3 scripts/apple-storage.py root)
build=(swiftc -parse-as-library -module-cache-path "$root/mac-cache")
"${build[@]}" -O -whole-module-optimization Vendor/Parakeet/*.swift Tests/FormatLab/Speech.swift -o "$root/speech"
"${build[@]}" -O Shared/{VoiceBuffer,Offline}.swift Tests/VocabularyLab/AppleReplay.swift -o "$root/apple"
"${build[@]}" -enable-bare-slash-regex -D FORMAT_CONTEXT_ONLY \
  Shared/{Feedback,Correction,SpokenNumbers,Personal,Stats,FormatTrial,SmartClean,SmartProse,SmartLists}.swift \
  Keyboard/{EnglishContext,SpokenRepair}.swift Shared/Formatting/*.swift \
  Tests/VocabularyLab/Insertion.swift -o "$root/insertion"
echo "$root"
