#!/bin/bash
# Optional network stage. No benchmark inputs are sent.
set -euo pipefail
scratch="$(python3 scripts/apple-storage.py root)"
mkdir -p "$scratch/format-37/models"
cd "$scratch/format-37"
export UV_CACHE_DIR="$PWD/uv-cache" UV_NO_PROGRESS=1
test -x env/bin/python || uv venv --python 3.12 --no-python-downloads env
uv pip install --python env/bin/python --only-binary :all: numpy==2.3.5 onnxruntime==1.23.2 \
  tokenizers==0.22.1 sentencepiece==0.2.1 sherpa-onnx==2.0.4
cd models
fetch_model() {
  if [[ ! -f "$1" ]]; then
    curl --proto '=https' -fsSL --max-time 240 --max-filesize 460000000 --retry 2 "$2" -o "$1.part"
    echo "$3  $1.part" | shasum -a 256 -c -
    mv "$1.part" "$1"
  fi
  echo "$3  $1" | shasum -a 256 -c -
}
full=https://huggingface.co/1-800-BAD-CODE/punctuation_fullstop_truecase_english/resolve/b26fd1c40e88678859048898218ea4edcc24c84a
fetch_model punct_cap_seg_en.onnx "$full/punct_cap_seg_en.onnx" dd922d459da618cd324280889740608b76fb3e9e61d3f402291be1251f91421b
fetch_model spe_32k_lc_en.model "$full/spe_32k_lc_en.model" 9e86d0263de80b3b68327a21f5350c8cdf846e4c4400253c9baf05e3d44871c3
fetch_model model.onnx https://huggingface.co/segment-any-text/sat-3l-sm/resolve/137da054051ad9f1eac42025f758db4ac9f22535/model.onnx 036276f1ed362ceb4191deeeaef20e1931d2b5c1173ea9938a071ff35c062a71
fetch_model tokenizer.json https://huggingface.co/FacebookAI/xlm-roberta-base/resolve/e73636d4f797dec63c3081bb6ed5c7b0bb3f2089/tokenizer.json a898ea75433890f6610f4e470b8ebeb0c21dce5c8dd61f892eb09eb5919d2e2c
archive=sherpa-onnx-online-punct-en-2024-08-06
fetch_model edge.tar.bz2 "https://github.com/k2-fsa/sherpa-onnx/releases/download/punctuation-models/$archive.tar.bz2" 9f5e5a72c7d2829635bd074fce92b6bbd5b78da8a52e7ad8ed1be933f366b99d
tar -xjf edge.tar.bz2 --strip-components 2 "./$archive/model.int8.onnx" "./$archive/bpe.vocab"
echo "e118b7ad88c54db562517df49e1cffd4836d166c34fb190fd311d7f34eb238f5  bpe.vocab" | shasum -a 256 -c -
echo "9d611f445fe4a46186080fe161be6059d87d72eb88d3a8cb00c1a06e83a6067e  model.int8.onnx" | shasum -a 256 -c -
