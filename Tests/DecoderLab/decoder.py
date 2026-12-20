"""Offline English tap decoder. Inputs are text and optional tap evidence only."""
from collections import Counter
from functools import lru_cache
from heapq import nsmallest
from math import dist, exp, log
from pathlib import Path
import random
import re
import sys

sys.path.insert(0, str(Path("Tests").resolve()))
from context_probe import GRID, Model

TOKEN = re.compile("[a-z]+")
# Deliberately exclude identifiers, internal capitalization and rich input.
PROSE = re.compile(r"[A-Za-z ,.!?;\n]+")
MAX_WORD = 18
BEAM = 32


def evidence(keys, raw, points):
    """Relative tap costs, in key pitches. Wide spaces have a flat center."""
    if len(raw) != len(points):
        raise ValueError("Tap count mismatch")
    centers = {k["text_literal"].lower(): (k["key_center_x"], k["key_center_y"],
                                          k["key_width"]) for k in keys}
    dx = centers["w"][0] - centers["q"][0]
    dy = centers["a"][1] - centers["q"][1]
    result = []
    for hit, (x, y) in zip(raw, points):
        costs = {}
        for c, (cx, cy, width) in centers.items():
            xoff = max(0, abs(x-cx) - max(0, width-dx)/2)
            costs[c] = .5*((xoff/(.34*dx))**2 + ((y-cy)/(.32*dy))**2)
        result.append({c: min(16., max(-3., loss-costs[hit])) for c, loss in costs.items()})
    return result


@lru_cache(maxsize=128)
def hard_costs(c):
    return {k: (0. if k == c else 4.5 if dist(GRID[c], xy) < 1.25 else 12.)
            for k, xy in GRID.items()} | {" ": 4.5 if GRID[c][1] == 2 else 12.}


def edit_cost(src, dst, costs):
    # One drop, insertion or transposition can compete with nearby substitutions.
    gap = 6.
    if len(src) == len(dst):
        diffs = [i for i, c in enumerate(dst) if c != src[i]]
        value = sum(costs[i].get(dst[i], 12.) for i in diffs)
        if len(diffs) == 2 and diffs[1] == diffs[0]+1:
            i, j = diffs
            if src[i] == dst[j] and src[j] == dst[i]:
                value = min(value, 5.)
        return value
    if abs(len(src)-len(dst)) == 1:
        # Downweight an extra or missed tap, retaining spatial evidence on the others.
        longer = len(dst) > len(src)
        a, b = (src, dst) if longer else (dst, src)
        return min(gap + sum(costs[i if longer else i+(i>=j)].get(
            b[i+(i>=j)] if longer else a[i], 12.) for i in range(len(a)))
            for j in range(len(b)))
    return float("inf")


