#!/bin/bash
set -euo pipefail
scratch="$(python3 scripts/apple-storage.py root)"
lab="$PWD/Tests/DecoderLab"
cd "$scratch/decoder-33"
if [[ ! -f data/iui.zip ]]; then
  echo "Missing corpora. Run make decoder-lab-fetch with the same EXTRAS value." >&2
  exit 1
fi
export HF_HOME="$PWD/hf" HF_HUB_OFFLINE=1
if [[ "$1" == 1 ]]; then
  test "$(git -C sym-src rev-parse HEAD)" = 88c49ac41624cd69ce7bcb14ce5a3164aaf417b4
  test -z "$(git -C sym-src status --porcelain --untracked-files=all)"
  swiftc -O -whole-module-optimization -module-cache-path mac-cache \
    sym-src/Sources/SymSpellSwift/*.swift "$lab/Symmetric.swift" -o symmetric
  python3 -B "$lab/data.py" --sym
else
  python3 -B "$lab/data.py"
fi
python3 -B "$lab/evaluate.py" fit
if [[ "$1" == 1 ]]; then
  bert-env/bin/python -B "$lab/evaluate.py" test --sym --bert
else
  python3 -B "$lab/evaluate.py" test
fi
python3 -B "$lab/confirm.py"
python3 -B "$lab/summary.py"
