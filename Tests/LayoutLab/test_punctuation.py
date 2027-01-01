import unittest

from punctuation import punctuate


class PunctuationTests(unittest.TestCase):
    def test_clauses(self):
        for raw, expected in [
            ("When we finish the report we can leave.", "When we finish the report, we can leave."),
            ("If I dim the screen to 40% I can see but then I can't read.",
             "If I dim the screen to 40%, I can see, but then I can't read."),
            ("If we set the zoom to 90% the whole page fits but the letters are tiny.",
             "If we set the zoom to 90%, the whole page fits, but the letters are tiny."),
            ("When you get to the corner you’ll see a sign.",
             "When you get to the corner, you’ll see a sign."),
            ("It is late but my train is delayed.", "It is late, but my train is delayed."),
            ("For example a cat.  By the way are you home?",
             "For example, a cat.  By the way, are you home?"),
        ]:
            self.assertEqual(punctuate(raw), expected)
            self.assertEqual(punctuate(expected), expected)

    def test_protected(self):
        for text in [
            "I said “By the way what time is it?”", "For example run build --all.",
            "For example show me example.com.", "For example write myVar.",
            "For example write a_b.", "For example say `if we win we can go`.",
            "By the way, it works.", "If you think we should wait, tell me.",
            "If you ask whether I can swim the answer is yes.",
            "We had nothing but the tools we needed.",
            "I like coffee but not tea.", "When I open it back up, the title is there.",
            "We went slowly but surely.", "I want to know when you go.",
        ]:
            self.assertEqual(punctuate(text), text)

    def test_layout(self):
        raw = "For example a/b.\r\n\r\nBy the way it works.\n"
        self.assertEqual(punctuate(raw), raw.replace("way it", "way, it"))


if __name__ == "__main__":
    unittest.main()
