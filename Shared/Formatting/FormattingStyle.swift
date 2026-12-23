import Foundation

enum FormattingDepth: String, Codable, CaseIterable, Identifiable, Sendable {
  case smartClean
  case faithful
  case literal

  var id: String { rawValue }

  var title: String {
    switch self {
    case .smartClean: "Smart Clean"
    case .faithful: "Faithful"
    case .literal: "Literal"
    }
  }

  var subtitle: String {
    switch self {
    case .smartClean: "Cleans fillers, false starts, self-corrections, lists, and paragraphs on device."
    case .faithful: "Punctuation, casing, and paragraph breaks only — guarantees every spoken word stays intact."
    case .literal: "Spoken commands, dictionary replacements, snippets, and numbers only."
    }
  }
}

enum WritingTone: String, Codable, CaseIterable, Identifiable, Sendable {
  case formal
  case casual
  case veryCasual
  case technical

  var id: String { rawValue }

  var title: String {
    switch self {
    case .formal: "Formal"
    case .casual: "Casual"
    case .veryCasual: "Very Casual"
    case .technical: "Technical"
    }
  }

  var summary: String {
    switch self {
    case .formal: "Full capitalization, complete punctuation, and clean paragraphs."
    case .casual: "Natural phrasing; drops trailing periods on quick single-sentence messages."
    case .veryCasual: "Relaxed lowercase openings and minimal end punctuation for quick chats."
    case .technical: "Straight quotes, preserved identifiers/flags, crisp markdown lists and paragraphs."
    }
  }
}

enum AppCategory: String, Codable, CaseIterable, Identifiable, Sendable {
  case messaging
  case emailAndDocs
  case codeAndAI
  case other

  var id: String { rawValue }

  var title: String {
    switch self {
    case .messaging: "Messaging"
    case .emailAndDocs: "Email & Docs"
    case .codeAndAI: "Code & AI"
    case .other: "Other Apps"
    }
  }

  var symbol: String {
    switch self {
    case .messaging: "bubble.left.and.bubble.right"
    case .emailAndDocs: "doc.text"
    case .codeAndAI: "chevron.left.forwardslash.chevron.right"
    case .other: "macwindow"
    }
  }

  var examples: String {
    switch self {
    case .messaging: "Messages, Slack, Discord, WhatsApp, Teams"
    case .emailAndDocs: "Mail, Notes, Notion, Obsidian, Pages, Docs"
    case .codeAndAI: "Xcode, VS Code, Cursor, Terminal, Ghostty, Claude"
    case .other: "Browsers and all other text fields"
    }
  }
}

struct VoiceSnippet: Codable, Equatable, Identifiable, Sendable {
  var id = UUID()
  var trigger: String
  var expansion: String

  static let maxTriggerChars = 60
  static let maxExpansionChars = 4000
}

struct StyleProfile: Codable, Equatable, Sendable {
  var depth: FormattingDepth
  var tone: WritingTone
  var paragraphBreaks: Bool
  var autoLists: Bool
  var dropTrailingPeriodOnSingleSentence: Bool
  var straightQuotesOnly: Bool

  static let formalDefault = StyleProfile(
    depth: .smartClean,
    tone: .formal,
    paragraphBreaks: true,
    autoLists: true,
    dropTrailingPeriodOnSingleSentence: false,
    straightQuotesOnly: false
  )

  static let casualDefault = StyleProfile(
    depth: .smartClean,
    tone: .casual,
    paragraphBreaks: true,
    autoLists: true,
    dropTrailingPeriodOnSingleSentence: true,
    straightQuotesOnly: false
  )

  static let veryCasualDefault = StyleProfile(
    depth: .smartClean,
    tone: .veryCasual,
    paragraphBreaks: true,
    autoLists: false,
    dropTrailingPeriodOnSingleSentence: true,
    straightQuotesOnly: false
  )

  static let technicalDefault = StyleProfile(
    depth: .smartClean,
    tone: .technical,
    paragraphBreaks: true,
    autoLists: true,
    dropTrailingPeriodOnSingleSentence: false,
    straightQuotesOnly: true
  )

  static let literalDefault = StyleProfile(
    depth: .literal,
    tone: .formal,
    paragraphBreaks: false,
    autoLists: false,
    dropTrailingPeriodOnSingleSentence: false,
    straightQuotesOnly: false
  )

  static func preset(for category: AppCategory) -> StyleProfile {
    switch category {
    case .messaging: .casualDefault
    case .emailAndDocs: .formalDefault
    case .codeAndAI: .technicalDefault
    case .other: .formalDefault
    }
  }
}

