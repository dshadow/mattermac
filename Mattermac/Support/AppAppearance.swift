import AppKit

/// App-wide appearance choice stored under `AppStorageKey.appearance`.
enum AppAppearance: String, CaseIterable, Identifiable {
  case system
  case light
  case dark

  var id: String { rawValue }

  var title: String {
    switch self {
    case .system: "System"
    case .light: "Light"
    case .dark: "Dark"
    }
  }

  /// `nil` follows the system appearance.
  var nsAppearance: NSAppearance? {
    switch self {
    case .system: nil
    case .light: NSAppearance(named: .aqua)
    case .dark: NSAppearance(named: .darkAqua)
    }
  }

  /// Reads the stored choice, falling back to `.system` for missing or unknown values.
  static func stored(in defaults: UserDefaults = .standard) -> AppAppearance {
    defaults.string(forKey: AppStorageKey.appearance).flatMap(AppAppearance.init) ?? .system
  }

  /// Applies to every window, sheet, and menu of the app.
  @MainActor func apply() {
    NSApp.appearance = nsAppearance
  }
}
