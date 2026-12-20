"""Train on early TSI only, freeze the choices, then score a locked comparison."""
import argparse
from collections import Counter, defaultdict
import json
from pathlib import Path
import random
import statistics
import time

from data import normalized, reference, write
from decoder import (CONTEXT, PRIOR, CharacterModel, Search, TOKEN, evidence, fit, rank,
                     overlay, render, rolling)

EARLY = ("task1", "task2")
LATE = ("task3", "task4")


def read(name):
    return json.loads(Path(name+".json").read_text())


def position_labels(raw, target):
    # Only for training and ranking diagnostics. Restrict to unambiguous
    # token boundaries. All phrases still contribute to the final metrics.
    a = list(TOKEN.finditer(raw.lower()))
    b = list(TOKEN.finditer(target.lower()))
    if [(w.start(), w.end()) for w in a] != [(w.start(), w.end()) for w in b]:
        return {}
    return {w.start(): w.group() for w in b}


def labeled(rows, predictions):
    for r, spans in zip(rows, predictions, strict=True):
        labels = position_labels(r["raw"], r["target"])
        for i, j, features in spans:
            if i in labels:
                yield r["raw"][i:j], labels[i], features


def train(search, layouts, rows):
    training = [r for r in rows if r["task"] in EARLY and r["user"] <= "user12"]
    calibration = [r for r in rows if r["task"] in EARLY and r["user"] > "user12"]
    assert {r["user"] for r in training}.isdisjoint(r["user"] for r in calibration)

    def decode(items):
        for r in items:
            yield list(search.candidates(r["raw"], evidence(layouts["tsi"], r["raw"], r["points"])))

    weights = fit(labeled(training, decode(training)))
    # Choose a margin without inspecting test performance. Count all
    # changes to correct tokens, including changes that split a word.
    labels = list(labeled(calibration, decode(calibration)))
    scores = []
    for margin in (0., .5, 1., 1.5, 2., 3., 4., 5., 6., 8., 10.):
        fixed = harmed = wrong = 0
        for raw, goal, features in labels:
            ordered = rank(features, weights)
            winner = ordered[0][1]
            if len(ordered)>1 and ordered[0][0]-ordered[1][0] < margin:
                winner = raw
            if winner != raw:
                fixed += winner == goal
                harmed += raw == goal
                wrong += raw != goal and winner != goal
        scores.append((fixed-5*harmed-wrong, margin, fixed, harmed, wrong))
    selected = max(scores)
    print("fit/validation phrases", len(training), len(calibration), "calibration", scores)
    write("fit", dict(weights=weights, margin=selected[1], calibration=scores,
                      train=len(training), validation=len(calibration)))


def aligned_correct(target, actual):
    """Reference word positions matched by one deterministic minimum-edit alignment."""
    n, m = len(target), len(actual)
    d = [list(range(m+1))]
    for i, a in enumerate(target, 1):
        row = [i]
        for j, b in enumerate(actual, 1):
            row.append(min(row[-1]+1, d[-1][j]+1, d[-1][j-1]+(a!=b)))
        d.append(row)
    hits = set()
    i, j = n, m
    while i and j:
        if target[i-1] == actual[j-1]:
            hits.add(i-1)
            i, j = i-1, j-1
        elif d[i][j] == d[i-1][j-1]+1:
            i, j = i-1, j-1
        elif d[i][j] == d[i-1][j]+1:
            i -= 1
        else:
            j -= 1
    return hits, d[n][m]


def interval(pairs):
    # Paired, participant-clustered absolute character error rate delta (points).
    users = list(pairs.values())
    if len(users) < 2:
        return None
    rng = random.Random(333)
    samples = []
    for _ in range(2000):
        draw = rng.choices(users, k=len(users))
        samples.append(100 * sum(x for x, _ in draw)/sum(y for _, y in draw))
    samples.sort()
    return [round(samples[i], 3) for i in (49, 1949)]


def measure(rows, outputs):
    distances = reference("distance", [s for r, o in zip(rows, outputs, strict=True)
                                       for s in (r["target"], o)])
    counts = Counter()
    pairs = defaultdict(lambda: [0, 0])
    for r, o, (units, errors) in zip(rows, outputs, distances, strict=True):
        goal = normalized(r["target"]).split()
        intact, _ = aligned_correct(goal, normalized(r["raw"]).split())
        final, edits = aligned_correct(goal, normalized(o).split())
        previous, _ = aligned_correct(goal, normalized(r["baseline"]).split())
        counts.update(lost_vs_33=len(previous-final), gained_vs_33=len(final-previous),
                      exact=o.strip() == r["target"].strip(), changed=o != r["raw"],
                      units=units, errors=errors, words=len(goal), word_errors=edits,
                      intact=len(intact), broken=len(intact-final), repaired=len(final-intact),
                      clean=errors == 0, better=errors < r["errors"], worse=errors > r["errors"])
        pairs[r["user"]][0] += errors-r["errors"]
        pairs[r["user"]][1] += units
    return dict(counts, phrases=len(rows), delta_ci=interval(pairs), people=len(pairs),
                people_worse=sum(a>0 for a, _ in pairs.values()))


