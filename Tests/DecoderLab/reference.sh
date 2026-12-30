#!/bin/bash
# Build from immutable sources, even after the working keyboard evolves.
set -euo pipefail
scratch="$(python3 scripts/apple-storage.py root)"
lab="$PWD/Tests/DecoderLab"
root="$scratch/decoder-33"
mkdir -p "$root" "$root/English"
# No Git history is required. The four changed sources come from build 33.
mkdir -p "$root/Keyboard" "$root/Shared" "$root/Vendor" "$root/Tests"
cp -R Keyboard/English "$root/Keyboard/"
cp -R Vendor/Swipe "$root/Vendor/"
cp Keyboard/{Conventions,EnglishData}.swift "$root/Keyboard/"
cp Shared/{Feedback,Correction,Stats}.swift "$root/Shared/"
cp Tests/{context_probe,touch_replay}.py "$root/Tests/"
cp "$lab"/Build33/Keyboard/*.swift "$root/Keyboard/"
cp "$lab"/Build33/Shared/*.swift "$root/Shared/"
cp "$lab"/Build33/Vendor/Swipe/*.swift "$root/Vendor/Swipe/"
(cd "$root" && shasum -a 256 -c "$lab/Build33/SHA256SUMS" >/dev/null)
cd "$root"
cp Keyboard/English/{context_model.bin,word_followers.txt,strong_endings.txt,frequent_pairs.txt,phrase_starts.txt,emoji_predictions.txt} English/
python3 -B Tests/context_probe.py Keyboard/English/context_model.bin
swiftc -O -whole-module-optimization -Xcc -DACCELERATE_NEW_LAPACK -module-cache-path mac-cache \
  -enable-bare-slash-regex Shared/{Feedback,Correction,Stats,Calibration}.swift \
  Keyboard/Conventions.swift Vendor/Swipe/*.swift Keyboard/{EnglishData,EnglishContext,SpellingSearch,Words}.swift \
  "$lab/Reference.swift" -o reference
