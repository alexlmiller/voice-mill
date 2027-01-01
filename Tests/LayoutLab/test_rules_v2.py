import unittest

from rules_v2 import improve


class RulesTests(unittest.TestCase):
    def test_intents(self):
        text = ("The studio opens early, so I number 1 want to unlock the doors. "
                "I want to call the caterer and I also want to test the lights. "
                "After that we can relax.")
        self.assertEqual(improve(text), "The studio opens early:\n1. I want to unlock the doors.\n"
                         "2. I want to call the caterer.\n3. I also want to test the lights."
                         "\n\nAfter that we can relax.")

    def test_shopping(self):
        self.assertEqual(improve("Please buy oats, figs, and jam. Also need tea and a carton of milk."),
                         "Please buy:\n- Oats\n- Figs\n- Jam\n- Tea\n- A carton of milk")
        self.assertEqual(improve("Groceries, I need oil. Preferably olive oil. We need pasta. "
                                 "We need bread. See you soon."),
                         "Groceries:\n- I need oil. Preferably olive oil.\n- We need pasta."
                         "\n- We need bread.\n\nSee you soon.")

    def test_prices(self):
        text = "There are two options. Local is 7.25 each. Online is 6 each. Let me know."
        self.assertEqual(improve(text), "There are two options:\n- Local is 7.25 each.\n"
                         "- Online is 6 each.\n\nLet me know.")

    def test_prose(self):
        text = "Hello Sam, glad you're coming. Can you bring a jacket? Talk to you soon."
        self.assertEqual(improve(text), "Hello Sam,\n\nGlad you're coming. Can you bring a jacket?"
                         "\n\nTalk to you soon.")
        text = "The last time I got on a bus I was headed. through the mountains to the coast. But things changed."
        self.assertEqual(improve(text), text.replace("headed.", "headed").replace(" But", "\n\nBut"))

    def test_abstain(self):
        for text in ("Please buy ham, milk, onions. Need tomatoes, too.",
                     "The number 1 thing I want to fix is the leak.",
                     "I want to stay and I want to leave.", "Buy pie, nuts and jam.",
                     "Please buy tea, jam, figs. Need to head home.",
                     "Go to https://example.org. with care and bring the documents.",
                     "Please check the manual.\nThen leave.",
                     "We have two choices. Take a taxi. Walk home."):
            self.assertEqual(improve(text), text)
