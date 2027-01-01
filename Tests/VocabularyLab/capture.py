"""Generate synthetic speech for the local benchmark, never microphone input."""
import argparse
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import wave


def render(job):
    folder, index, voice, text = job
    path = folder / f"{index:04}.wav"
    subprocess.run(["say", "-v", voice, "-r", "168", "-o", path,
                    "--data-format=LEI16@16000", text], check=True)
    with wave.open(str(path)) as audio:
        if audio.getparams()[:3] != (1, 2, 16000) or not 0 < audio.getnframes() < 59 * 16000:
            raise ValueError(f"Unexpected format or duration for {index}")
        path.with_suffix(".pcm").write_bytes(audio.readframes(audio.getnframes()))
    path.unlink()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("--panel", type=Path, default=Path(__file__).with_name("panel.json"))
    parser.add_argument("--voices", nargs="+", default=["Samantha", "Daniel"])
    args = parser.parse_args()
    panel = json.loads(args.panel.read_text())
    folder = args.folder.resolve()
    folder.mkdir()
    samples = [dict(case, voice=voice) for case in panel for voice in args.voices]
    with ThreadPoolExecutor(max_workers=3) as pool:
        list(pool.map(render, [(folder, n, row["voice"], row["text"]) for n, row in enumerate(samples)]))
    (folder / "samples.json").write_text(json.dumps(samples, indent=2))
    (folder / "paths").write_text("".join(f"{folder}/{i:04}.pcm\n" for i in range(len(samples))))


if __name__ == "__main__":
    main()
