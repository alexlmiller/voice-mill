import json
from pathlib import Path
import unittest

from score import case_pass, distance, measure, summarize


class Evaluation(unittest.TestCase):
    def test_distance(self):
        self.assertEqual(distance([], ["hi"]), 1)
        self.assertEqual(distance("a b c d".split(), "a x d".split()), 2)

    def test_split_and_case(self):
        restore = case_pass(["Vermont", "New York", "GitHub"])
        self.assertEqual(restore("vermont, new york and github."), "Vermont, New York and GitHub.")
        for line in ["github.com", "github-dev", "notgithub", "github's", "GITHUB",
                     "a@github", "https://github", '"github"', "github_user", "github/path"]:
            self.assertEqual(restore(line), line)
        case = dict(text="Check GitHub.", terms=["GitHub"])
        scores = measure(case, "check github!", restore)
        self.assertEqual((scores["lexical"], scores["edits"], scores["proposed"]), (0, 2, 1))
        self.assertEqual((scores["exact"], scores["case_pass"], scores["folded"]), (0, 1, 1))
        self.assertEqual(measure(case, "Check get hub.", restore)["case_pass"], 0)
        self.assertEqual(measure(dict(text="just mark", terms=[]), "just mark", case_pass(["Mark"]))["harmed"], 1)

    def test_panel(self):
        cases = json.loads(Path(__file__).with_name("panel.json").read_text())
        self.assertEqual(len(set(c["id"] for c in cases)), len(cases))
        totals = summarize(cases, [c["text"] for c in cases], case_pass([]))
        for split, count in [("dev", 20), ("test", 40)]:
            self.assertEqual(totals[split, "all"]["clean"], count)
            self.assertEqual(totals[split, "all"]["terms"], totals[split, "all"]["exact"])
        with self.assertRaises(ValueError):
            summarize(cases, [], case_pass([]))


if __name__ == "__main__":
    unittest.main()
