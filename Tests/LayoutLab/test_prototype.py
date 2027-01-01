import unittest

from projection import project
from prototype import stages


class PrototypeTests(unittest.TestCase):
    def test_repeated_tasks(self):
        text = ("Here's the plan. First, we need to order the cable. for the camera "
                "We need to check the spare. batteries. We need to find the tripod. "
                "And we need to call the venue. After that we can talk about lighting. as well.")
        self.assertEqual(stages(text)[-1],
                         "Here's the plan:\n1. We need to order the cable for the camera."
                         "\n2. We need to check the spare batteries.\n3. We need to find the tripod."
                         "\n4. We need to call the venue.\n\nAfter that we can talk about lighting as well.")

    def test_leave_alone(self):
        for text in [
            "I need to think. I need to know why. I need to understand.",
            "First, I need to explain why I need to go. I need to leave.",
            "First, I need to read. I need to prepare. I need to think. Is it too late?",
            "I have a list. Red, white and blue.",
            "By the way, see example.com. for the details on that.",
            "First, we need to go.\nSecond, we need to return.",
        ]:
            self.assertEqual(stages(text)[1], text)

    def test_mixed_markers(self):
        ambiguous = "First, I need to eat. Second, I need to pack. I need to leave."
        self.assertEqual(stages(ambiguous)[-1], ambiguous)
        self.assertEqual(stages("First, I need to eat, I need to pack. I need to leave.")[-1],
                         "1. I need to eat.\n2. I need to pack.\n3. I need to leave.")

    def test_comma_items(self):
        self.assertEqual(stages("Here's the list. Wool socks, hiking boots, dry towels.")[-1],
                         "Here's the list:\n- Wool socks.\n- Hiking boots.\n- Dry towels.")
        self.assertEqual(stages("Here's the list. Wool socks, hiking boots, dry towels. Thanks.")[-1],
                         "Here's the list:\n- Wool socks.\n- Hiking boots.\n- Dry towels.\n\nThanks.")

    def test_projection(self):
        text = "We need to leave early today the train is full and we have to stand."
        proposed = text.replace("today the", "today. The")
        self.assertEqual(project(text, proposed), proposed)
        self.assertEqual(project(text, proposed.replace("train", "bus")), text)
        self.assertEqual(project(text, None), text)
