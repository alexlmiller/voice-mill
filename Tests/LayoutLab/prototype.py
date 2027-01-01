"""Replay flat transcripts. Only invented examples can be exported for comparison."""
import argparse
import json
from pathlib import Path
import re
import subprocess
import sys
import time

import lab
import projection
from lists import format_lists
from paragraphs import paragraph
from punctuation import punctuate


def cleanup(executable, texts):
    lines = "".join(json.dumps(dict(text=t, dictionary={})) + "\n" for t in texts)
    result = subprocess.run([executable], input=lines, text=True, capture_output=True, check=True)
    values = [json.loads(line)["cleaned"] for line in result.stdout.splitlines()]
    if len(values) != len(texts):
        raise ValueError("Missing cleanup result")
    return values


def stages(text):
    commas = punctuate(text)
    lists = format_lists(commas)
    return commas, lists, paragraph(lists)


def evaluate(texts, cleaned):
    counts = dict(messages=len(texts), before_rules=0, punctuation=0, lists=0, paragraphs=0, rules_changed=0)
    outputs = []
    start = time.perf_counter()
    for raw, base in zip(texts, cleaned, strict=True):
        commas, lists, final = stages(base)
        counts["before_rules"] += raw != base
        counts["punctuation"] += commas != base
        counts["lists"] += lists != commas
        counts["paragraphs"] += final != lists
        counts["rules_changed"] += final != base
        outputs.append(final)
    print(counts, "Python total ms", round(1000 * (time.perf_counter() - start), 2))
    return outputs


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("runner", type=Path, help="Directory printed by build-replay.sh")
    source = parser.add_mutually_exclusive_group()
    source.add_argument("--stdin", action="store_true", help="JSON array of transcripts, aggregate output only")
    source.add_argument("--synthetic", type=Path, help="Transcripts from synthetic.py")
    parser.add_argument("--apple", action="store_true", help="Try local punctuation proposals before rules")
    parser.add_argument("--ballot", type=Path)
    args = parser.parse_args()
    if args.stdin:
        if args.ballot:
            parser.error("Cannot export stdin")
        texts = json.load(sys.stdin)
        if not isinstance(texts, list) or not all(isinstance(t, str) for t in texts):
            parser.error("Expected an array of strings")
    else:
        rows = lab.cases()
        if args.synthetic:
            data = json.loads(args.synthetic.read_text())
            rows = [r for r in rows if r["suite"] != "legacy"]
            texts = [data[r["id"]] for r in rows]
        else:
            texts = [" ".join(r["parts"]) for r in rows]
    cleaned = cleanup(args.runner.resolve() / "cleanup", texts)
    inputs = cleaned
    if args.apple:
        inputs = projection.proposals(args.runner.resolve() / "prose", cleaned)
        print("Apple changed", sum(a != b for a, b in zip(cleaned, inputs)))
    outputs = evaluate(texts, inputs)
    if args.stdin:
        return
    ballot = []
    for row, base, final in zip(rows, cleaned, outputs, strict=True):
        gaps = row["gaps"]
        expected = gaps.count("bullet") + gaps.count("number")
        markers = len(re.findall(r"(?m)^(?:- |\d+\. )", final))
        if expected or markers:
            print(row["id"], "item markers", markers, "expected", expected,
                  "closing paragraph", "\n\n" in final)
        ballot.append(dict(id=row["id"], outputs={"Swift cleanup": base, "Prototype": final}))
    if args.ballot:
        html = (lab.HERE / "ballot.html").read_text()
        with args.ballot.open("x") as out:
            out.write(html.replace("__DATA__", json.dumps(ballot).replace("<", "\\u003c")))


if __name__ == "__main__":
    main()
