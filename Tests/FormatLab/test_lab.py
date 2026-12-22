import json
import unittest
from data import clean, rows, panel, ROOT
from evaluate import matches, score, setup
from formatters import (boundary, breaks_only, context, eligible, numbered, parse,
                        render, validate, vote, with_cues)


class FormatTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.cases = list(rows())
        clean(cls.cases)

    def test_release(self):
        self.assertEqual(len(self.cases), 510)
        self.assertEqual(sum(panel(x) for x in self.cases), 86)
        for row in self.cases:
            if row["group"] in {"control", "command", "clean", "names"}:
                self.assertEqual(row["cleaned"], row["target"])
            if row["group"] in {"extra", "missing", "capital"}:
                report = score(row, row["cleaned"])
                self.assertEqual(report["aligned"], report["gaps"])
                self.assertEqual(report["s_fp"] + report["s_fn"], 1)

    def test_guard(self):
        for text in ["My id is AB123.", "Call at 5:20 today.", "The price is 1.50.",
                     "The code is iOS.", "Go to https://example.org now.",
                     "I called.\n\nCan we talk?", "I use Voice Mill."]:
            self.assertFalse(eligible(text))
        self.assertTrue(eligible("Can we go there tomorrow?"))
        predict = setup("context")
        for row in self.cases:
            if row["group"] == "command":
                self.assertEqual(predict(row["cleaned"])[0], row["target"])

    def test_preserve_words(self):
        text = "I did not call."
        for bad in [None, "", "I did call.", "I did not call twice.",
                    "I did not.\n\ncall it.", "I did not call...",
                    "I did\n\nnot call.", "Did not I call?"]:
            self.assertEqual(validate(text, bad)[0], text)
            self.assertNotEqual(validate(text, bad)[1], "ok")
        self.assertEqual(validate(text, "I did not call?")[1], "ok")
        with self.assertRaises(ValueError):
            score(dict(cleaned=text, target=text), "I did call.")

    def test_paired_counts(self):
        gold = "We left at noon.\n\nCan you come?"
        text = "We left. At noon can you come?"
        row = dict(cleaned=text, target=gold)
        baseline, trial = score(row, text), score(row, gold)
        self.assertEqual((baseline["s_fp"], baseline["s_fn"], baseline["p_fn"]), (1,1,1))
        self.assertEqual((trial["fixed"], trial["broken"], trial["p_tp"]), (2,0,1))
        self.assertEqual(score(dict(cleaned=gold, target=gold), text)["broken"], 2)

    def test_misalignment(self):
        self.assertEqual(matches("We lost the note.", "We found the note."), [(2,2)])
        self.assertEqual(matches("We left early.", "We all left early."), [(1,2)])
        self.assertEqual(matches("We all left early.", "We left early."), [(2,1)])

    def test_agreement(self):
        initial = [".", "?", "", ""]
        self.assertEqual(vote(initial, [["", "", ".", "."], [".", "", ".", ""]]),
                         [".", "?", ".", ""])
        self.assertEqual(render("The other. Things I need.", ["", "", "", "", "."]),
                         "The other things I need.")
        self.assertEqual(render("I'll call. I promise.", ["", "", "", "."]),
                         "I'll call I promise.")
        self.assertFalse(boundary(""))
        self.assertEqual(parse("Hi.\n\nReady?"), (["Hi", "Ready"], [".","?"], {0}))

    def test_paragraph_projection(self):
        text = "He tried.  Why now? I need help."
        self.assertEqual(breaks_only(text, {0, 2, 3, 6, 99}),
                         "He tried.  Why now?\n\nI need help.")
        self.assertEqual(numbered(text)[1], {})
        flat = next(r["cleaned"] for r in self.cases if r["group"] == "flat")
        prompt, gaps = numbered(flat)
        self.assertIn("4) Can you", prompt)
        self.assertNotIn("1", gaps)
        self.assertEqual(breaks_only(flat, {gaps["4"]}).replace("\n\n", " "), flat)

    def test_context_evidence(self):
        class Stub:
            seen = None

            def lookup(self, key, level):
                return self.seen

            def score(self, word, history):
                return 7 if word == "things" and history else 0

        model = Stub()
        words = ["the", "other", "things", "we", "need"]
        original = ["", ".", "", "", "."]
        self.assertEqual(context(words, original, model, require_phrase=True), original)
        model.seen = 0.0  # Presence is independent of the stored log score.
        self.assertEqual(context(words, original, model, require_phrase=True)[1], "")
        self.assertEqual(context(words, original, model, margin=10000)[1], ".")

    def test_capital_cues(self):
        tokens = ["Here", "Friday", "I", "can", "So", "can", "you"]
        marks = ["", "", "", "", "", "?", "."]
        predicted = ["."] * len(tokens)
        self.assertEqual(with_cues(tokens, marks, marks, predicted),
                         ["", "", "", ".", "", "?", "."])

    def test_optional_models(self):
        if not (ROOT / "models/model.onnx").exists():
            self.skipTest("Optional models absent")
        try:
            import onnxruntime
        except ImportError:
            self.skipTest("Use the benchmark environment for model tests")
        for method in ["edge", "fullstop", "sat"]:
            engine = setup(method)
            sample = "Can we go there tomorrow I want to go to the store before we go home."
            out, status, _ = engine(sample)
            self.assertEqual(status, "ok")
            self.assertTrue(boundary(parse(out)[1][4]))
            self.assertEqual(engine("Here is a note.\nHello.")[1], "bypass")

    def test_optional_recordings(self):
        if not (ROOT / "long.json").exists():
            self.skipTest("Synthetic replay absent")
        for file, size in (("audio",32), ("long",16)):
            pairs = json.loads((ROOT / (file+".json")).read_text())
            self.assertEqual(len(pairs), size)
            for first, second in zip(pairs[::2], pairs[1::2]):
                self.assertEqual(first["target"], second["target"])
                def audio(x):
                    return (ROOT / f"{x['index']}-{x['gap']}-{x['lead']}.pcm").read_bytes()
                a,b = audio(first),audio(second)
                if file == "audio":
                    split = round(first["split"] * 32000)
                    self.assertTrue(a[:split] + bytes(35200) + a[split:] == b)
                else:
                    self.assertGreater(first["duration"], 15)
                    self.assertTrue(bytes(48000) + a == b)


if __name__ == "__main__":
    unittest.main()
