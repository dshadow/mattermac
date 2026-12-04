import Foundation

/// Mattermost skin-tone variants, named by the suffix appended to a standard emoji name.
public enum EmojiSkinTone: String, CaseIterable, Identifiable, Sendable {
  case standard = ""
  case light = "_light_skin_tone"
  case mediumLight = "_medium_light_skin_tone"
  case medium = "_medium_skin_tone"
  case mediumDark = "_medium_dark_skin_tone"
  case dark = "_dark_skin_tone"

  public var id: String { rawValue }

  public var modifier: Unicode.Scalar? {
    switch self {
    case .standard: nil
    case .light: "\u{1F3FB}"
    case .mediumLight: "\u{1F3FC}"
    case .medium: "\u{1F3FD}"
    case .mediumDark: "\u{1F3FE}"
    case .dark: "\u{1F3FF}"
    }
  }

  public var title: String {
    switch self {
    case .standard: "Default"
    case .light: "Light"
    case .mediumLight: "Medium light"
    case .medium: "Medium"
    case .mediumDark: "Medium dark"
    case .dark: "Dark"
    }
  }

  /// Returns the toned variant of a standard emoji name, or the name unchanged when the
  /// emoji has no single modifiable base, is unknown, or already carries a tone.
  public func apply(to name: String) -> String {
    guard self != .standard,
      !Self.allCases.contains(where: { $0 != .standard && name.hasSuffix($0.rawValue) }),
      let base = MessageInline.emoji[name],
      base.unicodeScalars.count(where: \.properties.isEmojiModifierBase) == 1
    else { return name }
    return name + rawValue
  }
}