struct StyleConfiguration: Codable, Equatable, Sendable {
  var categories: [String: StyleProfile] = [
    AppCategory.messaging.rawValue: .casualDefault,
    AppCategory.emailAndDocs.rawValue: .formalDefault,
    AppCategory.codeAndAI.rawValue: .technicalDefault,
    AppCategory.other.rawValue: .formalDefault,
  ]
  var appOverrides: [String: StyleProfile] = [:]
  var manualPreset: QuickStylePreset = .auto

  func profile(for category: AppCategory) -> StyleProfile {
    categories[category.rawValue] ?? .preset(for: category)
  }

  mutating func setProfile(_ profile: StyleProfile, for category: AppCategory) {
    categories[category.rawValue] = profile
  }
}

enum QuickStylePreset: String, Codable, CaseIterable, Identifiable, Sendable {
  case auto
  case formal
  case casual
  case technical
  case faithful
  case literal

  var id: String { rawValue }

  var title: String {
    switch self {
    case .auto: "Auto by App"
    case .formal: "Formal"
    case .casual: "Casual"
    case .technical: "Code & Technical"
    case .faithful: "Faithful (Verbatim)"
    case .literal: "Literal (Raw)"
    }
  }
}

struct CursorContext: Equatable, Sendable {
  var beforeCursor: String = ""
  var afterCursor: String = ""
  var selectedText: String = ""
  var appBundleID: String?
  var appName: String?
  var isEditable: Bool?
}

enum AppStyleRouter {
  private static let messagingBundles: Set<String> = [
    "com.apple.MobileSMS",
    "com.tinyspeck.slackmacgap",
    "com.hnc.Discord",
    "net.whatsapp.WhatsApp",
    "com.microsoft.teams2",
    "com.microsoft.teams",
    "ru.keepcoder.Telegram",
    "org.whispersystems.signal-desktop",
    "com.facebook.archon",
    "com.beeper.beeper",
  ]

  private static let emailAndDocsBundles: Set<String> = [
    "com.apple.mail",
    "com.apple.Notes",
    "com.apple.iWork.Pages",
    "com.apple.TextEdit",
    "notion.id",
    "md.obsidian",
    "com.microsoft.Word",
    "com.microsoft.Outlook",
    "com.mimestream.Mimestream",
    "com.readdle.SparkDesktop",
    "com.readdle.smartemail-Mac",
    "net.shinyfrog.bear",
    "com.lukilabs.lukiapp",
    "com.linear",
    "abnerworks.Typora",
    "com.ulyssesapp.mac",
  ]

  private static let codeAndAIBundles: Set<String> = [
    "com.apple.dt.Xcode",
    "com.microsoft.VSCode",
    "com.todesktop.230313mzl4w4u92",  // Cursor
    "dev.zed.Zed",
    "com.exafunction.windsurf",
    "com.apple.Terminal",
    "com.googlecode.iterm2",
    "com.mitchellh.ghostty",
    "dev.warp.Warp-Stable",
    "net.kovidgoyal.kitty",
    "com.github.wez.wezterm",
    "com.anthropic.claudefordesktop",
    "com.openai.chat",
    "com.jetbrains.intellij",
    "com.jetbrains.pycharm",
    "com.jetbrains.WebStorm",
    "com.sublimetext.4",
    "com.panic.Nova",
  ]

  static func category(for bundleID: String?) -> AppCategory {
    guard let bundleID, !bundleID.isEmpty else { return .other }
    if messagingBundles.contains(bundleID) { return .messaging }
    if emailAndDocsBundles.contains(bundleID) { return .emailAndDocs }
    if codeAndAIBundles.contains(bundleID) { return .codeAndAI }
    let lowered = bundleID.lowercased()
    if lowered.contains("terminal") || lowered.contains("vscode") || lowered.contains("jetbrains") {
      return .codeAndAI
    }
    if lowered.contains("mail") || lowered.contains("notes") {
      return .emailAndDocs
    }
    return .other
  }

  static func resolve(
    bundleID: String?,
    config: StyleConfiguration
  ) -> (category: AppCategory, profile: StyleProfile) {
    let cat = category(for: bundleID)
    switch config.manualPreset {
    case .auto:
      if let bundleID, let override = config.appOverrides[bundleID] {
        return (cat, override)
      }
      return (cat, config.profile(for: cat))
    case .formal:
      return (cat, .formalDefault)
    case .casual:
      return (cat, .casualDefault)
    case .technical:
      return (cat, .technicalDefault)
    case .faithful:
      var profile = config.profile(for: cat)
      profile.depth = .faithful
      return (cat, profile)
    case .literal:
      return (cat, .literalDefault)
    }
  }
}
