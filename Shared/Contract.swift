import AudioToolbox
import Foundation

/// The message contract between the keyboard and the Transcription AU extension it hosts.
/// The component codes repeat the ones in the extension's Info.plist, which cannot read code.
nonisolated enum TranscriptionAUContract {
    static let messageChannelName: String = {
        if let id = Bundle.main.object(forInfoDictionaryKey: "VoiceMillBaseID") as? String,
           !id.isEmpty, !id.hasPrefix("$(") {
            return id + ".transcription-au"
        }
        return "org.example.voicemill.transcription-au"
    }()

    static var componentDescription: AudioComponentDescription {
        AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: fourCharacterCode("vmst"),
            componentManufacturer: fourCharacterCode("VMil"),
            componentFlags: 0,
            componentFlagsMask: 0
        )
    }

    private static func fourCharacterCode(_ code: String) -> FourCharCode {
        code.utf8.reduce(0) { ($0 << 8) | FourCharCode($1) }
    }
}
