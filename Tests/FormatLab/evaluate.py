"""Run each method in a fresh process. Only aggregate scores leave the scratch directory."""
import argparse
import csv
from collections import Counter, defaultdict
from difflib import SequenceMatcher
import json
import math
import resource
import subprocess
import sys
import time

from data import clean, rows, panel, ROOT
from formatters import (Edge, FullStop, Segment, balanced, boundary, context, eligible, parse,
                        breaks_only, numbered, render, validate, vote, with_cues)

LOCAL = ["build37", "context", "balanced"]
MODELS = ["edge", "fullstop", "sat", "pair", "unanimous", "pair-balanced", "pair-sat",
          "edge-join", "edge-strict", "edge-guard", "pair-guard",
          "edge-supported", "edge-cue", "pair-supported"]
APPLE = ["apple", "apple-breaks", "apple-index", "apple-hybrid"]
JOIN = {"edge-join", "edge-strict", "edge-supported", "edge-cue"}
GUARDED = JOIN | {"edge-guard", "pair-guard", "pair-supported"}
sys.path.insert(0, str(ROOT / "source/Tests"))


def setup(method):
    models = ROOT / "models"
    if method == "context" or method in GUARDED:
        from context_probe import Model
        ctx = Model(ROOT / "source/Keyboard/English/context_model.bin")
    if method == "apple-hybrid":
        repair = setup("edge-cue")
        paragraphs = setup("apple-breaks")
        def combine(text):
            out, status, _ = repair(text)
            if status != "ok" or len(text.split()) < 40:
                return out, status, 0
            proposed, state, ms = paragraphs(text)
            # Keep the original if the combined proposal is unavailable or invalid.
            if state != "ok":
                return text, state, ms
            return breaks_only(out, parse(proposed)[2]), "ok", ms
        return combine
    if method in APPLE:
        source = "index.jsonl" if method == "apple-index" else "apple.jsonl"
        replies = {k: (r, ms) for k, r, ms in
                   map(json.loads, (ROOT / source).read_text().splitlines())}
    if method in MODELS:
        engines = {"edge": [Edge], "edge-guard": [Edge], "fullstop": [FullStop],
                   "sat": [Segment], "unanimous": [Edge, FullStop, Segment],
                   "pair-sat": [Edge, FullStop, Segment]}
        engines.update({name: [Edge] for name in JOIN})
        loaded = [cls(models) for cls in engines.get(method, [Edge, FullStop])]

    def predict(text):
        if method == "build37":
            return text, "base", 0
        if not eligible(text):
            return text, "bypass", 0
        if method in APPLE:
            if method == "apple-index":
                _, choices = numbered(text)
                if not choices:
                    return text, "bypass", 0
                proposed, ms = replies[text]
                if not proposed:
                    return text, "failed", ms
                key = proposed.strip()
                if key == "0":
                    return text, "ok", ms
                if key not in choices:
                    return text, "rejected", ms
                return breaks_only(text, {choices[key]}), "ok", ms
            proposed, ms = replies[text]
            candidate, status = validate(text, proposed)
            if method == "apple-breaks":
                candidate = breaks_only(text, parse(candidate)[2])
            return candidate, status, ms
        tokens, original, _ = parse(text)
        words = [w.lower() for w in tokens]
        if method == "context":
            marks = context(words, original, ctx)
        elif method == "balanced":
            marks = original
        else:
            opinions = [model(words) for model in (loaded[:2] if method == "pair-sat" else loaded)]
            if None in opinions:
                return text, "rejected", 0
            assert all(len(v) == len(words) for v in opinions)
            if method in GUARDED:
                opinions.append(context(words, original, ctx, 100 if method == "edge-strict" else 10,
                                        require_phrase=method in {"edge-supported", "edge-cue", "pair-supported"}))
            if len(opinions) > 1:
                marks = vote(original, opinions)
                if method in JOIN:
                    marks = [new if old == "." else old for old,new in zip(original, marks)]
                if method == "edge-cue":
                    marks = with_cues(tokens, original, marks, opinions[0])
            else:
                marks = opinions[0]
                # Preserve explicit emphasis, question marks and the final mark.
                for i, m in enumerate(original):
                    if m in ("!", "?") or i == len(original)-1:
                        marks[i] = m
                    elif method == "sat" and not marks[i] and m == ",":
                        marks[i] = ","
        paras = set()
        if method in ("balanced", "pair-balanced"):
            paras = balanced(marks)
        if method == "pair-sat":
            paras = loaded[-1].paragraph(render(text, marks))
        return *validate(text, render(text, marks, paras)), 0
    return predict


def matches(actual, target):
    """Only score a gap if both words are aligned and consecutive on both sides."""
    w, _, _ = parse(actual)
    t, _, _ = parse(target)
    blocks = SequenceMatcher(None, [a.lower() for a in w], [b.lower() for b in t],
                             autojunk=False).get_matching_blocks()
    return [(i+k, j+k) for i, j, n in blocks for k in range(n-1)]


