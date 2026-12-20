"""Replication on separate iPhone studies after selecting the short list."""
from collections import defaultdict

from data import baseline, normalized, phone, reference, write
from decoder import MAX_WORD, TOKEN, Search, evidence, overlay, rolling
from evaluate import measure, read


def main():
    layouts = {}
    trials = list(phone(layouts, confirm=True))
    baseline(trials)
    words = sorted({w for r in trials for w in TOKEN.findall(r["raw"]) if len(w) <= MAX_WORD})
    neighbors = dict(zip(words, reference("neighbors", words), strict=True))
    search = Search(read("vocabulary"), neighbors)
    seen = {normalized(r["target"]) for r in read("rows") if r["task"] != "dev"}
    for tag, size in (("vt_pilot1", 898), ("eyesfree_exp1", 266)):
        rows = [r for r in trials if r["user"].startswith(tag+"-")]
        assert len(rows) == size
        predictions = defaultdict(list)
        for r in rows:
            raw = r["raw"]
            taps = evidence(layouts[r["layout"]], raw, r["points"])
            spans = list(search.candidates(raw, taps))
            changes = {}
            predictions["raw"].append(raw)
            predictions["build33"].append(r["baseline"])
            predictions["joint1"].append(rolling(search, raw, spans, changes=changes))
            for strategy in ("supplement", "gated"):
                predictions[strategy].append(overlay(raw, r["baseline"], changes, search.vocab,
                                                      require_touch=strategy == "gated"))
        print(tag, "prompt overlap with previous cohorts",
              sum(normalized(r["target"]) in seen for r in rows), "of", len(rows))
        fresh = [i for i, r in enumerate(rows) if normalized(r["target"]) not in seen]
        assert len(fresh) == {"vt_pilot1": 415, "eyesfree_exp1": 130}[tag]
        write(tag+"-disjoint-metrics",
              {key: measure([rows[i] for i in fresh], [texts[i] for i in fresh])
               for key, texts in predictions.items()})
        result = {key: measure(rows, texts) for key, texts in predictions.items()}
        write(tag+"-metrics", result)
        for key, m in result.items():
            print(tag, key, m["errors"], "broken", m["broken"], "worse", m["worse"],
                  "people", m["people"], m["delta_ci"])


if __name__ == "__main__":
    main()
