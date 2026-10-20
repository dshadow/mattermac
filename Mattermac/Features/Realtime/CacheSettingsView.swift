import MattermacCore
import SwiftUI

struct CacheSettingsView: View {
  @AppStorage("sendWithEnter") private var sendWithEnter = false
  @AppStorage("showTeamLabels") private var showTeamLabels = false
  let persistence: AccountPersistence
  let activeChannelID: String?
  let notifications: NativeNotifications

  var body: some View {
    Form {
      Toggle("Show team labels", isOn: $showTeamLabels)
      Button("Enable Notifications…") { Task { await notifications.requestPermission() } }
      Text(notifications.permissionMessage).font(.caption).foregroundStyle(.secondary)
      Picker("Send message with", selection: $sendWithEnter) {
        Text("Command+Return").tag(false)
        Text("Return").tag(true)
      }
      Text("Command+Return always sends messages. Return inserts a new line unless selected above.")
        .font(.caption).foregroundStyle(.secondary)
      Picker(
        "Keep cached messages",
        selection: Binding(
          get: { persistence.retentionDays },
          set: { days in
            Task { await persistence.updateRetention(days: days, activeChannelID: activeChannelID) }
          }
        )
      ) {
        Text("1 day").tag(1)
        Text("7 days").tag(7)
        Text("30 days").tag(30)
        Text("90 days").tag(90)
        Text("365 days").tag(365)
      }
      Text(
        "Inactive channel caches expire after their last access. Drafts and pending messages are kept until you sign out."
      )
      .foregroundStyle(.secondary)
      if let usage = persistence.usage {
        Text(
          "\(usage.records) cached records · \(ByteCountFormatter.string(fromByteCount: usage.physicalBytes, countStyle: .file)) on disk"
        )
      }
      if let notice = persistence.notice { Text(notice).foregroundStyle(.secondary) }
      Text(
        "Local databases rely on macOS permissions and your FileVault settings. They are not independently encrypted."
      )
      .font(.caption).foregroundStyle(.secondary)
    }
    .formStyle(.grouped)
    .frame(width: 480)
    .task { await persistence.maintain(activeChannelID: activeChannelID) }
  }
}
