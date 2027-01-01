import unittest

from benchmark import candidate, repairs, preserves_words


class BenchmarkTests(unittest.TestCase):
    def test_command(self):
        self.assertEqual(repairs("Send it period. Next step.\n\nDone."), "Send it. Next step.\n\nDone.")
        self.assertEqual(repairs("End of the period. Next up."), "End of the period. Next up.")

    def test_restart(self):
        self.assertEqual(repairs("I spoke to Jan and Pat about sorry, not Pat Lee. I spoke to Jan and Lee today."),
                         "I spoke to Jan and Lee today.")
        text = "I want to go to the bank at 5 o'clock. Actually no, I want to go to the bank at 6 o'clock."
        self.assertEqual(repairs(text), "I want to go to the bank at 6 o'clock.")
        changed = text.replace("bank at 6", "park at 6")
        self.assertEqual(repairs(changed), changed)

    def test_numeric_guard(self):
        self.assertTrue(preserves_words("Check. Send.", "1. Check.\n2. Send."))
        self.assertFalse(preserves_words("Check. Send.", "1. Check.\n3. Send."))
        self.assertFalse(preserves_words("A 2.5% return.", "A 2-5% return."))
        self.assertFalse(preserves_words("Pay $9.", "Pay 9."))
        self.assertFalse(preserves_words("1. Check. 2. Send.", "Check. Send."))

    def test_model(self):
        def fake(mode, text):
            return text if mode == "commands" else "Six."

        for method in ["Rules", "Apple", "Hybrid"]:
            self.assertEqual(candidate(method, "Six.\nSeven.", fake, str.strip),
                             ("Six.\nSeven.", "explicit"))
        self.assertEqual(candidate("Apple", "Five.", fake, str.strip), ("Five.", "rejected"))
        self.assertEqual(candidate("Hybrid", "Five.", fake, str.strip), ("Five.", "rules"))
        self.assertEqual(candidate("Apple", "six", fake, str.strip), ("Six.", "accepted"))

    def test_hybrid_targets_one_block(self):
        passage = " ".join(["One"] * 55)
        source = "Opening.\n\n" + passage + "\n\nClosing."

        def fake(mode, text):
            if mode == "commands":
                return text
            self.assertEqual(text, passage)
            return text + "."

        self.assertEqual(candidate("Hybrid", "original", fake, lambda _: source),
                         (source.replace(passage, passage + "."), "accepted"))
