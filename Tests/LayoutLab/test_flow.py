import re
import unittest

from flow import flow
import lab
from rules_v2 import improve


class FlowTests(unittest.TestCase):
    def test_pivot(self):
        lead = "We laid out all the patterns for the new windows on a big table by the back door."
        for text, expected in [
            ("For instance this small pane can slide open.", "For instance, this small pane can slide open."),
            ("The only exception is upstairs.", "The only exception is upstairs."),
            ("And then if the wind picks up, should we close it or should we leave it.",
             "And then if the wind picks up, should we close it, or should we leave it?"),
        ]:
            self.assertEqual(flow(lead + " " + text), lead + "\n\n" + expected)

    def test_observation(self):
        first = "We read through all the comments on the back of the form from the new volunteers"
        second = "I realized a page was missing."
        self.assertEqual(flow(first + " and " + second), first + ". And " + second)

    def test_fragments(self):
        self.assertEqual(flow("looking at the chart, we have the worst. score."),
                         "Looking at the chart, we have the worst score.")
        self.assertEqual(flow("Do we have tea.\r\nYes.\n\ncan you find it."),
                         "Do we have tea?\r\nYes.\n\nCan you find it?")

    def test_list_closing(self):
        items = "Need:\n- paint\n- brushes\n\n"
        self.assertEqual(flow(items + "They have the biggest. range."),
                         items + "They have the biggest range.")

    def test_protected(self):
        for text in [
            "However many arrive, we can help.", "I wonder if we should go.", "Do we have tea? Can we have some?",
            'We said "Do you agree."', '“First line\nwhy do we care.”',
            "Plans:\n1. see the view.\n2. take pictures.",
            "List:\n- however many.\n- something else.", "send to a@example.org",
            "Do we need 3.14? It's $2.19.", "read /opt/bin",
            "See Dr. Lake. Should we wait.", "whatIsThis", "call api.example.com",
        ]:
            self.assertEqual(flow(text), text)

    def test_invariants(self):
        for row in lab.cases():
            text = improve(" ".join(row["parts"]))
            result = flow(text)
            self.assertEqual(re.findall(r"\w+", text.lower()), re.findall(r"\w+", result.lower()))
            self.assertEqual(result, flow(result))


if __name__ == "__main__":
    unittest.main()
