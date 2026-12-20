"""Create reproducible spelling stress cases from touch and email control prompts."""
import argparse
import json
import re
import subprocess
from collections import Counter
from itertools import combinations
from pathlib import Path

ROWS = [("qwertyuiop", 0), ("asdfghjkl", .5), ("zxcvbnm", 1.5)]
KEYS = {c: (x + shift, y) for y, (row, shift) in enumerate(ROWS) for x, c in enumerate(row)}
NEAR = {
    c: sorted(k for k, (u, v) in KEYS.items()
              if k != c and (x - u) ** 2 + (y - v) ** 2 < 1.25 ** 2)
    for c, (x, y) in KEYS.items()
}


def slips(word, index):
    # One deterministic substitution per position, independent of the decoder.
    for j, key in enumerate(word):
        choices = NEAR[key]
        yield j, word[:j] + choices[(index + j) % len(choices)] + word[j + 1:]


def trials(sentence):
    words = sentence.split()
    for i in range(1, len(words)):
        word = words[i].strip(".,?!")
        if not re.fullmatch("[a-z]{2,12}", word) or not words[i - 1].isalpha():
            continue
        prefix = words[i - 1] + " "

        def case(group, raw, goal):
            return dict(user=group, raw=prefix + raw, target=prefix + goal)

        if i + 1 < len(words) and word == words[i]:
            other = words[i + 1].strip(".,?!")
            pair = word + other
            if re.fullmatch("[a-z]{2,9}", other) and 5 <= len(pair) <= 12:
                goal = word + " " + other
                yield case("gap", pair, goal)
                for _, raw in slips(pair, i):
                    yield case("gapSlip", raw, goal)

        for j, raw in slips(word, i):
            yield case("slip", raw, word)
            k = (j + 2) % 4
            if len(word) == 5 and j not in (k, k + 1) and word[k] != word[k + 1]:
                swapped = raw[:k] + raw[k:k + 2][::-1] + raw[k + 2:]
                yield case("swapPlusSlip", swapped, word)


def shifts(sentence):
    # Include both directions, plus competing cases where deleting a stray
    # letter really is correct. Use every eligible position in the source.
    left = {c: k for row, _ in ROWS for k, c in zip(row, row[1:])}
    right = {k: c for c, k in left.items()}
    for word in re.findall(r"\b[a-z]{5,12}\b", sentence):
        for shift in [left, right]:
            positions = [i for i, c in enumerate(word) if c in shift]
            for i in positions:
                yield dict(user="extra", raw=word[:i] + shift[word[i]] + word[i:], target=word)
            if len(word) < 6:
                continue
            for n in [2, 3]:
                for indices in combinations(positions, n):
                    raw = list(word)
                    for i in indices:
                        raw[i] = shift[word[i]]
                    yield dict(user=f"shift{n}", raw="".join(raw), target=word)


def boundaries(sentence):
    # A B/N between two words can replace Space. Inside an intact word it
    # may instead be a stray tap or a slip. Give both cases the same context.
    words = sentence.split()
    for i, token in enumerate(words):
        word = token.rstrip(".,?!")
        if not re.fullmatch("[a-z]{2,18}", word):
            continue
        prior = words[i - 1] + " " if i else ""

        def case(group, raw, goal):
            return dict(user=group, raw=prior + raw, target=prior + goal)

        for key in "bn":
            if word == token and i + 1 < len(words):
                other = words[i + 1].rstrip(".,?!")
                if re.fullmatch("[a-z]{2,18}", other):
                    yield case("space", word + key + other, word + " " + other)
            for j in range(1, len(word)):
                yield case("extra", word[:j] + key + word[j:], word)
                if key in NEAR[word[j]]:
                    yield case("slip", word[:j] + key + word[j + 1:], word)


def joins(sentence):
    # Combine one neighboring substitution with a missed or misplaced
    # space. Also corrupt single words so that false splits are visible.
    words = sentence.split()
    for i, token in enumerate(words):
        word = token.rstrip(".,?!")
        if not re.fullmatch("[a-z]{2,12}", word):
            continue
        prefix = words[i - 1] + " " if i else ""

        def case(group, raw, goal):
            return dict(user=group, raw=prefix + raw, target=prefix + goal)

        if len(word) >= 5:
            for j, raw in slips(word, i):
                yield case("single", raw, word)
                if j:
                    for key in "bn":
                        yield case("insert", raw[:j] + key + raw[j:], word)
        if i + 1 == len(words) or word != token:
            continue
        other = words[i + 1].rstrip(".,?!")
        if not re.fullmatch("[a-z]{2,10}", other) or len(word + other) > 12:
            continue
        for j, raw in slips(word + other, i):
            for key in ("", "b", "n"):
                group = ("gap" if not key else "space") + ("Left" if j < len(word) else "Right")
                yield case(group, raw[:len(word)] + key + raw[len(word):], word + " " + other)


