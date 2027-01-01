import unittest
from unittest.mock import patch

from fidelity import clean, layout, vocabulary


def passthrough(mode, text):
    return text


class FidelityTests(unittest.TestCase):
    def test_context_is_optional(self):
        row = {"heard": "signal", "write": "Signal", "cues": ["chat", "messages"]}
        original = "I use signal for chat messages."
        self.assertEqual(vocabulary(original, [row]), "I use Signal for chat messages.")
        for unchanged in ("No signal at camp.", "I use signal for chat.",
                          "The signal in my chat messages says no signal."):
            self.assertEqual(vocabulary(unchanged, [row]), unchanged)
        self.assertEqual(vocabulary(original, [row, dict(row, write="Other")]), original)
        self.assertEqual(clean(original, passthrough)[0], original)

    def test_protection(self):
        def destructive(*args):
            self.fail("Should not call command cleanup")
        for text in ("That's very very important.", "Type the words new paragraph.",
                     "It says ‘new line’ here.", "I need bulleted formatting.", "She said scratch that.", "Take the bullet train.",
                     "We traveled by bullet train. Next bullet call Pat."):
            self.assertEqual(clean(text, destructive)[0], text)

    def test_keep_qualifiers(self):
        text = "Please pick up figs, oats, jam. Definitely need tea and a jar of honey."
        self.assertIn("- Definitely need tea", layout(text))
        for text in ("I think we might need like five more.", "I like the blue one.",
                     "I might be wrong, but I don't think so."):
            self.assertEqual(clean(text, passthrough)[0], text)
        self.assertEqual(clean("I could just, like, be walking.", passthrough)[0],
                         "I could just be walking.")

    def test_ordinal_markers(self):
        self.assertEqual(layout("Number 1, test. Number 2, verify."), "1. Test.\n2. Verify.")
        self.assertTrue(layout("First, go. Second, stop. Third, listen. Fourth, jump. Fifth, look. "
                               "Sixth, wait.").endswith("\n6. Wait."))

    def test_layout_cannot_rewrite(self):
        for out in ("I agree.", "I don't agree to pay 25%.", "1. I agree.\n2. Pay 2.5%."):
            source = "I don't agree to pay 2.5%."
            with patch("fidelity.improve", return_value=out):
                self.assertEqual(layout(source), source)
