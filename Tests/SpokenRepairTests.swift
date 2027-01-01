import Foundation

@main
struct SpokenRepairTests {
  static func main() {
    for (original, expected) in [
      ("Meet me at three, actually make it four.", "Meet me at four."),
      ("Let's meet at 2, actually make it 3:30.", "Let's meet at 3:30."),
      ("Meet at 3, wait, no, 4.", "Meet at 4."),
      ("Meet at 3 make it 4", "Meet at 4"),
      ("Let's meet on Friday, sorry, Saturday.", "Let's meet on Saturday."),
      ("Friday sorry Saturday", "Saturday"),
      ("Book the table for six, make that eight.", "Book the table for eight."),
      ("We need three boxes, actually make it five, and two bags.", "We need five boxes and two bags."),
      ("Bring 3 tickets, make that 4 tickets!", "Bring 4 tickets!"),
      ("👋 Can we meet by 3:45, I mean 4 pm?", "👋 Can we meet by 4 pm?"),
    ] {
      let result = SpokenRepair.apply(original)
      precondition(result == expected, "\(original) -> \(result)")
      precondition(SpokenRepair.apply(result) == result)
    }
    for text in [
      "If you miss Friday, make it Saturday.", "If you miss the bus at 3, make it 4.",
      "Unless we finish by 2, make it 3.", "Send the draft to Kim, I mean Jo.",
      "The address is 12 Main Street, actually make it 14 Main Street.",
      "Do you know the answer?", "What kind of soup should I order?", "I'm sorry for the delay.",
      "Can we meet tomorrow instead?", "Would you rather go on Monday?", "Can we make it on time?",
      "Don't meet at three, make it four.", "Not Friday, sorry Saturday.",
      "We need three boxes, actually make it five bags.", "Bring 3 tickets, make that 1.",
      "No meetings on Friday, sorry Saturday.", "I cannot meet at 3, make it 4.",
      "Monday, Tuesday, sorry Wednesday.", "Meet on Friday and Monday, make that Tuesday.",
      "Bring 3 tickets, make that 4,", "Meet at 2, make that 3.50.", "Meet at 2, make that 3:99.", "Meet at 2, make that 3 Main Street.",
      "Meet at 2, make that 3, sorry, 4.", "We need 2, 3, make it 4.", "Mix 3.5, make that 4.",
      "Bring 2 boxes, make it 4, 5 or 6.", "Meet at 3, make it 4 days later.",
      "Meet at three, actually\nmake it four.", "Meet at 3, make it 4. Keep both.",
      "Meet on Friday, sorry about Saturday.", "Meet on Friday or Monday, sorry Saturday.",
      "“Meet at 2, make it 3.”", "Use 'meet at 2, make it 3.'", "Type meet at 2, make it 3.",
      "Open https://example.com at 2, make that 3.", "`at 2, make it 3`",
      "Meet at 2 pm, actually make it 3.", "Meet at 3, make it -4.", "",
    ] {
      precondition(SpokenRepair.apply(text) == text, text)
    }
    print("Spoken repair tests passed.")
  }
}