class Search:
    def __init__(self, vocab, neighbors):
        self.vocab = vocab
        self.neighbors = neighbors
        self.model = Model(Path("Keyboard/English/context_model.bin"))
        self.prefixes = {word[:i] for word in vocab if len(word) <= MAX_WORD
                         for i in range(1, len(word)+1)}

    @lru_cache(maxsize=100000)
    def prior(self, word):
        return self.model.lookup(word.encode()) or 0.

    @lru_cache(maxsize=200000)
    def conditional(self, word, history):
        return self.model.score(word, history)

    def split_beam(self, costs):
        # Keep a small set of prefixes, including one missing or mistapped
        # space anywhere. Never use the expected word count for segmentation.
        states = {("", ""): 0.}
        for tap in costs:
            options = [(c, v) for c, v in tap.items() if v < 6 and c in GRID]
            step = {}
            for (head, prefix), value in states.items():
                boundary = not head and self.vocab.get(prefix, 0) >= 75
                if boundary and tap.get(" ", 16.) < 6:
                    step[prefix, ""] = value + tap[" "]
                for c, cost in options:
                    if prefix+c in self.prefixes:
                        k = head, prefix+c
                        step[k] = min(step.get(k, 1e6), value + cost)
                    if boundary:
                        k = (prefix, c)
                        step[k] = min(step.get(k, 1e6), value + 5. + cost)
            if not step:
                return {}
            states = dict(nsmallest(BEAM, step.items(), key=lambda x: (x[1], x[0])))
        return {(h+" "+p if h else p): v for (h, p), v in states.items()
                if self.vocab.get(p, 0) >= 60}

    def generate(self, token, costs, split, neighbors=None):
        # The literal is unconditional. SpellingSearch proposes words, never scores.
        pool = {token: 0.}
        for w in (self.neighbors if neighbors is None else neighbors).get(token, ()):
            if w != token and w in self.vocab and abs(len(w)-len(token)) <= 1:
                value = edit_cost(token, w, costs)
                if value <= 16.:
                    pool[w] = value
        if split and len(token) >= 3:
            for w, cost in self.split_beam(costs).items():
                pool[w] = min(pool.get(w, 1e6), cost)
        return pool

    def features(self, literal, candidate, cost, left, right):
        # Sum the log language score across the proposed span and observed suffix.
        # No normalization by word count. The split feature is learned separately.
        parts = candidate.split()
        h = left
        prior = sum(self.prior(w)-log(self.model.tokens) for w in parts)
        contextual = 0.
        for w in parts:
            contextual += self.conditional(w, h)
            h = (h+(w,))[-2:]
        suffix = 0.
        for w in right:
            suffix += self.conditional(w, h)
            h = (h+(w,))[-2:]
        return (cost, prior, contextual-prior, suffix, float(literal == candidate),
                float(literal == candidate and literal in self.vocab),
                float(len(parts)>1), min(self.vocab.get(w, 0) for w in parts)/25.)

    def candidates(self, raw, taps=None, split=True, following=1, neighbors=None):
        # Avoid changing names, acronyms, domains, numbers and quoted/code tokens.
        if not PROSE.fullmatch(raw) or re.search(r"[a-zA-Z]\.[a-zA-Z]", raw):
            return
        matches = list(TOKEN.finditer(raw.lower()))
        words = [m.group() for m in matches]
        for i, m in enumerate(matches):
            start, end = m.span()
            src = m.group()
            if len(src) > MAX_WORD or not raw[start:end].islower():
                continue
            costs = taps[start:end] if taps is not None else [hard_costs(c) for c in src]
            pool = self.generate(src, costs, split, neighbors)
            left, right = [], []
            for j in range(i-1, max(-1, i-3), -1):
                if raw[matches[j].end():matches[j+1].start()].strip(" "):
                    break
                left.insert(0, words[j])
            for j in range(i+1, min(len(words), i+following+1)):
                if raw[matches[j-1].end():matches[j].start()].strip(" "):
                    break
                right.append(words[j])
            features = {w: self.features(src, w, v, tuple(left), tuple(right))
                        for w, v in pool.items()}
            yield start, end, features


# Negative log tap cost + language-model terms and a preference for literal input.
PRIOR = (-1., 1., 0., 0., 1., 3., 0., 0.)
CONTEXT = (-1., 1., 1., 1., 1., 3., 0., 0.)


def dot(weights, vec):
    return sum(x*y for x, y in zip(weights, vec, strict=True))


def rank(features, weights):
    return sorted(((dot(weights, f), w) for w, f in features.items()),
                  key=lambda pair: (-pair[0], pair[1]))


def fit(examples):
    """Pairwise logistic ranking, regularized toward the hand-scored prior."""
    rng = random.Random(33)
    weights = list(CONTEXT)
    # Keep the strongest rival hypotheses per example, including the literal.
    pairs = []
    for literal, goal, features in examples:
        if goal not in features:
            continue
        rivals = [w for _, w in rank(features, CONTEXT) if w != goal][:4]
        if goal != literal and literal not in rivals:
            rivals.append(literal)
        for w in rivals:
            pairs.append(tuple(x-y for x, y in zip(features[goal], features[w])))
    if not pairs:
        raise ValueError("No labeled training pairs")
    for epoch in range(12):
        rng.shuffle(pairs)
        rate = .006/(1+epoch)
        for delta in pairs:
            update = rate/(1+exp(min(40., dot(weights, delta))))
            for j, d in enumerate(delta):
                weights[j] += update*d - rate*.005*(weights[j]-CONTEXT[j])
    return tuple(weights)


def render(raw, spans, weights, margin, protect=False):
    output, pos = [], 0
    for start, end, options in spans:
        ordered = rank(options, weights)
        value, selection = ordered[0]
        typed = raw[start:end]
        if ((protect and options[typed][5]) or
                (len(ordered)>1 and value-ordered[1][0] < margin)):
            selection = typed
        output.extend([raw[pos:start], selection])
        pos = end
    return "".join(output)+raw[pos:]


class CharacterModel:
    """Character trigrams estimated from the dictionary, with add-one smoothing."""
    def __init__(self, vocab):
        self.counts = Counter()
        self.contexts = Counter()
        for word in vocab:
            padded = "^^"+word+"$"
            for i in range(2, len(padded)):
                self.counts[padded[i-2:i+1]] += 1
                self.contexts[padded[i-2:i]] += 1

    @lru_cache(maxsize=50000)
    def score(self, word):
        padded = "^^"+word+"$"
        return sum(log((self.counts[padded[i-2:i+1]]+1) /
                       (self.contexts[padded[i-2:i]]+27)) for i in range(2, len(padded)))

    def augment(self, spans):
        for i, j, options in spans:
            yield i, j, {w: f+(sum(self.score(t) for t in w.split()),)
                         for w, f in options.items()}


