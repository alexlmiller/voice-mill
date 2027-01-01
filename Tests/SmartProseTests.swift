import Foundation

@main
struct SmartProseTests {
  static func main() throws {
    func check(_ input: String, _ expected: String) {
      let punctuated = SmartProse.apply(input, paragraphs: false)
      let output = SmartProse.apply(punctuated, paragraphs: true)
      precondition(output == expected, "\(input) -> \(output)")
      precondition(SmartProse.apply(input, paragraphs: true) == output, input)
      precondition(SmartProse.apply(output, paragraphs: true) == output, output)
      precondition(!punctuated.contains("\n") || punctuated == input)
    }

    let scene = "The editor is ready for review. Both projects load now."
    check(scene + " Could you check the export. The link expires soon. I can resend it tomorrow.",
      scene + "\n\nCould you check the export? The link expires soon.\n\nI can resend it tomorrow.")
    check("Hey Sam, looking forward to the trip. Do you have a ride. Should I call a cab? Talk to you soon.",
      "Hey Sam,\n\nLooking forward to the trip. Do you have a ride? Should I call a cab?\n\nTalk to you soon.")
    check("Thanks for the help. Separately, we need more labels.",
      "Thanks for the help.\n\nSeparately, we need more labels.")
    let setup = "We laid out all the patterns for the new windows on a big table by the back door."
    check(setup + " For example this small pane can slide open.",
      setup + "\n\nFor example, this small pane can slide open.")
    check(setup + " And then even if it's raining, do we take the train or do we walk.",
      setup + "\n\nAnd then even if it's raining, do we take the train, or do we walk?")
    check("If we set the scale to 90% the whole page fits but the letters are tiny.",
      "If we set the scale to 90%, the whole page fits, but the letters are tiny.")
    check("I can swim but I need a break but we can keep going.",
      "I can swim, but I need a break, but we can keep going.")
    check("When you get to the corner you’ll see a sign.", "When you get to the corner, you’ll see a sign.")
    check("We spent the whole day traveling. through the mountains. with friends.",
      "We spent the whole day traveling through the mountains with friends.")
    check("The store had the best. selection.", "The store had the best selection.")
    check("We read all the comments on the back of the form from the new volunteers and I realized a page was missing.",
      "We read all the comments on the back of the form from the new volunteers. And I realized a page was missing.")
    for text in [
      "", "okay.\nnew paragraph", "Already done.\r\n\r\nPlease check.", "Hello.\u{2028}How are you.",
      "What did you say? Can you repeat it?", "I'm not sure if we should go.",
      "I asked, ‘Do we have tea.’", "They said \"what a day.\"", "I said 'do you know.'",
      "She had nothing but the tools she needed.", "I like coffee but not tea.",
      "Meet Dr. Baker. Can you send the address.", "If you think we should wait, tell me.",
      "If you ask whether I can swim the answer is yes.", "I can. Just wait.",
      "run build --all", "do you use example.com.", "contact team@example.org", "view /usr/log",
      "blue", "is still pending", "do you use myVariable.", "myVariable", "my_field", "how much for `value`.", "Is that $2.19 or $4.99?",
      "- first\n- second", "1. hello. 2. goodbye.", "Do we have tea? Can we have some?",
    ] { check(text, text) }
    print("Smart prose checks passed")
  }
}
