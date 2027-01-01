import Foundation

@main
struct MeetingReviewTests {
  static func main() throws {
    let first = MeetingTurn(speaker: "Speaker 1", start: 0, end: 3, text: "Ready?", track: 0)
    let second = MeetingTurn(speaker: "Me", start: 4, end: 5, text: "Yes.", track: 1)
    let third = MeetingTurn(speaker: "Speaker 1", start: 65, end: 70, text: "Thanks.", track: 0)
    var review = MeetingReview([third, first, second])
    precondition(review.speakers == ["Speaker 1", "Me"])
    review.names["Speaker 1"] = " Casey "
    precondition(
      review.transcript == """
        [00:00] Casey: Ready?
        [00:04] Me: Yes.
        [01:05] Casey: Thanks.
        """)
    review.split(third.id)
    review.names["Speaker 2"] = "Robin"
    precondition(review.turns.map(\.track) == [0, 1, 0])
    precondition(
      review.transcript == """
        [00:00] Casey: Ready?
        [00:04] Me: Yes.
        [01:05] Robin: Thanks.
        """)
    review.names["Speaker 2"] = "  "
    precondition(review.name("Speaker 2") == "Speaker 2")
    precondition(MeetingReview([first]).name(first.speaker) == "Speaker 1")
    let legacy = review.transcript
    let imported = MeetingReview(transcript: legacy)
    precondition(imported?.transcript == legacy)
    precondition(imported == MeetingReview(transcript: legacy))
    precondition(Set(imported!.turns.map(\.id)).count == 3)
    precondition(MeetingReview(transcript: "[105:12] Pat: Time: noon")?.turns.first?.start == 6312)
    precondition(MeetingReview(transcript: legacy + "\nMalformed") == nil)
    review.merge("Speaker 2", into: "Speaker 1")
    precondition(review.speakers == ["Speaker 1", "Me"])
    precondition(review.turns[2].speaker == "Speaker 1")
    precondition(review.names["Speaker 2"] == nil)
    review.turns[2].text = "Another line.\nThanks!"
    let data = try JSONEncoder().encode(review)
    let decoded = try JSONDecoder().decode(MeetingReview.self, from: data)
    precondition(decoded == review && decoded.transcript == review.transcript)
    print("Meeting speaker assignment, chronological copy and meeting-local names passed")
  }
}
