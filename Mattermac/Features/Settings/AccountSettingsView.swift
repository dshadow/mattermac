import MattermacCore
import SwiftUI

struct AccountSettingsView: View {
  let session: AuthenticationSession
  let realtime: RealtimeSession?

  var body: some View {
    Form {
      if session.phase == .authenticated {
        Section("Account") {
          LabeledContent("Signed in as", value: session.user.map { "@\($0.username)" } ?? "—")
          LabeledContent("Server", value: session.serverAddress)
          SignOutButton(session: session)
        }
        if let realtime {
          TeamsSettingsSection(realtime: realtime, teams: realtime.teamSettings)
        }
      } else {
        Text("Sign in to manage your account and teams.").foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
    .frame(minHeight: 420)
  }
}
