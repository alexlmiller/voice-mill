"""Measure three offline formatters. Raw text enters via stdin only."""
import argparse
import json
import math
import os
from pathlib import Path
import random
import re
from statistics import median
import subprocess
import sys
from time import perf_counter


def repairs(text):
    if "\n" in text:
        return "\n".join(repairs(line) for line in text.split("\n"))
    if re.search(r'["“”`\n/@_]', text):
        return text
    # Protect literal discussions of punctuation and reported speech.
    if not re.search(r"(?i)\b(word|say|said|type|write|literal|time|trial|school|class|pay|a|the|this|that) period\b", text):
        text = re.sub(r" period\.(?= (?:Next|Then|Now)\b)", ".", text)
    # A speaker restarts with the same short lead and explicitly replaces a name.
    text = re.sub(r"\b(I (?:was |am )?[a-z]+ (?:to|with) [A-Z][a-z]+ and )([A-Z][a-z]+) "
                  r"(?:about )?[Ss]orry,? not \2,? ([A-Z][a-z]+)\. (?=\1\3\b)", "", text)
    # Only accept an explicit restatement of a plan with the same destination.
    text = re.sub(r"\b(I want to )(?:head|go) (to (?:the )?[a-z]+ at )\d{1,2} (o['’]clock(?: today)?)\. "
                  r"(?:And then )?[Aa]ctually,? no,? (?=\1(?:go|head) \2\d{1,2} \3\b)", "", text)
    text = re.sub(r"(?<=[a-z])\. In general\.$", " in general.", text)
    return re.sub(r"(o['’]clock(?: today)?)\. and then ", r"\1 and then ", text)


def words(text):
    return re.findall(r"\w+(?:['’]\w+)*", text.casefold().replace("’", "'"))


def quantities(text):
    return re.findall(r"[$€£¥+-]?\d+(?:[.,:/–-]\d+)*%?", text)


def preserves_words(source, proposal):
    # Only discount new list markers when they form one complete sequence.
    # Never discount numbers already present in the source.
    marks = list(re.finditer(r"(?m)^([0-9]{1,3})[.)] +", proposal))
    if len(marks) >= 2 and all(int(m[1]) == i for i, m in enumerate(marks, 1)):
        stripped = re.sub(r"(?m)^[0-9]{1,3}[.)] +", "", proposal)
        if words(source) == words(stripped):
            proposal = stripped
    return words(source) == words(proposal) and quantities(source) == quantities(proposal)


def candidate(method, text, ask, improve):
    base = repairs(ask("commands", text))
    if "\n" in base:
        return base, "explicit"
    fallback = base if method == "Apple" else improve(base)
    if method == "Rules":
        return fallback, "rules"
    blocks = fallback.split("\n\n")
    target = max(range(len(blocks)), key=lambda i: len(blocks[i].split()))
    if method == "Hybrid" and ("\n" in blocks[target] or len(blocks[target].split()) < 55):
        return fallback, "rules"
    result = ask("format", blocks[target])
    if not result:
        return fallback, "error"
    if not preserves_words(blocks[target], result):
        return fallback, "rejected"
    blocks[target] = result.strip()
    return "\n\n".join(blocks), "accepted"


def run(runner, rows, rounds, methods, output):
    rng = random.Random(17)
    with subprocess.Popen([runner], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                          text=True) as proc:
        def ask(mode, text):
            print(json.dumps(dict(mode=mode, text=text)), file=proc.stdin, flush=True)
            line = proc.stdout.readline()
            if not line:
                raise RuntimeError("Swift runner exited")
            return json.loads(line)

        if proc.stdout.readline().strip() != "ready":
            raise RuntimeError("System model unavailable")
        # Warm identical runtime machinery before the timed, interleaved passes.
        for method in methods:
            methods[method]("Our order arrived. Please check the box.", ask)
        for trial in range(rounds):
            jobs = [(row, method) for row in rows for method in methods]
            rng.shuffle(jobs)
            for row, method in jobs:
                start = perf_counter()
                result, route = methods[method](row["rawText"], ask)
                ms = (perf_counter() - start) * 1000
                print(json.dumps(dict(id=row["id"], trial=trial, method=method, route=route,
                                      ms=ms, text=result)), file=output, flush=True)
            print("Completed pass", trial + 1, flush=True)
        proc.stdin.close()
        if proc.wait():
            raise RuntimeError("Swift runner failed")


def main():
    from rules_v2 import improve
    parser = argparse.ArgumentParser()
    parser.add_argument("runner", type=Path)
    parser.add_argument("--out", type=Path, required=True, help="New private output file containing text")
    parser.add_argument("--rounds", type=int, default=3)
    parser.add_argument("--fidelity", action="store_true", help="Compare Rules with guarded cleanup")
    parser.add_argument("--vocabulary", type=Path, help="Optional private context vocabulary for --fidelity")
    args = parser.parse_args()
    methods = {m: (lambda text, ask, m=m: candidate(m, text, ask, improve))
               for m in ("Rules", "Apple", "Hybrid")}
    if args.fidelity:
        from fidelity import clean
        methods = {"Rules": methods["Rules"], "Clean": clean}
        if args.vocabulary:
            entries = json.loads(args.vocabulary.read_text())
            methods["Context"] = lambda text, ask: clean(text, ask, entries)
    elif args.vocabulary:
        parser.error("--vocabulary requires --fidelity")
    rows = json.load(sys.stdin)
    if not rows or args.rounds < 1 or len({r["id"] for r in rows}) != len(rows):
        parser.error("Provide unique input IDs and at least one pass")
    with os.fdopen(os.open(args.out, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w") as out:
        run(args.runner.resolve(), rows, args.rounds, methods, out)
    data = [json.loads(line) for line in args.out.read_text().splitlines()]
    for method in methods:
        ms = sorted(d["ms"] for d in data if d["method"] == method)
        print(method, "median and p95 ms", round(median(ms), 2), round(ms[math.ceil(.95*len(ms))-1], 2))


if __name__ == "__main__":
    main()
