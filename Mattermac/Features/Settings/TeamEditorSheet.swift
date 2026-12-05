import MattermacCore
import SwiftUI

/// Team admins edit the display name, description and open-invite state.
struct TeamEditorSheet: View {
  let team: MattermostTeam
  let teams: TeamSettingsSession
  @Environment(\.dismiss) private var dismiss
  @State private var displayName: String
  @State private var description: String
  @State private var isOpen: Bool

  init(team: MattermostTeam, teams: TeamSettingsSession) {
    self.team = team
    self.teams = teams
    _displayName = State(initialValue: team.displayName)
    _description = State(initialValue: team.teamDescription ?? "")
    _isOpen = State(initialValue: team.isOpen)
  }

  var body: some View {
    let saving = teams.pendingTeamIDs.contains(team.id)
    VStack(alignment: .leading, spacing: 0) {
      Form {
        TextField("Name", text: $displayName)
        LabeledContent("URL name", value: team.name)
        TextField("Description", text: $description, axis: .vertical)
          .lineLimit(2...4)
        Toggle("Anyone on this server can join", isOn: $isOpen)
        if let message = teams.message {
          Text(message).foregroundStyle(.red)
        }
      }
      .formStyle(.grouped)
      SheetButtons(
        confirm: "Save", busy: saving,
        disabled: displayName.trimmingCharacters(in: .whitespaces).isEmpty
      ) {
        if await teams.save(
          team, displayName: displayName, description: description, isOpen: isOpen)
        {
          dismiss()
        }
      }
    }
    .frame(width: 420)
    .onAppear { teams.clearMessage() }
  }
}
