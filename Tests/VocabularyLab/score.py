"""Score a fixed synthetic panel. No training or access to personal dictionaries."""
import argparse
from collections import Counter
import json
from pathlib import Path
import re


def words(text):
    return re.findall(r"\w+(?:'\w+)*", text.replace("’", "'"))


def distance(left, right):
    row = list(range(len(right) + 1))
    for i, a in enumerate(left, 1):
        previous, row = row, [i]
        for j, b in enumerate(right, 1):
            row.append(min(previous[j] + 1, row[-1] + 1, previous[j - 1] + (a != b)))
    return row[-1]


def case_pass(names):
    """Change only known lowercase forms. Skip identifiers, links and quoted text."""
    forms = {name.lower(): name for name in names if name}
    pattern = re.compile(r"(?<![\w'’.-])(?:" + "|".join(map(re.escape, sorted(forms, key=len, reverse=True)))
                         + r")(?![\w'’-]|\.\w)")

    def apply(text):
        if not forms or re.search(r'["“”@/\\_=<>#‘]|(?<!\w)[’\x27]|\x60', text):
            return text
        return pattern.sub(lambda m: forms[m[0]], text)
    return apply


def contains(seq, part):
    return any(seq[i:i + len(part)] == part for i in range(len(seq) - len(part) + 1))


def measure(sample, raw, apply):
    reference = words(sample["text"])
    before = words(raw)
    after = words(apply(raw))
    assert [w.lower() for w in before] == [w.lower() for w in after]
    normalized = distance([w.lower() for w in reference], [w.lower() for w in before])
    old, new = distance(reference, before), distance(reference, after)
    counts = Counter(clips=1, words=len(reference), lexical=normalized, edits=old, proposed=new,
                     clean=int(old == 0), improved=int(new < old), harmed=int(new > old),
                     changed=int(before != after), terms=len(sample["terms"]))
    for term in sample["terms"]:
        target = words(term)
        if not target or not contains(reference, target):
            raise ValueError(f"Invalid term in {sample['id']}")
        counts["exact"] += contains(before, target)
        counts["case_pass"] += contains(after, target)
        counts["folded"] += contains([w.lower() for w in before], [w.lower() for w in target])
    return counts


def summarize(samples, transcripts, apply):
    totals = {}
    for case, text in zip(samples, transcripts, strict=True):
        if not isinstance(text, str):
            raise ValueError("Expected one decoded string per clip")
        counts = measure(case, text, apply)
        for group in ("all", case["category"]):
            totals.setdefault((case["split"], group), Counter()).update(counts)
    return totals


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("transcripts", type=Path, nargs="+")
    parser.add_argument("--names", type=Path, default=Path(__file__).with_name("case.txt"))
    args = parser.parse_args()
    apply = case_pass(args.names.read_text().splitlines())
    samples = json.loads((args.folder / "samples.json").read_text())
    if not samples:
        parser.error("Empty panel")
    for file in args.transcripts:
        totals = summarize(samples, map(json.loads, file.read_text().splitlines()), apply)
        for (split, group), counts in sorted(totals.items()):
            print(json.dumps(dict(engine=file.stem, split=split, group=group, **counts)))


if __name__ == "__main__":
    main()
