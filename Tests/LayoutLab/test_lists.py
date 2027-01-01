import re
import unittest

import lab
from lists import format_lists


class ListTests(unittest.TestCase):
    def test_fixtures(self):
        for row in lab.cases():
            with self.subTest(case=row["id"]):
                text = " ".join(row["parts"])
                result = format_lists(text)
                if row["kind"] != "list":
                    self.assertEqual(result, text)
                    continue
                gaps = row["gaps"]
                style = "number" if "number" in gaps else "bullet"
                self.assertEqual(len(re.findall(r"(?m)^(?:- |\d+\. )", result)), gaps.count(style))
                self.assertTrue(result.endswith("\n\n" + " ".join(row["parts"][gaps.index("paragraph")+1:])))

    def test_sequence(self):
        self.assertEqual(format_lists("First, collect the logs. Be careful. Second, export the archive. "
                                      "Keep it private. Let me know when it's ready."),
                         "1. Collect the logs. Be careful.\n2. Export the archive. Keep it private."
                         "\n\nLet me know when it's ready.")
        self.assertEqual(format_lists("Setup: Number one, iCloud sync. Number two, HTTPS."),
                         "Setup:\n1. iCloud sync.\n2. HTTPS.")

    def test_questions(self):
        self.assertEqual(format_lists("Here are two questions. Can you swim? Can you run? Thanks."),
                         "Here are two questions:\n- Can you swim?\n- Can you run?\n\nThanks.")

    def test_abstain(self):
        for text in (
            "Please fix bulleted formatting and the second bullet point.",
            "There are two things to buy. Flour, milk and eggs.",
            "I have three tasks. Review. Approve.",
            "First place is yours. Second place is mine.",
            "First, call. Third, write.",
            "First, look. Second, listen. Maybe later.",
            "First, look.\nSecond, listen.",
            "She wrote “First, look. Second, listen.”",
            "I have two questions. Ask Dr. Hall first. Is this right?",
        ):
            self.assertEqual(format_lists(text), text)


if __name__ == "__main__":
    unittest.main()
