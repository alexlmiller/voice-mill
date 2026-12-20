"""Compare Swift to the pinned release and Python overlays on identical taps."""
import json
import re
import subprocess

from data import reference
from decoder import Search, evidence, overlay, rolling

phrases = [
    "i was uo by three", "we have to djx the lock", "a gkkd sign", "i had jt on",
    "i was uo by noon", "meet uo at my place", "before yky leave", "wbjke i wait",
    "a fir tree", "we took a cab home", "we can go now", "tbd", "pls send asap",
    "thjbfs are better", "we have ti drive an hkjr", "we can trybto go",
    "theyre ready!", "Theyre uo by three", "theyre going togo home", "is it worth it togo?",
    "try tosign in", "we can have a copyof that", "it goes off. when jt goes off, wait",
    "we should  come back", "you can use my pen", "the door is locked", "an appoinyment",
    "an extra questionaire", "can you read the last lineon the box", "we will check again",
    "a good decision", "we have to fix the lock", "in the next hour", "we went to lunch",
]
expansions = {
    "we can trybto go": {2: 2},
    "try tosign in": {1: 2},
    "we can have a copyof that": {4: 2},
    "i was uo by three. try tosign in tosign in. i was uo by three": {6: 2, 8: 2},
}
phrases.extend(raw for raw in expansions if raw not in phrases)
keys = [dict(text_literal=c, key_center_x=x+offset, key_center_y=y, key_width=1)
        for y, (row, offset) in enumerate(zip(("qwertyuiop", "asdfghjkl", "zxcvbnm"), (0, .5, 1.5)))
        for x, c in enumerate(row)]
keys.append(dict(text_literal=" ", key_center_x=4.5, key_center_y=3, key_width=5))
centers = {k["text_literal"]: (k["key_center_x"], k["key_center_y"]) for k in keys}
queries = sorted(set(re.findall("[a-z]+", " ".join(phrases).lower())))
vocab = reference("dictionary")
search = Search(vocab, dict(zip(queries, reference("neighbors", queries), strict=True)))
cases = []
for raw, control in zip(phrases, reference("replay", phrases), strict=True):
    splits = expansions.get(raw)
    hits = "".join(c if c in centers else " " for c in raw.lower())
    for x, y in [(0., 0.), (.44, 0.), (-.44, 0.), (.1, .44), (-.2, -.38)]:
        points = [(centers[c][0]+x, centers[c][1]+y) for c in hits]
        changes = {}
        rolling(search, raw, list(search.candidates(raw, evidence(keys, hits, points))), changes=changes)
        cases.append(dict(raw=raw, control=control, x=x, y=y,
                          supplement=overlay(raw, control, changes, vocab, splits=splits),
                          gated=overlay(raw, control, changes, vocab, require_touch=True, splits=splits)))
subprocess.run(["../shadow", "--parity"], input=json.dumps(cases).encode(), check=True)
