"""Small, offline regression suite. No datasets, Python packages or phone required."""
import unittest

from data import reference
from decoder import (CONTEXT, Search, edit_cost, evidence, fit, hard_costs, overlay,
                     rank, render, rolling)
from evaluate import aligned_correct, interval, position_labels


class DecoderTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        vocab = reference("dictionary")
        assert len(vocab) > 100000
        queries = ["uo", "djx", "gkkd", "teh", "thjbfs"]
        cls.search = Search(vocab, dict(zip(queries, reference("neighbors", queries), strict=True)))

    def test_release(self):
        self.assertEqual(reference("replay", ["thjbfs", "Theyre ready!", "Before yky leave"]),
                         ["things", "They're ready!", "Before you leave"])
        self.assertEqual(reference("distance", ["No.", "no ", "go now", "gonow"]), [[2, 0], [6, 1]])

    def test_taps_and_edits(self):
        keys = [dict(text_literal=c, key_center_x=x, key_center_y=y, key_width=1)
                for c, x, y in [("q", 0, 0), ("w", 1, 0), ("a", .5, 1)]]
        a, b = evidence(keys, "qq", [(0., 0.), (.48, 0.)])
        self.assertEqual(a["q"], 0.)
        self.assertLess(b["w"], a["w"])
        with self.assertRaises(ValueError):
            evidence(keys, "q", [])
        for src, dst, cost in [("teh", "the", 5), ("log", "long", 6), ("loog", "log", 6),
                               ("djx", "fix", 9), ("x", "three", float("inf"))]:
            self.assertEqual(edit_cost(src, dst, [hard_costs(c) for c in src]), cost)

    def test_literal_and_boundaries(self):
        for token in ("zzzxq", "togo", "tobgo"):
            pool = self.search.generate(token, [hard_costs(c) for c in token], True)
            self.assertEqual(pool[token], 0.)
            if token != "zzzxq":
                self.assertIn("to go", pool)
        for raw in ("ACME", "iPhone", "A22", "mail@example.org", "https://site", "we're",
                    "foo_bar", "foo.bar", "Theyre", "gKkd", ""):
            self.assertEqual(rolling(self.search, raw, list(self.search.candidates(raw))), raw)

    def test_delay_and_overlay(self):
        def decode(text):
            changes = {}
            spans = list(self.search.candidates(text))
            return rolling(self.search, text, spans, changes=changes), changes

        self.assertEqual(decode("i was uo by three")[0], "i was up by three")
        self.assertEqual(decode("we have to djx the lock")[0], "we have to fix the lock")
        for raw in ("i took a cab home", "a fir tree", "it was too easy", "i went to school"):
            self.assertEqual(decode(raw)[0], raw)
        # The release owns its substitutions, contractions and retokenizations.
        changes = {0: ("thus", 1.), 7: ("up", 2.)}
        self.assertEqual(overlay("thjbfs uo", "things uo", changes, {}), "things up")
        self.assertEqual(overlay("Theyre uo", "They're uo", changes, {}), "They're up")
        self.assertEqual(overlay("andthe uo", "and the uo", changes, {}), "and the uo")
        self.assertEqual(overlay("andthe uo", "and the uo", changes, {}, splits={0: 2}), "and the up")
        self.assertEqual(overlay("andthe uo", "and the uo", changes, {}, splits={1: 2}), "and the uo")
        self.assertEqual(overlay("one uo", "one two three uo", {0: ("on", 1.), 4: ("up", 2.)},
                                 {}, splits={0: 3}), "one two three up")
        for vocab, cost in [({"uo": 10}, 0.), ({}, 4.5)]:
            self.assertEqual(overlay("uo", "uo", {0: ("up", cost)}, vocab, True), "uo")

    def test_window_and_merge(self):
        raw = "i sent the confirm ation"
        self.assertEqual(rolling(self.search, raw, list(self.search.candidates(raw)), merge=True),
                         "i sent the confirmation")
        for boundary in [", ", ". ", "\n", "  "]:
            text = raw.replace("confirm ation", "confirm"+boundary+"ation")
            self.assertEqual(rolling(self.search, text, list(self.search.candidates(text)),
                                     merge=True), text)
        with self.assertRaises(ValueError):
            rolling(self.search, raw, [], delay=3)
        # An input suffix outside the window must not affect the first decision.
        decisions = []
        for text in ["uo by three", "uo by noon"]:
            decisions.append(rolling(self.search, text, list(self.search.candidates(text))).split()[0])
        self.assertEqual(decisions[0], decisions[1])

    def test_margin_and_training(self):
        options = {"cab": (0.,)*8, "can": (0., 1., 0., 0., 0., 0., 0., 0.)}
        self.assertEqual(render("cab", [(0, 3, options)], CONTEXT, 1.5), "cab")
        self.assertEqual(render("cab", [(0, 3, options)], CONTEXT, .5), "can")
        data = [("cab", "cab", options)]
        self.assertEqual(fit(data), fit(data))
        self.assertLess(fit(data)[1], 1.)
        self.assertEqual(rank(dict(reversed(list(options.items()))), CONTEXT), rank(options, CONTEXT))

    def test_scoring(self):
        self.assertEqual(aligned_correct(["a", "b"], ["a", "x", "b"]), ({0, 1}, 1))
        self.assertEqual(position_labels("andit", "and it"), {})
        self.assertEqual(position_labels("ab cd", "ab ef"), {0: "ab", 3: "ef"})
        self.assertEqual(interval({"a": (0, 5), "b": (0, 50)}), [0., 0.])


if __name__ == "__main__":
    unittest.main()