def rolling(search, raw, spans, delay=1, margin=1.5, merge=False, changes=None):
    """Resolve one word at a time, competing joint readings of up to 3 tokens.

    Use previous decisions and fresh alternatives for the observed suffix.
    Rank distinct first words by their best continuation, so nearly identical
    suffixes cannot eat the confidence margin. Never revisit a committed word.
    """
    if not 0 <= delay <= 2 or (merge and (delay != 1 or changes is not None)):
        raise ValueError("Unsupported window")
    choices = []
    for a, b, opts in spans:
        # Local shortlist ignores future words, even if the caller scored them.
        local = CONTEXT[:3]+(0.,)+CONTEXT[4:]
        finalists = dict((w, opts[w]) for _, w in rank(opts, local)[:8])
        finalists[raw[a:b]] = opts[raw[a:b]]
        choices.append((a, b, finalists))

    result, history, previous = [], (), 0
    for i, (start, end, _) in enumerate(choices):
        if start < previous:  # Already consumed by a merge.
            continue
        gap = raw[previous:start]
        if gap.strip(" "):
            history = ()
        result.append(gap)
        paths = [(0., "", history)]
        for j in range(i, min(i+delay+1, len(choices))):
            a, b, options = choices[j]
            if j > i and raw[choices[j-1][1]:a].strip(" "):
                break
            step = []
            for score, first, context in paths:
                for word, f in options.items():
                    value = score-f[0]+f[4]+3*f[5]
                    h = context
                    for part in word.split():
                        value += search.conditional(part, h)
                        h = (h+(part,))[-2:]
                    step.append((value, first or word, h))
            # Keep at least one continuation for each first word.
            best = {}
            paths = []
            for item in sorted(step, key=lambda x: (-x[0], x[1], x[2])):
                if item[1] not in best or len(paths) < BEAM-8:
                    best.setdefault(item[1], item[0])
                    paths.append(item)
        leaders = list(best.items())
        chosen = leaders[0][0]
        # Compete one merged reading with the best two-token path. Disallow
        # cross-punctuation edits and merging two known words.
        if merge and j == i+1 and raw[end:a] == " ":
            joined = raw[start:end]+raw[a:b]
            if (joined in search.vocab and
                    (raw[start:end] not in search.vocab or raw[a:b] not in search.vocab)):
                gain = search.conditional(joined, history)-6.-leaders[0][1]
                if gain >= margin:
                    result.append(joined)
                    history = (history+(joined,))[-2:]
                    previous = b
                    continue
                if gain > -margin:
                    chosen = raw[start:end]
        if len(leaders) > 1 and leaders[0][1]-leaders[1][1] < margin:
            chosen = raw[start:end]
        if changes is not None and chosen != raw[start:end]:
            changes[start] = (chosen, choices[i][2][chosen][0])
        result.append(chosen)
        history = (history+tuple(chosen.split()))[-2:]
        previous = end
    return "".join(result)+raw[previous:]


def overlay(raw, baseline, changes, vocab, require_touch=False, *, splits=None):
    """Keep every release repair. Only add proposals to unmodified spans."""
    if not changes:
        return baseline
    token = re.compile("[A-Za-z’']+")
    # The frozen benchmark has no split metadata. Practice parity supplies
    # the expected expansion lengths explicitly, independent of Swift.
    first = list(token.finditer(raw))
    restored = list(token.finditer(baseline))
    gaps = token.split(raw)
    for i, count in sorted((splits or {}).items(), reverse=True):
        if i < 0 or i >= len(first) or count < 2:
            return baseline
        gaps[i+1:i+1] = [" "] * (count-1)
    if gaps != token.split(baseline):
        return baseline
    output = []
    pos = 0
    cursor = 0
    for i, src in enumerate(first):
        if splits and i in splits:
            cursor += splits[i]
            continue
        dst = restored[cursor]
        cursor += 1
        typed = src.group()
        if src.start() not in changes or typed != dst.group():
            continue
        candidate, cost = changes[src.start()]
        # A hard neighboring substitution costs 4.5, an omitted tap costs 6.
        # Require stronger evidence to extend release behavior automatically.
        if require_touch and (typed in vocab or cost >= 4.5):
            continue
        output.extend([baseline[pos:dst.start()], candidate])
        pos = dst.end()
    return "".join(output)+baseline[pos:]
