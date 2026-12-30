"""Export aggregate comparisons without committing prompts or coordinates."""
import argparse
import csv
from pathlib import Path

from data import normalized
from evaluate import measure, read


def main():
    rows = read("rows")
    clean = {normalized(r["target"]) for r in rows if r["task"] == "clean"}
    phone = [r for r in rows if r.get("layout") == "nexus4" and r["task"] == "test"]
    selected = [i for i, r in enumerate(phone) if normalized(r["target"]) not in clean]
    assert len(selected) == 380
    table = []
    for name in ("phone", "held", "stress", "mail", "york", "deck",
                 "challenge", "edges", "double", "joined", "extra-space",
                 "vt_pilot1", "eyesfree_exp1", "vt_pilot1-disjoint", "eyesfree_exp1-disjoint"):
        for model, stats in read(name+"-metrics").items():
            table.append(dict(cohort=name, model=model, **stats))
    for model, predictions in read("phone-outputs").items():
        stats = measure([phone[i] for i in selected], [predictions[i] for i in selected])
        table.append(dict(cohort="phone-disjoint", model=model, **stats))

    columns = ["cohort", "model", "phrases", "units", "errors", "cer_percent", "low_pp",
               "high_pp", "people", "people_worse", "better", "worse", "clean", "exact",
               "words", "word_errors", "intact", "broken", "repaired", "lost_vs_33",
               "gained_vs_33", "changed", "misses", "available", "top1", "top3", "top8"]
    with Path("results.csv").open("w", newline="") as f:
        writer = csv.DictWriter(f, columns, lineterminator="\n")
        writer.writeheader()
        for item in table:
            if item["people"] == 1:
                item.pop("people_worse")
                item.pop("people")
            item.pop("search_ms_p95", None)  # Machine timing stays in the lab.
            item["low_pp"], item["high_pp"] = item.pop("delta_ci") or ("", "")
            item["cer_percent"] = round(100*item["errors"]/item["units"], 4)
            writer.writerow(item)
    print("Aggregate comparison in", Path("results.csv").resolve())


def verify(extras):
    expected = Path(__file__).with_name("results.csv")
    with expected.open(newline="") as f:
        reference = [row for row in csv.DictReader(f)
                     if extras or row["model"] not in ("tiny", "symmetric")]
    with Path("results.csv").open(newline="") as f:
        actual = list(csv.DictReader(f))
    for wanted, observed in zip(reference, actual, strict=True):
        if wanted != observed:
            fields = [key for key in wanted if wanted[key] != observed.get(key)]
            raise SystemExit(f"Mismatch for {wanted['cohort']} {wanted['model']} in {fields}")
    print(f"Verified all {len(actual)} aggregate rows")


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("--verify", choices=["0", "1"])
    check = parser.parse_args().verify
    if check is None:
        main()
    else:
        verify(check == "1")
