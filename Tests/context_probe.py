"""Offline KeyVox KVLM0002 experiment. Accept only the pinned English artifact.

Probe adjacent substitutions between words with at least ten estimated corpus
occurrences. Use the observed prefix only. A 100x score margin is illustrative,
not a calibrated probability. See README and App/Notices.txt for sources.
"""
import hashlib
import json
import math
import re
import struct
import subprocess
import sys
from functools import lru_cache
from pathlib import Path

DIGEST = "16aa7f82f71ab07e41f5f5d77e0f7298a35c09f45ebc429766af94b596f17ace"
GRID = {c: (x + offset, y) for y, (row, offset) in enumerate(
    [("qwertyuiop", 0), ("asdfghjkl", .5), ("zxcvbnm", 1.5)]) for x, c in enumerate(row)}


class Model:
    def __init__(self, path):
        self.data = path.read_bytes()
        if hashlib.sha256(self.data).hexdigest() != DIGEST:
            raise SystemExit("Unexpected context_model.bin")
        version, self.tokens, u, b, t = struct.unpack_from("<8sQIII", self.data)
        self.tables = [(28, u, 9), (28 + 9*u, b, 10), (28 + 9*u + 10*b, t, 10)]
        print(version.decode(), "tokens", self.tokens, "uni/bi/trigrams", u, b, t)

    @lru_cache(maxsize=65536)
    def lookup(self, key, level=0):
        offset, count, stride = self.tables[level]
        wanted = 14695981039346656037
        for byte in key:
            wanted = ((wanted ^ byte) * 1099511628211) % (1 << 64)
        lo, hi = 0, count
        while lo < hi:
            mid = (lo + hi) // 2
            pos = offset + stride * mid
            value, = struct.unpack_from("<Q", self.data, pos)
            if value == wanted:
                return self.data[pos + stride - 1] * 16 / 255
            if value < wanted:
                lo = mid + 1
            else:
                hi = mid
        return None

    def frequent(self, word):
        return (self.lookup(word.encode()) or 0) >= math.log(11)

    def score(self, word, history):
        w = word.encode()
        prev = history[-1].encode() if history else b"<s>"
        pair = prev + bytes([255]) + w
        penalty = 0
        if history:
            older = history[-2].encode() if len(history) > 1 else b"<s>"
            value = self.lookup(older + bytes([254]) + pair, 2)
            if value is not None:
                return value - 16
            penalty = math.log(.4)
        value = self.lookup(pair, 1)
        if value is not None:
            return value - 16 + penalty
        return (self.lookup(w) or 0) - math.log(self.tokens) + penalty + math.log(.4)

    @lru_cache(maxsize=8192)
    def alternatives(self, word):
        options = []
        for i, char in enumerate(word):
            for other in GRID:
                if other != char and math.dist(GRID[char], GRID[other]) < 1.25:
                    candidate = word[:i] + other + word[i+1:]
                    if self.frequent(candidate):
                        options.append(candidate)
        return options

    def suggest(self, word, history):
        if len(word) < 2 or not self.frequent(word):
            return word
        scores = sorted([(self.score(w, history), w) for w in
                         [word] + self.alternatives(word)], reverse=True)
        if len(scores) > 1 and scores[0][0] - scores[1][0] >= math.log(100):
            return scores[0][1]
        return word


def strong_endings(model, directory):
    """Select two-letter endings using only the two pinned public resources."""
    followers = {}
    for line in (directory / "word_followers.txt").read_text().splitlines():
        word, choices = line.split("\t")
        followers[word] = [item.split(":")[0] for item in choices.split()]

    endings = []
    for previous, heads in sorted(followers.items()):
        for head in heads:
            if not re.fullmatch("[a-z]{3,10}", head):
                continue
            # Avoid sparse histories. The quantized counts are approximate.
            pair = previous.encode() + b"\xff" + head.encode()
            count = (model.lookup(previous.encode()) or 0) + (model.lookup(pair, 1) or 0) - 16
            if count < math.log(50):
                continue
            history = (previous, head)
            candidates = []
            for tail in followers.get(head, []):
                if not re.fullmatch("[a-z]{2}", tail):
                    continue
                # Require a direct trigram, never a backoff score. Keep only
                # clear winners over common neighboring spellings.
                triple = previous.encode() + b"\xfe" + head.encode() + b"\xff" + tail.encode()
                score = (model.lookup(triple, 2) or 0) - 16
                if score >= -1 and all(
                    score - model.score(other, history) >= math.log(100)
                    for other in model.alternatives(tail)
                ):
                    candidates.append(tail)
            if len(candidates) == 1:
                endings.append(f"{previous} {head}\t{candidates[0]}\n")
    return "".join(endings)


