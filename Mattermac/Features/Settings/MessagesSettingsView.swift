import MattermacCore
import SwiftUI

struct MessagesSettingsView: View {
  @AppStorage("sendWithEnter") private var sendWithEnter = false
  @AppStorage(AppStorageKey.groupMessagesByThread) private var groupMessagesByThread = true
  @AppStorage(AppStorageKey.sortChannelsByName) private var sortChannelsByName = true
  @AppStorage(AppStorageKey.openThreadsInNewWindow) private var openThreadsInNewWindow = true

  var body: some View {
    Form {
      Section {
        Picker("Send message with", selection: $sendWithEnter) {
          Text("Command+Return").tag(false)
          Text("Return").tag(true)
        }
      } footer: {
        Text(
          "Command+Return always sends messages. Return inserts a new line unless selected above."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      Section {
        Toggle("Group messages by thread", isOn: $groupMessagesByThread)
        Toggle("Always open threads in a new window", isOn: $openThreadsInNewWindow)
      } footer: {
        Text(
          "Replies stay inside their threads. Threads with unread replies move to the bottom of the channel with a green dot. This also turns Collapsed Reply Threads on or off for your account, as in other Mattermost apps."
        )
        .font(.caption).foregroundStyle(.secondary)
      }
      Section {
        Toggle("Sort channels by name", isOn: $sortChannelsByName)
      }
    }
    .formStyle(.grouped)
  }
}
