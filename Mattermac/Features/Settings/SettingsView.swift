import MattermacCore
import SwiftUI

/// The Settings window, split into standard macOS preference tabs.
struct SettingsView: View {
  let persistence: AccountPersistence
  let activeChannelID: String?
  let notifications: NativeNotifications
  let realtime: RealtimeSession?
  let session: AuthenticationSession
  @AppStorage("settingsTab") private var selection = SettingsTab.account

  var body: some View {
    TabView(selection: $selection) {
      Tab("Account", systemImage: "person.crop.circle", value: SettingsTab.account) {
        AccountSettingsView(session: session, realtime: realtime)
      }
      Tab("Appearance", systemImage: "paintpalette", value: SettingsTab.appearance) {
        AppearanceSettingsView()
      }
      Tab("Messages", systemImage: "bubble.left.and.bubble.right", value: SettingsTab.messages) {
        MessagesSettingsView()
      }
      Tab("Notifications", systemImage: "bell.badge", value: SettingsTab.notifications) {
        NotificationsSettingsView(notifications: notifications)
      }
      Tab("Storage", systemImage: "internaldrive", value: SettingsTab.storage) {
        StorageSettingsView(
          persistence: persistence, activeChannelID: activeChannelID, realtime: realtime)
      }
    }
    .frame(width: 540)
  }
}

enum SettingsTab: String {
  case account, appearance, messages, notifications, storage
}