def score(row, output):
    text, target = row["cleaned"], row["target"]
    source, before, _ = parse(text)
    words, after, paras = parse(output)
    goal, marks, ends = parse(target)
    if [w.lower() for w in source] != [w.lower() for w in words]:
        raise ValueError("Unapproved word change")
    counts = Counter(n=1, changed=int(output != text), exact=int(output == target),
                     damaged=int(text == target and text != output),
                     pristine=int(text == target), gaps=len(goal)-1)
    aligned = matches(text, target)
    pause = len(row.get("left", "").split()) - 1
    for i, j in aligned:
        counts["aligned"] += 1
        expected, old, new = boundary(marks[j]), boundary(before[i]), boundary(after[i])
        counts["fixed"] += old != expected and new == expected
        counts["broken"] += old == expected and new != expected
        counts["mark_error"] += after[i] != marks[j]
        counts["case_error"] += words[i+1] != goal[j+1]
        counts["case_damage"] += source[i+1] == goal[j+1] and words[i+1] != goal[j+1]
        if j == pause:
            counts["pause_seen"] += 1
            counts["pause_stop"] += new
        for prefix, proposed, gold in [("s", new, expected), ("p", i in paras, j in ends)]:
            counts[prefix + "_tp"] += proposed and gold
            counts[prefix + "_fp"] += proposed and not gold
            counts[prefix + "_fn"] += gold and not proposed
    return counts


def run(method, corpus, directory):
    init = time.perf_counter()
    predict = setup(method)
    load_ms = (time.perf_counter()-init)*1000
    with (directory / (method + ".jsonl")).open("w") as handle:
        for row in corpus:
            if method in APPLE and not panel(row):
                continue
            start = time.perf_counter()
            chosen, status, model_ms = predict(row["cleaned"])
            ms = (time.perf_counter()-start)*1000 + model_ms
            if method == "build37":
                ms = row["ms"]
            item = dict(row, output=chosen, status=status, elapsed=ms)
            print(json.dumps(item), file=handle)
    peak = resource.getrusage(resource.RUSAGE_SELF).ru_maxrss / 1024**2
    (directory / (method + ".cost")).write_text(json.dumps([load_ms, peak]))


FIELDS = ("n pristine exact changed damaged gaps aligned fixed broken s_tp s_fp s_fn mark_error "
          "case_error case_damage p_tp p_fp p_fn pause_seen pause_stop bypass failed rejected").split()


def pctl(values, q):
    if not values:
        return ""
    return round(sorted(values)[math.ceil(len(values)*q)-1], 3)


def summarize(methods, directory):
    output = []
    panel_ids = None
    for method in methods:
        counts, times, ids = defaultdict(Counter), defaultdict(list), set()
        load_ms, peak = json.loads((directory / (method + ".cost")).read_text())
        raw = (directory / (method + ".jsonl")).read_text().splitlines()
        for line in raw:
            row = json.loads(line)
            group = row["group"]
            if row["status"] in {"bypass", "rejected", "failed"}:
                assert row["output"] == row["cleaned"], (method, group, row["i"])
            sample = score(row, row["output"])
            sample[row["status"]] += 1
            groups = [group]
            if panel(row):
                ids.add((group, row["i"]))
                groups.append("panel")
            if group in ("lead0", "lead1500"):
                groups.append("long")
            if group in ("pause100", "pause1200", "lead0", "lead1500"):
                groups.append("audio")
            if group in ("pause100", "pause1200"):
                groups.append("speech")
            if group in ("extra", "missing", "mixed"):
                groups.append("corrupt")
            if method in APPLE and group in ("clean", "extra", "missing"):
                groups.remove(group)
            if method in APPLE and "corrupt" in groups:
                groups.remove("corrupt")
            for key in groups:
                counts[key].update(sample)
                if row["status"] != "bypass":
                    times[key].append(row["elapsed"])
        if panel_ids is None:
            panel_ids = ids
        assert panel_ids == ids
        for key, c in sorted(counts.items()):
            output.append(dict(method=method, group=key, **{k:c[k] for k in FIELDS},
                               timed=len(times[key]), p50_ms=pctl(times[key],.5),
                               p95_ms=pctl(times[key],.95),
                               init_ms=round(load_ms,1) if method not in APPLE else "",
                               process_mib=round(peak,1) if method not in APPLE else ""))
    with (directory / "scores.csv").open("w") as f:
        writer = csv.DictWriter(f, fieldnames=output[0].keys(), lineterminator="\n")
        writer.writeheader()
        writer.writerows(output)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--all", action="store_true")
    parser.add_argument("--method", choices=LOCAL + MODELS + APPLE)
    parser.add_argument("--audio", action="store_true")
    parser.add_argument("--apple", action="store_true")
    args = parser.parse_args()
    folder = ROOT / ("full" if args.all else "local")
    folder.mkdir(exist_ok=True)
    data = folder / "cases.json"
    if args.method:
        run(args.method, json.loads(data.read_text()), folder)
    else:
        if args.apple and not (args.audio and args.all):
            parser.error("Apple comparisons require the full panel")
        corpus = list(rows(args.audio))
        clean(corpus)
        data.write_text(json.dumps(corpus))
        methods = LOCAL + (MODELS if args.all else []) + (APPLE if args.apple else [])
        for method in methods:
            print("Evaluating", method, flush=True)
            subprocess.run([sys.executable, "-B", __file__, "--method", method]
                           + (["--all"] if args.all else []), check=True)
        summarize(methods, folder)
        print(folder / "scores.csv")