def compare(name, rows, search, layouts, config, characters, sym=None, bert=None):
    print(name, len(rows), "phrases", flush=True)
    result, predictions = {}, {}
    weights, margin = config["weights"], config["margin"]

    def report(mode, outputs, spans=None, scoring=None):
        met = measure(rows, outputs)
        if spans is not None:
            hits = Counter()
            for raw, goal, features in labeled(rows, spans):
                if raw != goal:
                    ranked = [w for _, w in rank(features, scoring)]
                    hits["misses"] += 1
                    for k in (1, 3, 8):
                        hits[f"top{k}"] += goal in ranked[:k]
                    hits["available"] += goal in ranked
            met.update(hits)
        result[mode] = met
        predictions[mode] = outputs
        print(mode, met["errors"], "broken", met["broken"], "restored", met["repaired"],
              "worse", met["worse"], met["delta_ci"], flush=True)

    report("raw", [r["raw"] for r in rows])
    report("build33", [r["baseline"] for r in rows])

    def propose(spatial=False, split=False, right=1, personal=False, neighbors=None):
        times = []
        predictions = []
        for r in rows:
            started = time.perf_counter_ns()
            raw = r["raw"]
            taps = None
            if spatial and "points" in r:
                board = layouts[r["user"] if personal else r["layout"]]
                taps = evidence(board, raw, r["points"])
            predictions.append(list(search.candidates(raw, taps, split, right, neighbors)))
            times.append((time.perf_counter_ns()-started)/1e6)
        return predictions, round(statistics.quantiles(times, n=20)[18], 3)

    def trial(mode, spans, scoring=CONTEXT, cutoff=1.5, protect=False):
        output = [render(r["raw"], s, scoring, cutoff, protect)
                  for r, s in zip(rows, spans, strict=True)]
        report(mode, output, spans, scoring)

    proposals, _ = propose()
    trial("frequency", proposals, PRIOR)
    trial("hard", proposals)
    if name in ("phone", "held"):
        letters, _ = propose(False, True)
        trial("hard-beam", letters)
        del letters
    proposals, _ = propose(True)
    trial("soft", proposals)
    if sym is not None:
        alternative, _ = propose(True, neighbors=sym)
        trial("symmetric", alternative)
        del alternative
    del proposals
    left, _ = propose(True, True, 0)
    trial("left", left)
    del left
    two, _ = propose(True, True, 2)
    trial("right2", two)
    del two
    spans, p95 = propose(True, True)
    trial("beam", spans)
    result["beam"]["search_ms_p95"] = p95
    trial("guarded", spans, CONTEXT, 1.5, True)
    trial("relaxed", spans, CONTEXT, margin)
    trial("weights-only", spans, weights)
    trial("learned", spans, weights, margin)
    trial("learned-safe", spans, weights, margin, True)
    trial("character", [list(characters.augment(s)) for s in spans], CONTEXT+(.2,))
    for delay in (0, 1, 2):
        joint, supplement, gated = [], [], []
        for r, s in zip(rows, spans, strict=True):
            changes = {}
            joint.append(rolling(search, r["raw"], s, delay, changes=changes))
            if delay == 1:
                args = r["raw"], r["baseline"], changes, search.vocab
                supplement.append(overlay(*args))
                gated.append(overlay(*args, require_touch=True) if "points" in r else r["baseline"])
        report("joint"+str(delay), joint)
        if delay == 1:
            report("supplement", supplement)
            report("gated", gated)
    report("merge", [rolling(search, r["raw"], s, merge=True)
                     for r, s in zip(rows, spans, strict=True)])
    if bert is not None:
        reranked = bert([r["raw"] for r in rows], spans)
        trial("tiny", reranked, CONTEXT+(0.35,))
        del reranked
    del spans
    if name == "held":
        personal, _ = propose(True, True, personal=True)
        trial("personal", personal)
        trial("personal-safe", personal, weights, margin, True)
    write(name+"-outputs", predictions)
    write(name+"-metrics", result)


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("stage", choices=["fit", "test"])
    parser.add_argument("--bert", action="store_true")
    parser.add_argument("--sym", action="store_true")
    args = parser.parse_args()
    rows, layouts = read("rows"), read("layouts")
    adjacent = read("neighbors")
    search = Search(read("vocabulary"), adjacent)
    if args.stage == "fit":
        train(search, layouts, rows)
        return
    config = read("fit")
    sym = read("sym") if args.sym else None
    if sym is not None and sym.keys() != adjacent.keys():
        raise ValueError("Mismatched lookup tables")
    bert = None
    if args.bert:
        from tiny import Masked
        bert = Masked()
    held = [r for r in rows if r["task"] in LATE]
    assert len(held) == 537
    cohorts = {"held": held}
    for key, size, layout in (("phone", 480, "nexus4"), ("stress", 940, "nexus4_normal")):
        cohorts[key] = [r for r in rows if r.get("layout") == layout and r["task"] == "test"]
        assert len(cohorts[key]) == size
    for tag in ("mail", "york", "deck", "challenge", "edges", "double", "joined", "extra-space"):
        cohorts[tag] = [r for r in rows if r["user"] == tag]
    seen = {normalized(r["target"]) for r in rows if r["task"] in EARLY}
    characters = CharacterModel(search.vocab)
    for name, group in cohorts.items():
        overlap = sum(normalized(r["target"]) in seen for r in group)
        if name in ("phone", "stress") and overlap:
            raise ValueError("TSI overlap with phone tests")
        print("prompt overlap with training/validation", overlap)
        compare(name, group, search, layouts, config, characters, sym, bert)


if __name__ == "__main__":
    main()
