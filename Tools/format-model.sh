#!/bin/bash
# Pinned static XCFrameworks from the sherpa-onnx 2.0.4 and onnxruntime-libs
# 1.28.2 Package.swift manifests. No network calls at runtime.
set -euo pipefail
python3 -B Tools/model_storage.py formatter
mkdir -p .build/formatter
cd .build/formatter
fetch() {
  if [[ ! -f "$1" ]]; then
    curl --proto '=https' -fsSL --retry 2 --max-time 300 "$2" -o "$1.part"
    echo "$3  $1.part" | shasum -a 256 -c -
    mv "$1.part" "$1"
  fi
  echo "$3  $1" | shasum -a 256 -c -
}

base=https://github.com/k2-fsa/sherpa-onnx/releases/download
fetch edge.tar.bz2 "$base/punctuation-models/sherpa-onnx-online-punct-en-2024-08-06.tar.bz2" \
  9f5e5a72c7d2829635bd074fce92b6bbd5b78da8a52e7ad8ed1be933f366b99d
archive=./sherpa-onnx-online-punct-en-2024-08-06
tar -xjf edge.tar.bz2 --strip-components 2 "$archive/model.int8.onnx" "$archive/bpe.vocab"
echo "e118b7ad88c54db562517df49e1cffd4836d166c34fb190fd311d7f34eb238f5  bpe.vocab" | shasum -a 256 -c -
echo "9d611f445fe4a46186080fe161be6059d87d72eb88d3a8cb00c1a06e83a6067e  model.int8.onnx" | shasum -a 256 -c -
fetch sherpa.zip "$base/xcframework/sherpa-onnx-v2.0.4-ios-static.xcframework.zip" \
  4a4e58ea56acfb240003cb2fcf15c88117b3afbc75e779ab7fa12c7a005c8979
fetch ort.zip https://github.com/csukuangfj/onnxruntime-libs/releases/download/v1.28.2/onnxruntime-ios-static-xcframework-1.28.2.xcframework.zip \
  2c2299acbb461d26d4bac4bc85985d40e7c7177ed6072703ae0846d88b0b4599
ditto -x -k sherpa.zip .
ditto -x -k ort.zip .
fetch apache-license https://raw.githubusercontent.com/k2-fsa/sherpa-onnx/v2.0.4/LICENSE \
  cfc7749b96f63bd31c3c42b5c471bf756814053e847c10f3eb003417bc523d30
fetch ort-license https://raw.githubusercontent.com/microsoft/onnxruntime/v1.28.2/LICENSE \
  2f07c72751aed99790b8a4869cf2311df85a860b22ded05fa22803587a48922c
fetch ort-notices https://raw.githubusercontent.com/microsoft/onnxruntime/v1.28.2/ThirdPartyNotices.txt \
  0e07b95f3a8d6230037707c5c4a2b554d12c4cb67369669ac255635528ffcee2
{
  printf '%s\n' 'Edge-Punct-Casing (frankyoujian), sherpa-onnx 2.0.4 (k2-fsa)' \
    'https://huggingface.co/frankyoujian/Edge-Punct-Casing' 'https://github.com/k2-fsa/sherpa-onnx'
  cat apache-license
  printf '\nONNX Runtime 1.28.2\n'
  cat ort-license ort-notices
} > FormatNotices.txt
