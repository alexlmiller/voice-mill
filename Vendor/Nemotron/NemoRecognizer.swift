// Adapted for Voice Mill from mattt/AnySpeechRecognizer 5d78eda (Apache-2.0).
import Accelerate
import Foundation

/// A recognized token with absolute sample times since the first appended sample.
struct NemoToken: Sendable, Equatable {
    var id: Int
    var piece: String
    var startSample: Int
    var endSample: Int
    var probability: Float
}

/// Tokens that one call to ``NemoRecognizer/process(finalizeThrough:endOfInput:)`` produced.
struct NemoUpdate: Sendable, Equatable {
    /// Tokens committed by this call. Committed tokens are final and never repeat.
    var committed: [NemoToken] = []
    /// The complete uncommitted hypothesis. It replaces the volatile tokens of earlier updates.
    var volatile: [NemoToken] = []
    /// Results before this sample are final.
    var committedThroughSample: Int
}
