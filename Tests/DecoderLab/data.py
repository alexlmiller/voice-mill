"""Build offline inputs. Caller runs inside the scratch decoder-33 directory after reference.sh."""
import argparse
import csv
import hashlib
import io
import json
from pathlib import Path
import random
import re
import subprocess
import sys
import zipfile
from collections import defaultdict

sys.path.insert(0, str(Path("Tests").resolve()))
import touch_replay as tsi

DATA = Path("data")
DIGESTS = {
    "mail.txt": "95ac1ffbdaf6bf205891ad88e3c7b5933fc025d3f4827911883697ec0e8e84e2",
    "york.txt": "7e6e3f230a5b7930ed9446bbd07b90ff0877e93ca04db3215cf2e8fc5d2a7f14",
    "iui.zip": "286468f58cc2d91acda2955035db15ec06eb309ae40dce1af16ebdb24e7fa821",
}


def reference(command, strings=()):
    return json.loads(subprocess.check_output(
        ["./reference", command], input=json.dumps(strings).encode()))


def write(name, data):
    Path(name + ".json").write_text(json.dumps(data, separators=(",", ":")))


def verify(name):
    if hashlib.sha256((DATA/name).read_bytes()).hexdigest() != DIGESTS[name]:
        raise ValueError(f"Unexpected {name}")


def google():
    # Anchor the hard decisions and sample selection to the release importer.
    tsi.main(DATA, Path("tsi.json"))
    expected = json.loads(Path("tsi.json").read_text())
    keys = list(json.loads((DATA/"keyboard_data.json").read_text())["keys_info"].values())
    with (DATA/"prompt_data.csv").open(newline="") as f:
        prompts = {tsi.trial(r): r["prompt"].lower() for r in csv.DictReader(f)
                   if r["prompt_type"] == "phrase"}
    first = {key: {} for key in prompts}
    with (DATA/"touch_data.csv").open(newline="") as f:
        for r in csv.DictReader(f):
            key = tsi.trial(r)
            if key not in first:
                continue
            i, t = int(r["ref_char_index_in_prompt"]), int(r["timestamp_ms"])
            if i in first[key] and first[key][i][0] <= t:
                continue
            x, y = float(r["first_frame_touch_x"]), float(r["first_frame_touch_y"])
            first[key][i] = t, r["ref_char"].replace("SPACE", " "), tsi.landed(keys, x, y), x, y
    rows = []
    calibration = defaultdict(list)
    for key, taps in first.items():
        target = prompts[key]
        if set(taps) != set(range(len(target))) or any(taps[i][1] != c for i, c in enumerate(target)):
            continue
        ordered = sorted(taps.values(), key=lambda a: a[0])
        user, task, _ = key
        sample = dict(user=user, raw="".join(t[2] for t in ordered), target=target)
        if sample != expected[len(rows)]:
            raise ValueError("TSI baseline mismatch")
        if task in ("task1", "task2"):
            calibration[user].extend(ordered)
        rows.append(dict(sample, layout="tsi", task=task, points=[t[3:] for t in ordered]))
    assert len(rows) == len(expected)
    layouts = {"tsi": keys}
    for user, taps in calibration.items():
        layouts[user] = tsi.personalized(keys, taps)
    return rows, layouts


def sentences(archive):
    # The expanded JSON is over 400 MB. Only keep one partial record between reads.
    decoder = json.JSONDecoder()
    with io.TextIOWrapper(archive.open("noisy_typing/json/noisy_typing.json")) as f:
        left = ""
        while True:
            more = f.read(1024 * 1024)
            left += more
            i = 0
            while i < len(left):
                start = left.find("{", i)
                if start < 0:
                    break
                try:
                    obj, i = decoder.raw_decode(left, start)
                except json.JSONDecodeError:
                    break
                yield obj
            left = left[i:]
            if not more:
                assert left.strip() == "]"
                return


def phone(layouts, confirm=False):
    eligible = ({("vt_pilot1", None), ("eyesfree_exp1", "sighted")} if confirm else
                {("vt_exp2", "space"), ("vt_exp3", "normal")})
    verify("iui.zip")
    with zipfile.ZipFile(DATA/"iui.zip") as z:
        for board in json.loads(z.read("noisy_typing/json/keyboards.json")):
            if board["keyboard"] not in ("nexus4", "nexus4_normal", "iphone4"):
                continue
            layouts[board["keyboard"]] = [
                dict(text_literal=k["character"].replace("<sp>", " "),
                     key_center_x=k["x_center"], key_center_y=k["y_center"],
                     key_width=k["width"], key_height=k["height"])
                for k in board["keys"] if k["character"] != "<b>"]
        for d in sentences(z):
            # Exclude word-aligned variants. Only the test split contributes scores.
            if d["device"] != "phone" or d["set"] not in ("dev", "test"):
                continue
            if confirm and d["set"] != "test":
                continue
            if (d["experiment"], d.get("condition")) not in eligible:
                continue
            taps = [t for c in d["chunks"] if not c["deleted"] for t in c["taps"]]
            if not taps or any(t["locked"] or not t["input"] for t in taps):
                continue
            xy = [(t["input"][0]["x"], t["input"][0]["y"]) for t in taps]
            keys = layouts[d["keyboard"]]
            yield dict(user=f'{d["experiment"]}-{d["participant"]}', layout=d["keyboard"],
                       task=d["set"], raw="".join(tsi.landed(keys, *p) for p in xy),
                       points=xy, target=d["ref"].lower())


