import Foundation

@main
struct MeetingReviewTests {
  static func main() {
    let first = MeetingTurn(speaker: "Speaker 1", start: 0, end: 3, text: "Ready?", track: 0)
    let second = MeetingTurn(speaker: "Me", start: 4, end: 5, text: "Yes.", track: 1)
    let third = MeetingTurn(speaker: "Speaker 1", start: 65, end: 70, text: "Thanks.", track: 0)
    var review = MeetingReview([third, first, second])
    precondition(review.speakers == ["Speaker 1", "Me"])
    review.names["Speaker 1"] = " Casey "
    precondition(review.transcript == """
      [00:00] Casey: Ready?
      [00:04] Me: Yes.
      [01:05] Casey: Thanks.
      """)
    review.split(third.id)
    review.names["Speaker 2"] = "Robin"
    precondition(review.turns.map(\.track) == [0, 1, 0])
    precondition(review.transcript == """
      [00:00] Casey: Ready?
      [00:04] Me: Yes.
      [01:05] Robin: Thanks.
      """)
    review.names["Speaker 2"] = "  "
    precondition(review.name("Speaker 2") == "Speaker 2")
    precondition(MeetingReview([first]).name(first.speaker) == "Speaker 1")
    print("Meeting speaker assignment, chronological copy and meeting-local names passed")
  }
}
