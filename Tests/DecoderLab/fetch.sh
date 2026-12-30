#!/bin/bash
# Optional network step. The benchmark itself works offline.
set -euo pipefail
scratch="$(python3 scripts/apple-storage.py root)"
mkdir -p "$scratch/decoder-33/data"
cd "$scratch/decoder-33"
download() {
  if [[ ! -f "$2" ]]; then
    curl -fsSL --max-time 180 --max-filesize 35000000 "$1" -o "$2.partial"
    mv "$2.partial" "$2"
  fi
}
google=https://raw.githubusercontent.com/google-research-datasets/tap-typing-with-touch-sensing-images/b7a6d7fb3d2ce9f8d5bb24ec492a720636da7bd4
for f in keyboard_data.json prompt_data.csv touch_data.csv; do
  download "$google/$f" "data/$f"
done
download https://www.yorku.ca/mack/phrases2.txt data/york.txt
download https://www.keithv.com/software/enronmobile/bi320.txt data/mail.txt
download https://zenodo.org/records/24225302/files/vertanen_noisy_typing_json.zip data/iui.zip

if [[ "$1" == 1 ]]; then
  if [[ ! -d sym-src ]]; then
    git init -q sym-src
    git -C sym-src fetch -q --depth=1 https://github.com/gdetari/SymSpellSwift.git \
      88c49ac41624cd69ce7bcb14ce5a3164aaf417b4
    git -C sym-src checkout -q --detach FETCH_HEAD
  fi
  mkdir -p tiny
  bert=https://huggingface.co/google/bert_uncased_L-2_H-128_A-2/resolve/30b0a37ccaaa32f332884b96992754e246e48c5f
  for f in config.json vocab.txt model.safetensors; do
    download "$bert/$f" "tiny/$f"
  done
  export UV_CACHE_DIR="$PWD/uv-cache" UV_NO_PROGRESS=1
  if [[ ! -d bert-env ]]; then
    uv venv --python 3.12 --no-python-downloads bert-env
  fi
  uv pip install --python bert-env/bin/python --only-binary :all: \
    torch==2.8.0 transformers==4.57.3 numpy==2.3.5 safetensors==0.6.2
fi
