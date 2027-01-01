import Foundation

@main
enum SmartListsTests {
  static func main() {
    func check(_ input: String, _ expected: String) {
      let actual = SmartLists.apply(input)
      precondition(actual == expected, "Expected \(expected), got \(actual) for \(input)")
      precondition(SmartLists.apply(actual) == actual, "Changed on a second pass")
    }

    check(
      "Here's the plan. First, dry the clay. Allow an hour. Second, paint it. Third, seal it. Thanks.",
      "Here's the plan:\n1. Dry the clay. Allow an hour.\n2. Paint it.\n3. Seal it.\n\nThanks.")
    check("Packing: Number one, iPhone charger. Number two, USB cable.",
          "Packing:\n1. iPhone charger.\n2. USB cable.")
    check("Number 1, prep. Number 2, check. Number 3, send.", "1. Prep.\n2. Check.\n3. Send.")
    check("First measure. Second cut. Third sand.", "1. Measure.\n2. Cut.\n3. Sand.")
    check("First, measure. Second, cut. Third, sand. Fourth, wipe. Fifth, apply oil. Sixth, wait.",
          "1. Measure.\n2. Cut.\n3. Sand.\n4. Wipe.\n5. Apply oil.\n6. Wait.")
    check("There are two steps. First wash it. Second let it dry. Let me know if it works.",
          "There are two steps:\n1. Wash it.\n2. Let it dry.\n\nLet me know if it works.")
    check("I have two questions about the show. Can I sit? Is there an elevator? Thanks for checking.",
          "I have two questions about the show:\n- Can I sit?\n- Is there an elevator?\n\nThanks for checking.")
    check("Here are three tasks. Check the floor. Find the key. Open the door. Can you help?",
          "Here are three tasks:\n- Check the floor.\n- Find the key.\n- Open the door.\n\nCan you help?")
    check("Here is the list. Blue fabric, large scissors, thin thread.",
          "Here is the list:\n- Blue fabric\n- Large scissors\n- Thin thread.")
    check("We have two options. The first is $15.50 each. The other costs $17. Let me know.",
          "We have two options:\n- The first is $15.50 each.\n- The other costs $17.\n\nLet me know.")
    check("There are 2 choices. One is 9.99 a pound. Another is 8 per pound.",
          "There are 2 choices:\n- One is 9.99 a pound.\n- Another is 8 per pound.")
    check("Please buy milk, jam, and oats. Definitely need beans and a bag of peas.",
          "Please buy:\n- Milk\n- Jam\n- Oats\n- Definitely need beans\n- A bag of peas")
    check("Groceries, we need fruit. Ideally fresh. I think we need cheese. We need soup. See you soon.",
          "Groceries:\n- We need fruit. Ideally fresh.\n- I think we need cheese.\n- We need soup.\n\nSee you soon.")
    check("The hall opens soon, so I number 1 want to set up the chairs. I want to count tickets and I also want to get change. After that we can relax.",
          "The hall opens soon:\n1. I want to set up the chairs.\n2. I want to count tickets.\n3. I also want to get change.\n\nAfter that we can relax.")
    check("First, I need to check the lights I need to test the stage. And I need to call the band. Once I finish we can open.",
          "1. I need to check the lights.\n2. I need to test the stage.\n3. I need to call the band.\n\nOnce I finish we can open.")

    check("I number one want to pack. I need to drive and I want to park. Then, of course, I'm also going to need to rest. For now.",
          "1. I want to pack.\n2. I need to drive.\n3. I want to park.\n4. Then, of course, I'm also going to need to rest for now.")

    for text in [
      "I have two tasks. I need to drive. I want to walk. I want to jog.",
      "We have two options. Walk 2 a day. Run 3 a day.",
      "", "First place wins. Second place ties. Third place loses.",
      "Here's a new list. First, save it. Third, send it.",
      "First, look. Second, listen. Maybe later.",
      "Number one thing to do is go outside.",
      "First, run.\nSecond, jump.", "First, run.\rSecond, jump.",
      "She said “First, run. Second, jump.”", "She said 'First, run. Second, jump.'",
      "I need a list. Please call Dr. Lee. Tell him. Come back.",
      "The number one thing I want to do is buy a pair of boots.",
      "We have two choices. Take a taxi. Walk home.",
      "We have two choices. Take bus 2. Take bus 4.",
      "Please buy rice, potatoes and peas.", "Please buy milk, jam, and oats. Need beans, too.",
      "I need to think. I need to talk. I need to wait.",
      "First, I need to know what I need to sign. I need to ask.",
      "I want to stay and I want to leave.", "I have three things to do. Get up. Drive.",
      "First, run. Second, check the results at https://example.org.",
    ] {
      check(text, text)
    }
    print("Smart list formatting checks passed")
  }
}