def phrase_starts(model, directory):
    """Short pairs that reliably open a longer expression."""
    words = sorted(line.split("\t")[0] for line in
                   (directory / "word_followers.txt").read_text().splitlines()
                   if re.fullmatch("[a-z]+", line.split("\t")[0]))
    # Shorter heads collide with intact rare words too often.
    tails = [word for word in words if len(word) == 2]
    for head in (word for word in words if len(word) == 3):
        count = model.lookup(head.encode())
        if count is None:
            continue
        for tail in tails:
            if model.lookup((head + tail).encode()) is not None:
                continue
            pair = model.lookup(head.encode() + b"\xff" + tail.encode(), 1)
            # A directly observed pair at least once per million tokens,
            # with a third word accounting for at least a third of uses.
            if pair is None or count + pair - 16 < math.log(model.tokens / 1_000_000):
                continue
            # Defer to contextual repair when one neighboring tap gives
            # a much more common phrase (e.g. "out if" versus "out of").
            if any((model.lookup(head.encode() + b"\xff" + other.encode(), 1) or 0)
                   > pair + math.log(10) for other in model.alternatives(tail)):
                continue
            prefix = head.encode() + b"\xfe" + tail.encode() + b"\xff"
            if any((model.lookup(prefix + word.encode(), 2) or 0) - 16 >= math.log(1/3)
                   for word in words):
                yield f"{head} {tail}\n"


def frequent_pairs(model, directory):
    """Keep just the pairs that can break a substitution vs deletion tie."""
    vocabulary = {line.split("\t")[0] for line in
                  (directory / "word_followers.txt").read_text().splitlines()}
    rivals = {}
    for word in sorted(vocabulary):
        if not re.fullmatch("[a-z]{4}", word):
            continue
        for i, letter in enumerate(word):
            for hit in GRID:
                if hit == letter or math.dist(GRID[letter], GRID[hit]) >= 1.25:
                    continue
                raw = word[:i] + hit + word[i+1:]
                if raw in vocabulary:
                    continue
                for j in range(1, 4):
                    # The keyboard keeps deletions next to an adjacent tap.
                    neighbors = raw[j-1] + raw[j+1:j+2]
                    if any(math.dist(GRID[c], GRID[raw[j]]) < 1.25 for c in neighbors):
                        continue
                    shorter = raw[:j] + raw[j+1:]
                    if i != j and shorter in vocabulary:
                        rivals.setdefault(word, set()).add(shorter)

    evidence = {}
    for previous in ["<s>"] + sorted(vocabulary):
        prefix = previous.encode() + b"\xff"
        count = model.lookup(previous.encode()) or 0
        for word, alternatives in rivals.items():
            score = model.lookup(prefix + word.encode(), 1)
            # Require a recorded opening or about 50 observations in text.
            # The model has no unigram count for the sentence boundary.
            if score is None or (previous != "<s>" and count + score - 16 < math.log(50)):
                continue
            for shorter in sorted(alternatives):
                if model.lookup(prefix + shorter.encode(), 1) is None:
                    evidence.setdefault(word + "/" + shorter, []).append(previous)
    for pair, contexts in sorted(evidence.items()):
        yield pair + "\t" + " ".join(contexts) + "\n"


def errors(target, actual):
    def normalize(text):
        return re.sub("[^a-z0-9 ]", "", text).strip()

    a, b = normalize(target), normalize(actual)
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        prev, row = row, [i]
        for j, y in enumerate(b, 1):
            row.append(min(prev[j] + 1, row[-1] + 1, prev[j-1] + (x != y)))
    return row[-1]


def evaluate(model, trials, pristine):
    changes = improved = spoiled = tied = tokens = delta = 0
    for trial in trials:
        target = trial["target"]
        observed = target if pristine else trial["raw"]
        history = []
        parts = re.split("([a-z0-9']+)", observed)
        for i in range(1, len(parts), 2):
            word = parts[i]
            if word.isalpha():
                tokens += 1
                parts[i] = model.suggest(word, history)
                changes += parts[i] != word
            history.append(word)
        result = "".join(parts)
        if result != observed:
            diff = errors(target, result) - errors(target, observed)
            delta += diff
            improved += diff < 0
            spoiled += diff > 0
            tied += diff == 0
    print("pristine" if pristine else "input", "tokens", tokens, "changes", changes,
          "phrases improved", improved, "spoiled", spoiled, "tied", tied, "error delta", delta)


if __name__ == "__main__":
    model = Model(Path(sys.argv[1]))
    if sys.argv[2:] == ["--endings"]:
        directory = Path(__file__).resolve().parents[1] / "Keyboard/English"
        (directory / "strong_endings.txt").write_text(strong_endings(model, directory))
        (directory / "frequent_pairs.txt").write_text("".join(frequent_pairs(model, directory)))
        (directory / "phrase_starts.txt").write_text("".join(phrase_starts(model, directory)))
        sys.exit(0)
    for path in sys.argv[2:]:
        print(path)
        data = Path(path).read_bytes()
        if path.endswith(".txt"):
            if hashlib.sha256(data).hexdigest() != "95ac1ffbdaf6bf205891ad88e3c7b5933fc025d3f4827911883697ec0e8e84e2":
                raise SystemExit("Unexpected bi320.txt")
            controls = [row.split("\t")[1].lower() for row in data.decode().splitlines()]
            src, dest = Path(".build/mail.json"), Path(".build/mail-corrected.json")
            src.write_text(json.dumps([dict(user="mail", target=c, raw=c) for c in controls]))
            subprocess.run([".build/touch", src, dest], check=True)
            evaluate(model, json.loads(dest.read_text()), True)
            evaluate(model, json.loads(dest.read_text()), False)
        else:
            trials = json.loads(data)
            for pristine in (False, True):
                evaluate(model, trials, pristine)
