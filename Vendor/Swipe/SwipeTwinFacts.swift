import Foundation

/// What the typing language's own data says about a spelling, for weighing a word against a
/// doubled-letter twin (`SwipeWordDecoder`): how often people write it, from the context model, as
/// a natural log.
struct SwipeTwinFacts: Equatable {
    let logFrequency: Double

    init(logFrequency: Double) {
        self.logFrequency = logFrequency
    }
}
