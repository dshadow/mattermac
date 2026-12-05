import MattermacCore
import SwiftUI

struct AppearanceSettingsView: View {
  @AppStorage(AppStorageKey.appearance) private var appearance = AppAppearance.system
  @AppStorage(AppStorageKey.messageBubbles) private var messageBubbles = true
  @AppStorage(AppStorageKey.ownMessagesOnRight) private var ownMessagesOnRight = true
  @AppStorage("showTeamLabels") private var showTeamLabels = false

  var body: some View {
    Form {
      Picker("Appearance", selection: $appearance) {
        ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
      }
      .onChange(of: appearance) { _, newValue in newValue.apply() }
      Section("Messages") {
        Toggle("Show messages in bubbles", isOn: $messageBubbles)
        if messageBubbles {
          Toggle("Show my messages on the right", isOn: $ownMessagesOnRight)
        }
        ChatColorSettings(showsBubbles: messageBubbles)
      }
      Section("Sidebar") {
        Toggle("Show team labels", isOn: $showTeamLabels)
      }
    }
    .formStyle(.grouped)
  }
}
