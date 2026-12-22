import Foundation

// Optional. Supply only the public key from your own Mac reader via .local/personal.xcconfig.
enum ReviewRecipient {
  #if VOICE_MILL_PERSONAL
    static let base64: String = {
      if let key = Bundle.main.object(forInfoDictionaryKey: "VoiceMillReportRecipient") as? String,
        !key.isEmpty, !key.hasPrefix("$(")
      {
        return key
      }
      return ""
    }()
  #else
    static let base64 = ""
  #endif
}
