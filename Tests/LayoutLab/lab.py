"""Compare layout choices on punctuated, pre-segmented dictation."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import time

HERE = Path(__file__).resolve().parent
SEPARATORS = {"space": " ", "line": "\n", "paragraph": "\n\n", "bullet": "\n- ", "number": "\n"}


def cases():
    rows = json.loads((HERE / "cases.json").read_text())
    for row in rows:
        row["suite"] = "design"
    for row in json.loads((HERE / "challenge.json").read_text()):
        rows.append(dict(row, suite="challenge"))
    for name in ("messages", "long"):
        path = HERE.parent / "FormatLab" / (name + ".txt")
        for n, raw in enumerate(path.read_text().splitlines(), 1):
            text = raw.replace(" | ", " ").replace(" / ", "\n")
            pieces = re.split(r"(?<=[.!?])([ \n])", text)
            gaps = ["paragraph" if s == "\n" else "space" for s in pieces[1::2]]
            assert gaps.count("paragraph") == raw.count(" / ")
            rows.append(dict(id=f"{name}-{n}", suite="legacy", kind="prose", parts=pieces[::2], gaps=gaps))
    assert len(set(row["id"] for row in rows)) == len(rows)
    for row in rows:
        assert len(row["parts"]) == len(row["gaps"]) + 1
        assert all(p and p == p.strip() for p in row["parts"])
        assert set(row["gaps"]) <= SEPARATORS.keys()
        if "pauses" in row:
            assert len(row["pauses"]) == len(row["gaps"])
    return rows


def collect(executable, rows, path, prose=False):
    with path.open("x") as out, subprocess.Popen(
            [executable], stdin=subprocess.PIPE, stdout=subprocess.PIPE, text=True) as proc:
        if prose and proc.stdout.readline().strip() != "available":
            raise RuntimeError("Apple model unavailable")
        for row in rows:
            parts = row["parts"]
            if len(parts) == 1:
                continue
            start = time.monotonic()
            print(" ".join(parts) if prose else json.dumps(parts), file=proc.stdin, flush=True)
            reply = proc.stdout.readline()
            if not reply:
                raise RuntimeError("Model runner stopped")
            print(json.dumps(dict(parts=parts, answer=json.loads(reply),
                                  ms=round(1000 * (time.monotonic() - start)))), file=out, flush=True)
        proc.stdin.close()
        if proc.wait():
            raise RuntimeError("Model runner failed")


def cues(parts, broad=False):
    """Only look at text. Fixture pauses and labels are not inputs."""
    gaps = ["space"] * (len(parts) - 1)
    if not gaps:
        return gaps
    for i, part in enumerate(parts[1:]):
        pivot = re.match(r"(?i)(by the way|separately|on another note|oh, and|as for|as far as)\b", part)
        request = re.match(r"(?i)((can|could|would) you|what I'd like|please)\b", part)
        if pivot or (i >= 1 and request):
            gaps[i] = "paragraph"
        elif broad and i >= 1 and (part.endswith("?") or re.match(r"(?i)(the other|the part|I also|we should)\b", part)):
            gaps[i] = "paragraph"

    if re.match(r"(?i)^(hi|hello|dear|good morning|good afternoon)\b.*,\Z", parts[0]):
        gaps[0] = "line"
        if len(parts) >= 4 and parts[-2].endswith(","):
            gaps[-2:] = ["paragraph", "line"]

    count = 0
    for word, part in zip(("first", "second", "third", "fourth", "fifth"), parts[1:]):
        if not part.lower().startswith(word + ","):
            break
        count += 1
    style = "number"
    if count < 2:
        if not broad or not re.search(r"(?i)\b(things|items|what's left|the following)\b", parts[0]):
            return gaps
        style = "bullet"
        count = 0
        for part in parts[1:]:
            if re.match(r"(?i)(thanks|thank you|I think|let me know|can you|could you|if you)\b", part):
                break
            count += 1
    if count >= 2:
        gaps[:count] = [style] * count
        if count < len(gaps):
            gaps[count] = "paragraph"
    return gaps


def render(parts, gaps):
    if len(gaps) != len(parts) - 1:
        raise ValueError("Wrong separator count")
    return parts[0] + "".join(SEPARATORS[g] + p for g, p in zip(gaps, parts[1:]))


def project(parts, reply):
    """Only copy blank-line positions when every word aligns."""
    def words(text):
        return re.findall(r"\w+", text.casefold())

    flat = ["space"] * (len(parts) - 1)
    if not reply or words(reply) != words(" ".join(parts)):
        return flat
    breaks = {len(words(reply[:m.start()])) for m in re.finditer(r"\n[ \t]*\n", reply)}
    offset = 0
    for i, part in enumerate(parts[:-1]):
        offset += len(words(part))
        if offset in breaks:
            flat[i] = "paragraph"
    return flat


def predictions(row, model, prose=None):
    parts = row["parts"]
    flat = ["space"] * (len(parts) - 1)
    result = {"Flat": flat, "Conservative": cues(parts), "Broad": cues(parts, True)}
    if "pauses" in row:
        result["Pause"] = ["paragraph" if ms >= 1800 else "space" for ms in row["pauses"]]
    if model is not None:
        answer = model[tuple(parts)]["answer"] if flat else []
        valid = isinstance(answer, list) and len(answer) == len(flat) and all(isinstance(g, str) and g in SEPARATORS for g in answer)
        result["Apple labels"] = answer if valid else flat
        if not valid:
            print("Rejected model layout", row["id"])
    if prose is not None:
        result["Apple prose"] = project(parts, prose[tuple(parts)]["answer"]) if flat else []
    return result


def score(samples):
    print("Method         exact   correct   extra  missed  wrong type")
    for name in samples[0][1]:
        exact = correct = extra = missed = wrong = 0
        for row, outputs in samples:
            exact += outputs[name] == row["gaps"]
            for pred, gold in zip(outputs[name], row["gaps"]):
                if pred == gold:
                    correct += pred != "space"
                elif gold == "space":
                    extra += 1
                elif pred == "space":
                    missed += 1
                else:
                    wrong += 1
        print(f"{name:14} {exact:5} {correct:9} {extra:7} {missed:7} {wrong:11}")


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--suite", choices=["design", "legacy", "challenge"], default="challenge")
    parser.add_argument("--ballot", type=Path)
    parser.add_argument("--prose", type=Path, help="Read existing paragraph prompt responses from JSONL")
    parser.add_argument("--model", type=Path, help="Read model responses from JSONL")
    parser.add_argument("--run", type=Path, help="Run Swift executable and write responses to --model")
    args = parser.parse_args()
    rows = cases()
    if args.run:
        if not args.model or not args.prose:
            parser.error("--run requires --model and --prose output paths")
        collect(args.run.resolve(), rows, args.model)
        collect(args.run.resolve().with_name("prose"), rows, args.prose, prose=True)

    def load(path):
        if not path:
            return None
        records = [json.loads(line) for line in path.read_text().splitlines()]
        times = sorted(r["ms"] for r in records)
        print(path.name, "calls, median ms, p95 ms", len(times), times[len(times)//2], times[int(.95*len(times))])
        return {tuple(r["parts"]): r for r in records}

    model, prose = load(args.model), load(args.prose)
    samples = [(row, predictions(row, model, prose)) for row in rows]
    for suite in ("design", "challenge", "legacy"):
        group = [s for s in samples if s[0]["suite"] == suite]
        print(suite, len(group))
        score(group)
    new = [s for s in samples if s[0]["suite"] == args.suite]
    if args.ballot:
        data = []
        for row, plans in new:
            outputs = {k: render(row["parts"], v) for k, v in dict(plans, Reference=row["gaps"]).items()}
            data.append(dict(id=row["id"], outputs=outputs))
        html = (HERE / "ballot.html").read_text()
        with args.ballot.open("x") as out:
            out.write(html.replace("__DATA__", json.dumps(data).replace("<", "\\u003c")))


if __name__ == "__main__":
    main()
