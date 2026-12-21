// Adapted for Voice Mill from mattt/AnySpeechRecognizer 5d78eda (Apache-2.0).
import Foundation

/// The tensor contract of a Nemo TDT model.
struct NemoModelDescription: Sendable, Equatable {
    /// The audio samples in one encoder window, 15 seconds for the published encoder.
    /// ``CoreMLNemoEngine`` derives the window from the encoder it loads.
    var windowSamples = 240_000
    /// The mel bins per frame.
    var melBinCount = 128
    /// The mel frames in one encoder window.
    var melFrameCount = 1501
    /// The encoder frames in one encoder window.
    var encoderFrameCount = 188
    /// The audio samples per encoder frame.
    var samplesPerEncoderFrame = 1280
    var encoderHiddenSize = 1024
    var decoderHiddenSize = 640
    var decoderLayerCount = 2
    /// The token count before the blank token.
    var vocabularySize = 8192
    /// Encoder frames to advance for each duration class of the joint network.
    var durations = [0, 1, 2, 3, 4]

    /// Nemo TDT 0.6B v3 and models with the same contract.
    static let v3 = NemoModelDescription()
    /// Nemo Unified EN 0.6B: an RNN-T model with 1,024 tokens. Its joint decision always
    /// reports duration class 0, so a token keeps the frame and only a blank advances it.
    static let unified = NemoModelDescription(vocabularySize: 1024, durations: [0])

    /// The blank token, which also starts the prediction network.
    var blankID: Int { vocabularySize }
    /// Encoder frames whose audio fits completely in one window.
    var windowFrames: Int { windowSamples / samplesPerEncoderFrame }

    /// The same model with an encoder for a different fixed window.
    ///
    /// The window follows from the encoder's mel input length: `melFrameCount - 1` hops of
    /// ``NemoMelFrontend/hopLength`` samples, as the mel frontend centers its frames.
    func withEncoderWindow(melFrameCount: Int, encoderFrameCount: Int) -> Self {
        var model = self
        model.melFrameCount = melFrameCount
        model.encoderFrameCount = encoderFrameCount
        model.windowSamples = (melFrameCount - 1) * NemoMelFrontend.hopLength
        return model
    }
    /// The LSTM values in each of the hidden and cell states.
    var decoderStateSize: Int { decoderLayerCount * decoderHiddenSize }
}

/// The LSTM state of the prediction network.
struct NemoDecoderState: Sendable, Equatable {
    /// The hidden state, `[layers × hidden]`.
    var hidden: [Float]
    /// The cell state, `[layers × hidden]`.
    var cell: [Float]

    /// A zero state for a model.
    init(zeroFor model: NemoModelDescription) {
        hidden = [Float](repeating: 0, count: model.decoderStateSize)
        cell = hidden
    }
}

/// Encoder features for one window, stored frame by frame.
struct NemoEncoderOutput: Sendable {
    /// The features, `[frameCount × hiddenSize]`.
    var features: [Float]
    var hiddenSize: Int
    /// The frames in `features`.
    var frameCount: Int
    /// The frames that the encoder reports as valid.
    var validFrameCount: Int

    init(hiddenSize: Int, frameCount: Int) {
        features = [Float](repeating: 0, count: hiddenSize * frameCount)
        self.hiddenSize = hiddenSize
        self.frameCount = frameCount
        validFrameCount = 0
    }

    func withFrame<Result>(
        _ index: Int, _ body: (UnsafeBufferPointer<Float>) throws -> Result
    ) rethrows -> Result {
        precondition(index >= 0 && index < frameCount)
        return try features.withUnsafeBufferPointer {
            try body(
                UnsafeBufferPointer(rebasing: $0[(index * hiddenSize)..<((index + 1) * hiddenSize)])
            )
        }
    }
}

/// The greedy decision of the joint network for one encoder frame.
struct NemoJointDecision: Sendable, Equatable {
    /// The most likely token, or the blank token.
    var token: Int
    /// The probability of `token` over the vocabulary and blank, in `0...1`.
    var probability: Float
    /// The encoder frames to advance.
    var duration: Int
}

/// Runs the prediction and joint networks of a transducer, which greedy decoding needs.
///
/// Implementations convert their outputs to plain Swift values, so the decoder does not
/// depend on a framework's tensor types. An engine that produces raw logits takes the
/// argmax of the token and duration logits and a softmax probability for the token.
/// A transducer without durations, such as an RNN-T model, reports duration 0 for every
/// token and lists `[0]` as its durations. An engine can keep reusable buffers, so one owner
/// uses it at a time.
protocol NemoTransducer: AnyObject {
    var model: NemoModelDescription { get }

    /// Advances the prediction network by one token.
    ///
    /// - Parameters:
    ///   - token: The previous token, or the blank token to start.
    ///   - state: The LSTM state before `token`; receives the state after it.
    ///   - output: Receives the prediction network output, `decoderHiddenSize` values.
    func predict(token: Int, state: inout NemoDecoderState, output: inout [Float]) throws

    /// Evaluates the joint network for one encoder frame and prediction network output.
    func joint(
        encoderFrame: UnsafeBufferPointer<Float>, decoderOutput: UnsafeBufferPointer<Float>
    ) throws -> NemoJointDecision
}