def short(sentence):
    # Include competing explanations for the same keystrokes. A fourth
    # letter can be a slip in a four-letter word or a genuine extra tap.
    left = {c: k for row, _ in ROWS for k, c in zip(row, row[1:])}
    right = {k: c for c, k in left.items()}
    words = sentence.split()
    for i, token in enumerate(words):
        word = token.rstrip(".,?!")
        if not re.fullmatch("[a-z]{2,4}", word):
            continue
        prefix = " ".join(words[max(0, i-2):i])
        if prefix:
            prefix += " "

        def case(group, raw, goal=word):
            return dict(user=group, raw=prefix + raw, target=prefix + goal)

        yield case("clean", word)
        for j, c in enumerate(word):
            for key in NEAR[c]:
                yield case("neighbor", word[:j] + key + word[j+1:])
                if len(word) == 3:
                    yield case("extra", word[:j] + key + word[j:])
                    yield case("extra", word[:j+1] + key + word[j+1:])
        if len(word) == 3:
            for j in range(1, 4):
                for key in KEYS:
                    if key not in NEAR[word[j-1]] and (j == 3 or key not in NEAR[word[j]]):
                        yield case("stray", word[:j] + key + word[j:], word)
            for shift in [left, right]:
                if all(c in shift for c in word[:2]):
                    yield case("shift", shift[word[0]] + shift[word[1]] + word[2])
        if word == token and i+1 < len(words):
            other = words[i+1].rstrip(".,?!")
            if re.fullmatch("[a-z]{2,3}", other) and len(word + other) <= 5:
                yield case("gap", word + other, word + " " + other)


def paired(sentence):
    # Keep the first key intact. Include single edits and genuine extra
    # keys as competing explanations for two displaced letters.
    words = sentence.split()
    for i, token in enumerate(words):
        word = token.rstrip(".,?!")
        if not i or not re.fullmatch("[a-z]{3,4}", word) or not words[i - 1].isalpha():
            continue
        prefix = words[i - 1] + " "

        def case(group, raw):
            return dict(user=group, raw=prefix + raw, target=prefix + word)

        yield case("clean", word)
        for j in range(1, len(word)):
            yield case("missing", word[:j] + word[j+1:])
            for key in NEAR[word[j]]:
                yield case("extra", word[:j] + key + word[j:])
                slip = word[:j] + key + word[j+1:]
                yield case("single", slip)
                for k in range(j+1, len(word)):
                    for other in NEAR[word[k]]:
                        yield case("double", slip[:k] + other + slip[k+1:])


def spatial(sentence):
    # Sample each group of up to three positions, varying the neighbors without
    # consulting the decoder. Also test fewer slips and correct input.
    words = sentence.split()
    for i, token in enumerate(words):
        word = token.rstrip(".,?!")
        if not re.fullmatch("[a-z]{6,12}", word):
            continue
        prefix = words[i - 1] + " " if i and words[i - 1].isalpha() else ""

        def case(group, raw):
            return dict(user=group, raw=prefix + raw, target=prefix + word)

        yield case("clean", word)
        for n in range(1, 4):
            for sample, positions in enumerate(combinations(range(len(word)), n)):
                trial = list(word)
                for k, j in enumerate(positions):
                    keys = NEAR[word[j]]
                    trial[j] = keys[(i + j + k + sample) % len(keys)]
                yield case(f"near{n}", "".join(trial))


VARIANTS = {"shifts": shifts, "boundaries": boundaries, "joins": joins, "short": short,
            "paired": paired, "spatial": spatial}


def evaluate(name, variant):
    root = Path(".build")
    sentences = {row["target"] for row in json.loads((root / f"{name}.json").read_text())}
    # TouchReplay groups by user and preserves the order within each group.
    if variant:
        generate = VARIANTS[variant]
        cases = {(r["user"], r["raw"], r["target"]) for s in sentences for r in generate(s)}
        rows = [dict(user=u, raw=r, target=t) for u, r, t in sorted(cases)]
        name += "-" + variant
    else:
        rows = sorted((r for s in sorted(sentences) for r in trials(s)), key=lambda r: r["user"])
    src, dest = root / f"{name}-stress.json", root / f"{name}-result.json"
    src.write_text(json.dumps(rows))
    subprocess.run([root / "touch", src, dest], check=True)
    results = json.loads(dest.read_text())
    if not rows or len(results) != len(rows):
        raise ValueError("Missing stress cases or incomplete replay")
    counts = Counter()
    for trial, result in zip(rows, results):
        if (trial["target"], trial["user"]) != (result["target"], result["user"]):
            raise ValueError("Replay order changed")
        if result["raw"] == trial["target"]:
            counts["restored"] += 1
        elif result["raw"] == trial["raw"]:
            counts["unchanged"] += 1
        else:
            counts["wrong"] += 1
    print(name, len(sentences), "prompts", len(rows), "cases", dict(counts), flush=True)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    variants = parser.add_mutually_exclusive_group()
    for name in VARIANTS:
        variants.add_argument("--" + name, action="store_const", dest="variant", const=name)
    args = parser.parse_args()
    for dataset in ("tsi", "mail"):
        evaluate(dataset, args.variant)
