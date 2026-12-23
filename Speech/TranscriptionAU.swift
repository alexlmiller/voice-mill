import AVFoundation
import AudioToolbox

/// An Audio Unit that renders no audio: the keyboard hosts it for its message channel, which
/// runs dictation in this extension's process.
final class TranscriptionAU: AUAudioUnit {
    // Share one recognizer across all AU connections in the speech extension so
    // multiple keyboard instances never load duplicate Core ML models in RAM.
    private static let sharedRecognizer = TranscriptionRecognizer(
        resources: Bundle(for: TranscriptionAU.self)
    )
    private static let memoryPressure: DispatchSourceMemoryPressure = {
        let source = DispatchSource.makeMemoryPressureSource(
            eventMask: [.warning, .critical],
            queue: DispatchQueue.global(qos: .utility)
        )
        source.setEventHandler {
            Task { await sharedRecognizer.unload() }
        }
        source.resume()
        return source
    }()

    static func unloadSharedModels() async {
        await sharedRecognizer.unload()
    }

    private var inputBusArray: AUAudioUnitBusArray!
    private var outputBusArray: AUAudioUnitBusArray!
    private let dictationMessageChannel: TranscriptionAUMessageChannel

    override init(
        componentDescription: AudioComponentDescription,
        options: AudioComponentInstantiationOptions = []
    ) throws {
        _ = Self.memoryPressure
        dictationMessageChannel = TranscriptionAUMessageChannel(engine: Self.sharedRecognizer)
        try super.init(componentDescription: componentDescription, options: options)
        let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1)!
        inputBusArray = AUAudioUnitBusArray(
            audioUnit: self,
            busType: .input,
            busses: [try AUAudioUnitBus(format: format)]
        )
        outputBusArray = AUAudioUnitBusArray(
            audioUnit: self,
            busType: .output,
            busses: [try AUAudioUnitBus(format: format)]
        )
    }

    override var inputBusses: AUAudioUnitBusArray { inputBusArray }
    override var outputBusses: AUAudioUnitBusArray { outputBusArray }

    override var internalRenderBlock: AUInternalRenderBlock {
        { _, _, _, _, _, _, _ in kAudioUnitErr_NoConnection }
    }

    override func messageChannel(for channelName: String) -> any AUMessageChannel {
        guard channelName == TranscriptionAUContract.messageChannelName else {
            return super.messageChannel(for: channelName)
        }
        return dictationMessageChannel
    }
}
