import AppKit
import MattermacCore
import SwiftUI

/// A user-configurable surface color with one stored `#RRGGBB` value per appearance.
enum ChatColorRole: String, CaseIterable, Identifiable {
  /// Message list, channel header, composer area, threads, and the window toolbar.
  case conversation
  /// Team and channel lists.
  case sidebar
  /// Other people's message bubbles and the composer field.
  case bubble
  /// Your own message bubbles.
  case ownBubble

  var id: String { rawValue }

  var title: String {
    switch self {
    case .conversation: "Conversation"
    case .sidebar: "Channel list"
    case .bubble: "Message bubbles"
    case .ownBubble: "My message bubbles"
    }
  }

  func key(dark: Bool) -> String {
    switch self {
    case .conversation: dark ? AppStorageKey.chatBackgroundDark : AppStorageKey.chatBackgroundLight
    case .sidebar: dark ? AppStorageKey.sidebarBackgroundDark : AppStorageKey.sidebarBackgroundLight
    case .bubble: dark ? AppStorageKey.bubbleColorDark : AppStorageKey.bubbleColorLight
    case .ownBubble: dark ? AppStorageKey.ownBubbleColorDark : AppStorageKey.ownBubbleColorLight
    }
  }

  func defaultColor(dark: Bool) -> HexColor {
    switch (self, dark) {
    case (.conversation, false): HexColor(red: 0xE4, green: 0xE3, blue: 0xEC)
    case (.conversation, true): HexColor(red: 0x0E, green: 0x16, blue: 0x21)
    case (.sidebar, false): HexColor(red: 0xFF, green: 0xFF, blue: 0xFF)
    case (.sidebar, true): HexColor(red: 0x17, green: 0x21, blue: 0x2B)
    case (.bubble, false): HexColor(red: 0xFF, green: 0xFF, blue: 0xFF)
    case (.bubble, true): HexColor(red: 0x18, green: 0x25, blue: 0x33)
    case (.ownBubble, false): HexColor(red: 0xD9, green: 0xE8, blue: 0xFB)
    case (.ownBubble, true): HexColor(red: 0x2B, green: 0x52, blue: 0x78)
    }
  }

  /// Registered defaults for every role and appearance.
  static var registeredDefaults: [String: Any] {
    var values: [String: Any] = [:]
    for role in allCases {
      for dark in [false, true] { values[role.key(dark: dark)] = role.defaultColor(dark: dark).hex }
    }
    return values
  }
}

enum ChatAppearance {
  /// The stored color, or `fallback` when the setting is missing or malformed.
  static func background(_ stored: String, fallback: HexColor) -> HexColor {
    HexColor(hex: stored) ?? fallback
  }

  /// The role's color for `scheme`, read from `defaults`.
  static func resolve(
    _ role: ChatColorRole, scheme: ColorScheme, defaults: UserDefaults = .standard
  ) -> Color {
    let dark = scheme == .dark
    let stored = defaults.string(forKey: role.key(dark: dark)) ?? ""
    return color(background(stored, fallback: role.defaultColor(dark: dark)))
  }

  static func color(_ rgb: HexColor) -> Color {
    Color(.sRGB, red: rgb.unitRed, green: rgb.unitGreen, blue: rgb.unitBlue)
  }

  /// Converts a picked color to opaque sRGB; nil when it has no RGB representation.
  static func rgb(_ color: Color) -> HexColor? {
    guard let srgb = NSColor(color).usingColorSpace(.sRGB) else { return nil }
    return HexColor(
      unitRed: Double(srgb.redComponent), unitGreen: Double(srgb.greenComponent),
      unitBlue: Double(srgb.blueComponent))
  }

  /// Restores every role to its built-in colors.
  static func resetColors(in defaults: UserDefaults = .standard) {
    for role in ChatColorRole.allCases {
      for dark in [false, true] { defaults.removeObject(forKey: role.key(dark: dark)) }
    }
  }

  private static let namePalette: [Color] = [
    .orange, .blue, .green, .purple, .pink, .teal, .red, .indigo,
  ]

  /// A stable per-author accent for names and reply quotes.
  static func nameColor(for id: String) -> Color {
    namePalette[nameColorIndex(for: id)]
  }

  static func nameColorIndex(for id: String) -> Int {
    let hash = id.unicodeScalars.reduce(UInt32(5381)) { ($0 &* 33) &+ $1.value }
    return Int(hash % UInt32(namePalette.count))
  }
}

/// Fills `shape` with a role's color for the current appearance, tracking setting changes.
struct ChatColorFill<S: Shape>: View {
  let role: ChatColorRole
  let shape: S
  @Environment(\.colorScheme) private var scheme
  @AppStorage private var light: String
  @AppStorage private var dark: String

  init(_ role: ChatColorRole, in shape: S) {
    self.role = role
    self.shape = shape
    _light = AppStorage(wrappedValue: role.defaultColor(dark: false).hex, role.key(dark: false))
    _dark = AppStorage(wrappedValue: role.defaultColor(dark: true).hex, role.key(dark: true))
  }

  var color: Color {
    let isDark = scheme == .dark
    return ChatAppearance.color(
      ChatAppearance.background(isDark ? dark : light, fallback: role.defaultColor(dark: isDark)))
  }

  var body: some View { shape.fill(color) }
}

extension ChatColorFill where S == Rectangle {
  init(_ role: ChatColorRole) { self.init(role, in: Rectangle()) }
}

extension View {
  func chatBackground(_ role: ChatColorRole = .conversation) -> some View {
    background { ChatColorFill(role) }
  }

  /// Paints the window toolbar with the conversation color.
  func chatToolbarBackground() -> some View { modifier(ChatToolbarBackground()) }
}

private struct ChatToolbarBackground: ViewModifier {
  @Environment(\.colorScheme) private var scheme
  @AppStorage(AppStorageKey.chatBackgroundLight) private var light =
    ChatColorRole.conversation.defaultColor(dark: false).hex
  @AppStorage(AppStorageKey.chatBackgroundDark) private var dark =
    ChatColorRole.conversation.defaultColor(dark: true).hex

  func body(content: Content) -> some View {
    let isDark = scheme == .dark
    let color = ChatAppearance.color(
      ChatAppearance.background(
        isDark ? dark : light, fallback: ChatColorRole.conversation.defaultColor(dark: isDark)))
    content
      .toolbarBackground(color, for: .windowToolbar)
      .toolbarBackgroundVisibility(.visible, for: .windowToolbar)
  }
}

/// The root message a channel reply answers, shown as a quote inside its bubble.
struct ReplyQuote: Equatable {
  let authorID: String
  let author: String
  let text: String
}

/// Rounded message bubble with an optional tail at the bottom corner facing the author.
struct MessageBubbleShape: Shape {
  var tail: Bool
  var trailing: Bool

  func path(in rect: CGRect) -> Path {
    let radius: CGFloat = 12
    let bubble = Path(roundedRect: rect, cornerRadius: radius, style: .continuous)
    guard tail else { return bubble }
    let edge = trailing ? rect.maxX : rect.minX
    let outward: CGFloat = trailing ? 1 : -1
    var tip = Path()
    tip.move(to: CGPoint(x: edge - outward * radius, y: rect.maxY))
    tip.addLine(to: CGPoint(x: edge + outward * 6, y: rect.maxY))
    tip.addQuadCurve(
      to: CGPoint(x: edge, y: rect.maxY - radius),
      control: CGPoint(x: edge, y: rect.maxY - 2))
    tip.addLine(to: CGPoint(x: edge - outward * radius, y: rect.maxY - radius))
    tip.closeSubpath()
    return bubble.union(tip)
  }
}
