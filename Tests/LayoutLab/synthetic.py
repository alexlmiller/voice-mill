"""Pass only the invented fixture text through macOS speech and Parakeet."""
import json
from pathlib import Path
import subprocess
import sys
import tempfile
import wave

import lab


def synthesize(rows, speech, model):
    with tempfile.TemporaryDirectory(dir=speech.parent) as tmp:
        paths = []
        wav = Path(tmp) / "voice.wav"
        for i, row in enumerate(rows):
            voice = ("Samantha", "Daniel")[i % 2]
            subprocess.run(["say", "-v", voice, "-r", "168", "-o", wav,
                            "--data-format=LEI16@16000", " ".join(row["parts"])], check=True)
            with wave.open(str(wav)) as f:
                if f.getparams()[:3] != (1, 2, 16000) or not 0 < f.getnframes() < 59 * 16000:
                    raise ValueError("Invalid synthetic sample")
                path = Path(tmp) / f"{i}.pcm"
                path.write_bytes(f.readframes(f.getnframes()))
                paths.append(str(path))
        out = subprocess.run([speech, model], input="\n".join(paths) + "\n",
                             text=True, stdout=subprocess.PIPE, check=True, timeout=300)
        return {r["id"]: json.loads(s) for r, s in zip(rows, out.stdout.splitlines(), strict=True)}


if __name__ == "__main__":
    rows = [r for r in lab.cases() if r["suite"] != "legacy"]
    result = synthesize(rows, Path(sys.argv[1]), Path(sys.argv[2]))
    if not all(t.strip() for t in result.values()):
        raise ValueError("Empty transcript")
    print(json.dumps(result))
