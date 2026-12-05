import MattermacCore
import SwiftUI

struct CreateTeamSheet: View {
  let teams: TeamSettingsSession
  @Environment(\.dismiss) private var dismiss
  @State private var displayName = ""
  @State private var name = ""
  @State private var nameEdited = false
  @State private var isOpen = false

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Form {
        TextField("Name", text: $displayName)
          .onChange(of: displayName) { _, newValue in
            if !nameEdited { name = TeamName.suggestion(from: newValue) }
          }
        TextField(
          "URL name",
          text: Binding(
            get: { name },
            set: {
              name = $0
              nameEdited = true
            }), prompt: Text("my-team"))
        Toggle("Anyone on this server can join", isOn: $isOpen)
        if !name.isEmpty, !TeamName.isValid(name) {
          Text("Use 2–64 lowercase letters, digits or single hyphens.")
            .font(.caption).foregroundStyle(.secondary)
        }
        if let message = teams.message {
          Text(message).foregroundStyle(.red)
        }
      }
      .formStyle(.grouped)
      SheetButtons(
        confirm: "Create", busy: teams.isCreating,
        disabled: displayName.trimmingCharacters(in: .whitespaces).isEmpty
          || !TeamName.isValid(name)
      ) {
        if await teams.create(displayName: displayName, name: name, isOpen: isOpen) {
          dismiss()
        }
      }
    }
    .frame(width: 420)
    .onAppear { teams.clearMessage() }
  }
}
