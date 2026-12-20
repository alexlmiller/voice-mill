"""Convert a pinned local Google TapTyping checkout to first-attempt key strings.

Source and CC BY 4.0 attribution in README. No downloads or phone data.
"""
import csv
import hashlib
import json
import sys
from collections import defaultdict
from pathlib import Path

HASHES = {
    "keyboard_data.json": "642e95984ed8b04f5bb7c56bb6237c6654034c5ff0c15aef55a127c93530213d",
    "prompt_data.csv": "c0992922ff3f85440c7f3eaf2537d82df75202a9882d20757e49859ae5d13ba6",
    "touch_data.csv": "f6aaa9c79596a5d61c5d2429d722db30013fd92d333d28863adc77e54ef4d8a3",
}


def trial(row):
    return row["participant_id"], row["task_id"], row["trial_id"]


def landed(keys, x, y):
    # Distance to each key's rectangle, so a wide spacebar isn't penalized.
    def distance(key):
        dx, dy = abs(x - key["key_center_x"]), abs(y - key["key_center_y"])
        return (max(0, dx - key["key_width"] / 2) ** 2
                + max(0, dy - key["key_height"] / 2) ** 2, dx * dx + dy * dy)

    return min(keys, key=distance)["text_literal"].lower()


def personalized(keys, samples):
    # Six letter regions plus space and period. Shrink sparse regions toward
    # the default centers with 30 neutral taps. Only for this 1440px keyboard.
    def group(key):
        if not key["text_literal"].isalpha():
            return key["text_literal"]
        return key["key_center_y"], key["key_center_x"] < 720

    by_label = {key["text_literal"].lower(): key for key in keys}
    stats = defaultdict(lambda: [0, 0, 30])
    for _, label, _, x, y in samples:
        key = by_label[label]
        dx, dy = x - key["key_center_x"], y - key["key_center_y"]
        if abs(dx) > .65 * key["key_width"] or abs(dy) > .65 * key["key_height"]:
            continue
        acc = stats[group(key)]
        acc[0] += dx if label != " " else 0
        acc[1] += dy
        acc[2] += 1
    result = []
    for key in keys:
        dx, dy, n = stats[group(key)]
        result.append(dict(key, key_center_x=key["key_center_x"] + dx / n,
                           key_center_y=key["key_center_y"] + dy / n))
    return result


def main(source, output):
    for filename, expected in HASHES.items():
        if hashlib.sha256((source / filename).read_bytes()).hexdigest() != expected:
            raise SystemExit(f"Unexpected {filename}, use the revision in README")
    keys = json.loads((source / "keyboard_data.json").read_text())["keys_info"].values()
    with (source / "prompt_data.csv").open(newline="") as f:
        prompts = {trial(r): r["prompt"].lower() for r in csv.DictReader(f)
                   if r["prompt_type"] == "phrase"}
    first = {key: {} for key in prompts}
    with (source / "touch_data.csv").open(newline="") as f:
        for row in csv.DictReader(f):
            key = trial(row)
            if key not in first:
                continue
            pos, time = int(row["ref_char_index_in_prompt"]), int(row["timestamp_ms"])
            # Keep the first aligned tap even if later erased. No language-model scores.
            if pos in first[key] and time >= first[key][pos][0]:
                continue
            label = row["ref_char"].replace("SPACE", " ")
            x, y = float(row["first_frame_touch_x"]), float(row["first_frame_touch_y"])
            first[key][pos] = time, label, landed(keys, x, y), x, y

    trials, held, spatial = [], [], []
    training = defaultdict(list)
    for (user, task, _), taps in first.items():
        if task in {"task1", "task2"}:
            training[user].extend(taps.values())
    centers = {user: personalized(keys, samples) for user, samples in training.items()}
    pooled = {user: personalized(keys, (tap for other, seq in training.items()
                                        if user != other for tap in seq)) for user in training}
    shared = []
    for key, target in prompts.items():
        taps = first[key]
        if set(taps) != set(range(len(target))) or any(taps[i][1] != c for i, c in enumerate(target)):
            continue  # Never supply an intended character in place of a missing touch.
        ordered = sorted(taps.values(), key=lambda t: t[0])
        trial_data = dict(user=key[0], raw="".join(t[2] for t in ordered), target=target)
        trials.append(trial_data)
        if key[1] in {"task3", "task4"}:
            held.append(trial_data)
            raw = "".join(landed(centers[key[0]], t[3], t[4]) for t in ordered)
            spatial.append(dict(trial_data, raw=raw))
            raw = "".join(landed(pooled[key[0]], t[3], t[4]) for t in ordered)
            shared.append(dict(trial_data, raw=raw))
    print(f"Complete phrases {len(trials)}/{len(prompts)}, held out {len(held)}")
    if (len(trials), len(held), len({t["user"] for t in held})) != (1043, 537, 16):
        raise SystemExit("Unexpected trial coverage")
    output.write_text(json.dumps(trials))
    output.with_name("tsi-held.json").write_text(json.dumps(held))
    output.with_name("tsi-pooled.json").write_text(json.dumps(shared))
    output.with_name("tsi-spatial.json").write_text(json.dumps(spatial))


if __name__ == "__main__":
    main(Path(sys.argv[1]), Path(sys.argv[2]))
