import SwiftUI

struct NotificationsSettingsView: View {
  let notifications: NativeNotifications

  var body: some View {
    Form {
      Section {
        Button("Enable Notifications…") { Task { await notifications.requestPermission() } }
      } footer: {
        Text(notifications.permissionMessage).font(.caption).foregroundStyle(.secondary)
      }
    }
    .formStyle(.grouped)
  }
}
