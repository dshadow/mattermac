import MattermacCore
import SwiftUI

/// Open teams this account has not joined.
struct JoinTeamSheet: View {
  let teams: TeamSettingsSession
  @Environment(\.dismiss) private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      Form {
        Section("Teams you can join") {
          if teams.isLoadingJoinable && teams.joinableTeams.isEmpty {
            ProgressView().frame(maxWidth: .infinity)
          } else if teams.joinableTeams.isEmpty {
            Text("No other open teams are available. Ask a team admin for an invitation.")
              .foregroundStyle(.secondary)
          }
          ForEach(teams.joinableTeams) { team in
            HStack {
              VStack(alignment: .leading, spacing: 1) {
                Text(team.displayName.isEmpty ? team.name : team.displayName)
                if let summary = team.teamDescription, !summary.isEmpty {
                  Text(summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                }
              }
              Spacer()
              if teams.pendingTeamIDs.contains(team.id) {
                ProgressView().controlSize(.small)
              } else {
                Button("Join") { Task { _ = await teams.join(team) } }
              }
            }
          }
        }
        if let message = teams.message {
          Text(message).foregroundStyle(.red)
        }
      }
      .formStyle(.grouped)
      HStack {
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
      .padding()
    }
    .frame(width: 420, height: 380)
    .onAppear { teams.clearMessage() }
    .task { await teams.loadJoinable() }
  }
}
