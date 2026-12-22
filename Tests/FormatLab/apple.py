"""Run on-device Apple inference once per unique eligible text in the comparison panel."""
import json
import selectors
import subprocess
import time
import sys
from data import clean, rows, panel, ROOT
from formatters import eligible, numbered


def collect(index=False):
    samples = [s for s in rows(True) if panel(s)]
    clean(samples)
    inputs = list(dict.fromkeys(r["cleaned"] for r in samples if eligible(r["cleaned"])))
    if index:
        inputs = [text for text in inputs if numbered(text)[1]]
    dest = ROOT / ("index.jsonl" if index else "apple.jsonl")
    command = [ROOT / "apple"] + (["--index"] if index else [])
    with subprocess.Popen(command, text=True, stdin=subprocess.PIPE,
                          stdout=subprocess.PIPE) as proc, selectors.DefaultSelector() as sel:
        sel.register(proc.stdout, selectors.EVENT_READ)
        def receive():
            if not sel.select(timeout=40):
                proc.kill()
                raise TimeoutError("No response from Apple")
            line = proc.stdout.readline().strip()
            if not line:
                raise RuntimeError("Apple runner exited")
            return line
        try:
            state = receive()
            if state != "available":
                raise RuntimeError(state)
            with dest.open("w") as out:
                for i, text in enumerate(inputs):
                    start = time.perf_counter()
                    proc.stdin.write((numbered(text)[0] if index else text) + "\n")
                    proc.stdin.flush()
                    reply = json.loads(receive())
                    ms = (time.perf_counter() - start) * 1000
                    print(json.dumps([text, reply, ms]), file=out, flush=True)
                    if i % 10 == 0:
                        print(i + 1, "of", len(inputs), round(ms), "ms", flush=True)
        finally:
            proc.stdin.close()


if __name__ == "__main__":
    collect(index="--index" in sys.argv)
