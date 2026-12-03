import MattermacCore
import SwiftUI
import Testing

@testable import Mattermac

@Test func chatSettingsDefaultToBubblesAndBuiltInColors() {
  let defaults = AppStorageKey.defaults
  #expect(defaults[AppStorageKey.messageBubbles] as? Bool == true)
  #expect(defaults[AppStorageKey.ownMessagesOnRight] as? Bool == true)
  #expect(defaults[AppStorageKey.chatBackgroundLight] as? String == "#E4E3EC")
  #expect(defaults[AppStorageKey.chatBackgroundDark] as? String == "#0E1621")
  for role in ChatColorRole.allCases {
    for dark in [false, true] {
      #expect(defaults[role.key(dark: dark)] as? String == role.defaultColor(dark: dark).hex)
    }
  }
}

@Test func colorRolesUseDistinctKeys() {
  let keys = ChatColorRole.allCases.flatMap { [$0.key(dark: false), $0.key(dark: true)] }
  #expect(Set(keys).count == ChatColorRole.allCases.count * 2)
}

@Test func malformedStoredColorFallsBack() {
  let fallback = ChatColorRole.conversation.defaultColor(dark: true)
  #expect(ChatAppearance.background("not a color", fallback: fallback) == fallback)
  #expect(
    ChatAppearance.background("#102030", fallback: fallback)
      == HexColor(red: 0x10, green: 0x20, blue: 0x30))
}

@Test func resolveReadsStoredColorAndResetRestoresDefault() throws {
  let suite = "ChatAppearanceTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set("#102030", forKey: ChatColorRole.sidebar.key(dark: true))
  #expect(
    ChatAppearance.rgb(ChatAppearance.resolve(.sidebar, scheme: .dark, defaults: defaults))
      == HexColor(red: 0x10, green: 0x20, blue: 0x30))
  ChatAppearance.resetColors(in: defaults)
  #expect(
    ChatAppearance.rgb(ChatAppearance.resolve(.sidebar, scheme: .dark, defaults: defaults))
      == ChatColorRole.sidebar.defaultColor(dark: true))
}

@Test func pickedColorConvertsToStoredHex() {
  let rgb = HexColor(red: 0x2B, green: 0x52, blue: 0x78)
  #expect(ChatAppearance.rgb(ChatAppearance.color(rgb)) == rgb)
}

@Test func authorNameColorIsStable() {
  #expect(
    ChatAppearance.nameColorIndex(for: "user-a") == ChatAppearance.nameColorIndex(for: "user-a"))
  let indexes = Set(["a", "b", "c", "d", "e", "f", "g", "h"].map(ChatAppearance.nameColorIndex))
  #expect(indexes.count > 1)
}
