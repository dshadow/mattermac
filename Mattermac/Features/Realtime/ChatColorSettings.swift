import MattermacCore
import SwiftUI

/// Light and Dark color pickers for each chat surface, with a reset for all of them.
struct ChatColorSettings: View {
  /// Bubble colors only matter in bubble mode; the composer field reuses the bubble color.
  var showsBubbles: Bool

  private var roles: [ChatColorRole] {
    showsBubbles ? ChatColorRole.allCases : [.conversation, .sidebar]
  }

  var body: some View {
    LabeledContent("Colors") {
      Grid(alignment: .trailing, horizontalSpacing: 16, verticalSpacing: 6) {
        GridRow {
          Color.clear.gridCellUnsizedAxes([.horizontal, .vertical])
          Text("Light").font(.caption).foregroundStyle(.secondary)
          Text("Dark").font(.caption).foregroundStyle(.secondary)
        }
        ForEach(roles) { role in ChatColorRow(role: role) }
      }
    }
    Button("Reset Colors") { ChatAppearance.resetColors() }
  }
}

private struct ChatColorRow: View {
  let role: ChatColorRole
  @AppStorage private var light: String
  @AppStorage private var dark: String

  init(role: ChatColorRole) {
    self.role = role
    _light = AppStorage(wrappedValue: role.defaultColor(dark: false).hex, role.key(dark: false))
    _dark = AppStorage(wrappedValue: role.defaultColor(dark: true).hex, role.key(dark: true))
  }

  var body: some View {
    GridRow {
      Text(role.title).gridColumnAlignment(.leading)
      picker($light, dark: false)
      picker($dark, dark: true)
    }
  }

  private func picker(_ stored: Binding<String>, dark: Bool) -> some View {
    let fallback = role.defaultColor(dark: dark)
    return ColorPicker(
      "\(role.title), \(dark ? "Dark" : "Light") mode",
      selection: Binding(
        get: {
          ChatAppearance.color(ChatAppearance.background(stored.wrappedValue, fallback: fallback))
        },
        set: { color in
          if let rgb = ChatAppearance.rgb(color) { stored.wrappedValue = rgb.hex }
        }),
      supportsOpacity: false
    )
    .labelsHidden()
  }
}
