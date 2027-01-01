import contextlib
import io
import re
import unittest

import lab


class LayoutTests(unittest.TestCase):
    def test_panel(self):
        rows = lab.cases()
        self.assertEqual([sum(r["suite"] == s for r in rows)
                          for s in ("design", "challenge", "legacy")], [20, 12, 24])
        for row in rows:
            plans = lab.predictions(row, None)
            for gaps in [row["gaps"], *plans.values()]:
                text = lab.render(row["parts"], gaps)
                restored = re.sub(r"\n(?:- |\n)?", " ", text)
                self.assertEqual(restored, " ".join(row["parts"]))

    def test_reject_model(self):
        row = dict(id="trial", parts=["One.", "Two."], gaps=["space"])
        for answer in (None, [], ["other"], ["paragraph", "space"], [{}]):
            with contextlib.redirect_stdout(io.StringIO()):
                plans = lab.predictions(row, {tuple(row["parts"]): dict(answer=answer)})
            self.assertEqual(plans["Apple labels"], ["space"])

    def test_projection(self):
        parts = ["We arrived.", "Are you there?"]
        self.assertEqual(lab.project(parts, "We arrived!\n\nAre you there?"), ["paragraph"])
        self.assertEqual(lab.project(parts, "We arrived.\n\nAre they there?"), ["space"])
        self.assertEqual(lab.project(parts, "We\n\narrived. Are you there?"), ["space"])

    def test_layout(self):
        parts = ["Items.", "First, run.", "Second, walk.", "See you there."]
        self.assertEqual(lab.render(parts, lab.cues(parts)),
                         "Items.\nFirst, run.\nSecond, walk.\n\nSee you there.")
        self.assertEqual(lab.cues(["Results.", "First place.", "Second place."]), ["space", "space"])
        with self.assertRaises(ValueError):
            lab.render(parts, ["line"])

    def test_scores(self):
        samples = [(dict(gaps=["paragraph", "space", "bullet", "line"]),
                    {"test": ["paragraph", "line", "space", "paragraph"]})]
        with contextlib.redirect_stdout(io.StringIO()) as report:
            lab.score(samples)
        self.assertEqual(report.getvalue().splitlines()[-1].split(), ["test", "0", "1", "1", "1", "1"])


if __name__ == "__main__":
    unittest.main()
