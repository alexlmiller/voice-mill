"""Hold the speech samples fixed and vary only the internal silence."""
import array
import hashlib
import json
import subprocess
import sys
import wave
from pathlib import Path

LAB = Path(__file__).resolve().parent
STORAGE = LAB.parents[1] / "scripts/apple-storage.py"
ROOT = Path(subprocess.check_output([sys.executable, STORAGE, "root"], text=True).rstrip("\n")) / "format-37"


def messages(filename="messages.txt"):
    for line in (LAB / filename).read_text().splitlines():
        left, right = line.replace(" / ", "\n\n").split(" | ")
        yield left, right


def synthesize(text, voice):
    path = ROOT / "sample.wav"
    subprocess.run(["say", "-v", voice, "-r", "168", "-o", str(path),
                    "--data-format=LEI16@16000", text.replace("\n\n", " ")], check=True)
    with wave.open(str(path), "rb") as audio:
        assert audio.getparams()[:3] == (1, 2, 16000)
        data = array.array("h", audio.readframes(audio.getnframes()))
    active = [i for i, x in enumerate(data) if abs(x) > 100]
    assert active, "No synthetic speech"
    return data[max(0, active[0] - 320):active[-1] + 321].tobytes()


def replay(model, long=False):
    manifest = json.loads((ROOT / "source/Tools/model.json").read_text())
    for filename, digest in manifest["files"].items():
        with (model / filename).open("rb") as file:
            if hashlib.file_digest(file, "sha256").hexdigest() != digest:
                raise ValueError("Unrecognized model file " + filename)
    items, paths = [], []
    for i, (left, right) in enumerate(messages("long.txt" if long else "messages.txt")):
        voice = ["Samantha", "Daniel"][i % 2]
        a, b = [synthesize(text, voice) for text in (left, right)]
        for gap, lead in ([(850, 0), (850, 1500)] if long else [(100, 0), (1200, 0)]):
            path = ROOT / f"{i}-{gap}-{lead}.pcm"
            pcm = bytes(32 * lead) + a + bytes(32 * gap) + b
            path.write_bytes(pcm)
            paths.append(str(path))
            items.append(dict(index=i, gap=gap, lead=lead, voice=voice, duration=len(pcm)/32000,
                              split=lead/1000 + len(a)/32000, target=left + " " + right, left=left))
    proc = subprocess.run([ROOT / "speech", model], input="\n".join(paths) + "\n",
                          text=True, stdout=subprocess.PIPE, check=True, timeout=300)
    for item, text in zip(items, proc.stdout.splitlines(), strict=True):
        item["text"] = json.loads(text)
        if not item["text"].strip():
            raise ValueError("Empty recognition")
    (ROOT / ("long.json" if long else "audio.json")).write_text(json.dumps(items, indent=2))
    print(len(items), "synthetic recordings decoded, over 15 s:",
          sum(x["duration"] > 15 for x in items))


if __name__ == "__main__":
    replay(Path(sys.argv[1]), "--long" in sys.argv)
