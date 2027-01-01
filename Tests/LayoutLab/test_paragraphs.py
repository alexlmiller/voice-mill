import unittest

from paragraphs import paragraph


class ParagraphTests(unittest.TestCase):
    def test_request_then_commitment(self):
        context = "The demo is ready. Both cameras work."
        request = "Would you review the footage? The link expires tomorrow."
        plan = "I can send a fresh one on Friday."
        self.assertEqual(paragraph(" ".join([context, request, plan])),
                         "\n\n".join([context, request, plan]))

    def test_story(self):
        story = "The tire went flat. I walked the bike back."
        end = "I’ll take the bus tonight."
        self.assertEqual(paragraph(story + " " + end), story + "\n\n" + end)

    def test_explicit_pivot(self):
        self.assertEqual(paragraph("Thanks! Separately, who has the file? Please send it."),
                         "Thanks!\n\nSeparately, who has the file? Please send it.")

    def test_leave_alone(self):
        for original in [
            "", "Meet Dr. West. Can you stay?", "One. Two.\nPlease call.",
            "We tried. No luck.\rPlease help.", "One. Two.\u2028Please help.",
            "Plans are set. Can we go? We can leave now.",
            'She said, "All right. I agree. Please send it."',
            "Look at v2.1. Read it again. It seems fine.",
        ]:
            self.assertEqual(paragraph(original), original)

    def test_preserve_spacing(self):
        text = "  I agree.\tYes!  Please proofread it.  "
        result = "  I agree.\tYes!\n\nPlease proofread it.  "
        self.assertEqual(paragraph(text), result)
        self.assertEqual(paragraph(result), result)


if __name__ == "__main__":
    unittest.main()
