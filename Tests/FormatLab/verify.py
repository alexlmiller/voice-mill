"""Check coverage, paired totals and fallback accounting without inference packages."""
import argparse
import csv
from pathlib import Path
from evaluate import APPLE, LOCAL, MODELS, FIELDS


def verify(path, full=False, apple=False):
    with path.open() as source:
        raw = list(csv.DictReader(source))
    data = {(r["method"], r["group"]): {k: int(r[k]) for k in FIELDS + ["timed"]} for r in raw}
    assert len(raw) == len(data), "Duplicate scores"
    groups = dict(clean=128, extra=128, missing=128, flat=16, mixed=16, control=24,
                  names=32, capital=32, command=6, corrupt=272, panel=86)
    combinations = dict(corrupt=["extra", "missing", "mixed"])
    if full:
        groups.update(pause100=16, pause1200=16, lead0=8, lead1500=8, speech=32,
                      long=16, audio=48, panel=134)
        combinations.update(speech=["pause100", "pause1200"], long=["lead0", "lead1500"],
                            audio=["speech", "long"])
    methods = LOCAL + (MODELS if full else []) + (APPLE if apple else [])
    assert {m for m, _ in data} == set(methods)
    for method in methods:
        expected = set(groups)
        if method in APPLE:
            expected -= {"clean", "extra", "missing", "corrupt", "names", "capital"}
        assert {g for m, g in data if m == method} == expected, method
        for group in expected:
            key = method, group
            r, base = data[key], data["build37", group]
            assert all(v >= 0 for v in r.values()), key
            assert r["n"] == groups[group] == r["bypass"] + r["timed"], key
            assert r["changed"] + r["rejected"] + r["failed"] <= r["timed"], key
            assert r["damaged"] <= min(r["changed"], r["pristine"]), key
            assert r["pristine"] - r["damaged"] <= r["exact"] <= r["pristine"] + r["changed"], key
            assert r["pause_stop"] <= r["pause_seen"] <= r["n"], key
            assert r["aligned"] <= r["gaps"], key
            for field in ("gaps", "aligned", "pristine", "pause_seen"):
                assert r[field] == base[field], (key, field)
            for prefix in ("p_", "s_"):
                assert r[prefix+"tp"] + r[prefix+"fn"] == base[prefix+"tp"] + base[prefix+"fn"], key
            assert r["s_fp"] + r["s_fn"] == base["s_fp"] + base["s_fn"] - r["fixed"] + r["broken"], key
            if method in ("apple-breaks", "apple-index", "balanced"):
                assert r["fixed"] == r["broken"] == r["case_damage"] == 0, key
                assert r["mark_error"] == base["mark_error"], key
            if method == "build37":
                assert r["exact"] == r["pristine"] and r["changed"] == 0, key
            if group in combinations:
                for k in r:
                    assert r[k] == sum(data[method, g][k] for g in combinations[group]), (key, k)
        assert data[method, "command"]["exact"] == 6, method
        if method in MODELS:
            assert data[method, "clean"]["timed"] == 128
            assert data[method, "audio"]["rejected"] < 48
    assert data["build37", "clean"]["exact"] == 128
    assert data["build37", "corrupt"]["s_fp"] == 144
    assert data["build37", "corrupt"]["s_fn"] == 140
    print(f"{len(methods)} methods, {len(data)} aggregate rows verified in {path}")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("path", type=Path)
    parser.add_argument("--full", action="store_true")
    parser.add_argument("--apple", action="store_true")
    args = parser.parse_args()
    verify(args.path, args.full, args.apple)