def normalized(s):
    return " ".join(re.findall("[a-z]+", s.lower()))


def controls(vocabulary):
    # Added after the first evaluation. Deliberate abbreviations, rare words
    # and lookalikes in identical slots. Never used for ranking or fitting.
    short = """id ok hr os cc tv jr mfa gtg asl brb tbh ty thx lol imo omg lmk ngl til
               tba gps nfl api fyi tldr btw www sms vpn cli usd eur wifi pdf eta ooo
               asap afk cfo tbd rn dm sf ny la ad hd io uk uo yoy es en ut pa ky ca
               dj dx jt ij jk qt qr txt jpg png cdn url git cpu gpu win mac ipad app
               chat dev repo sync wip gif zip html xml json http sql ssh tty""".split()
    rng = random.Random(33)
    rare = rng.sample(sorted(w for w, f in vocabulary.items() if 2 <= len(w) <= 5
                             and 0 < f < 60), len(short))
    for word in short + rare:
        for context in ("send me {} today", "i had {} on", "i was {} by three",
                        "call {} here", "go to {} now", "we can {} the"):
            yield context.format(word)


def synthetic(emails):
    # Exactly one deterministic perturbation per eligible email. The left
    # and right words are available to the decoder, never the original token.
    rng = random.Random(33)
    from context_probe import GRID
    from math import dist
    for email in emails:
        words = re.findall("[a-z]+", email)
        sites = [i for i in range(1, len(words)-1) if 4 <= len(words[i]) <= 9]
        if not sites:
            continue
        i = rng.choice(sites)
        base = words[i]
        old = words[max(0,i-2):i]+[base]+words[i+1:i+3]
        left = min(i,2)
        for mode in ("double", "joined", "extra-space"):
            altered = old.copy()
            if mode == "double":
                chars = list(base)
                for k in rng.sample(range(len(base)), 2):
                    chars[k] = rng.choice([c for c, point in GRID.items()
                                           if 0 < dist(point, GRID[chars[k]]) < 1.25])
                altered[left] = "".join(chars)
            elif mode == "joined":
                altered[left:left+2] = [base+altered[left+1]]
            else:
                cut = rng.randrange(1, len(base))
                altered[left] = base[:cut]+" "+base[cut:]
            yield dict(user=mode, raw=" ".join(altered), target=" ".join(old), task="synthetic")


def touched_controls(texts, keys):
    # Sensitivity check. Simulate variation *inside* each correct key.
    # Never relabel a neighboring touch as correct, even at boundaries.
    rng = random.Random(3301)
    board = {k["text_literal"].lower(): k for k in keys}
    for text in texts:
        points = []
        for c in text:
            k = board[c]
            x = k["key_center_x"] + rng.uniform(-.49, .49)*k["key_width"]
            y = k["key_center_y"] + rng.uniform(-.49, .49)*k["key_height"]
            assert tsi.landed(keys, x, y) == c
            points.append((x, y))
        yield dict(user="edges", layout="nexus4", raw=text, target=text,
                   task="synthetic", points=points)


def baseline(rows):
    output = reference("replay", [r["raw"] for r in rows])
    distances = reference("distance", [s for r, o in zip(rows, output, strict=True)
                                       for s in (r["target"], o)])
    for r, o, (units, errors) in zip(rows, output, distances, strict=True):
        r.update(baseline=o, units=units, errors=errors)


def prepare(sym=False):
    rows, layouts = google()
    for label in ("mail", "york"):
        verify(label + ".txt")
        text = (DATA/(label + ".txt")).read_text(encoding="latin1").splitlines()
        for line in text:
            target = line.split("\t")[-1].strip().lower()
            rows.append(dict(user=label, raw=target, target=target, task="clean"))
    deck = reference("deck")
    assert len(deck) == 212
    rows.extend(dict(user="deck", raw=t, target=t, task="clean") for t in deck)
    rows.extend(phone(layouts))
    vocabulary = reference("dictionary")
    texts = list(controls(vocabulary))
    rows.extend(dict(user="challenge", task="clean", raw=s, target=s) for s in texts)
    rows.extend(touched_controls(texts, layouts["nexus4"]))
    rows.extend(synthetic([r["target"] for r in rows if r["user"] == "mail"]))
    write("layouts", layouts)
    write("vocabulary", vocabulary)
    baseline(rows)
    assert sum(r["units"] for r in rows[:1043]) == 29063
    assert sum(r["errors"] for r in rows[:1043]) == 1400
    write("rows", rows)
    queries = sorted({w for r in rows for w in re.findall("[a-z]+", r["raw"].lower())
                      if len(w) <= 18})
    write("neighbors", dict(zip(queries, reference("neighbors", queries), strict=True)))
    if sym:
        write("sym", dict(zip(queries, json.loads(subprocess.check_output(
            ["./symmetric"], input=json.dumps(queries).encode())), strict=True)))
    keys = {normalized(r["target"]) for r in rows if r["task"] == "clean"}
    for task in sorted({r["task"] for r in rows}):
        group = [r for r in rows if r["task"] == task]
        print(task, len(group), "users", len({r["user"] for r in group}),
              "baseline errors", sum(r["errors"] for r in group),
              "overlap with controls", sum(normalized(r["target"]) in keys for r in group))


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--sym", action="store_true")
    prepare(**vars(parser.parse_args()))
