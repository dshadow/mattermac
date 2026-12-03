import AppKit
import Testing

@testable import Mattermac

@Test func storedAppearanceDefaultsToSystem() throws {
  let suite = "AppAppearanceTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  #expect(AppAppearance.stored(in: defaults) == .system)
  defaults.set("unknown", forKey: AppStorageKey.appearance)
  #expect(AppAppearance.stored(in: defaults) == .system)
  defaults.set("dark", forKey: AppStorageKey.appearance)
  #expect(AppAppearance.stored(in: defaults) == .dark)
}

@Test @MainActor func applyingAppearanceSetsAppAppearance() {
  let original = NSApp.appearance
  defer { NSApp.appearance = original }
  AppAppearance.dark.apply()
  #expect(NSApp.appearance?.name == .darkAqua)
  AppAppearance.light.apply()
  #expect(NSApp.appearance?.name == .aqua)
  AppAppearance.system.apply()
  #expect(NSApp.appearance == nil)
}
