import MattermacCore
import SwiftUI

struct CacheSettingsView: View {
  @AppStorage("sendWithEnter") private var sendWithEnter = false
  @AppStorage("showTeamLabels") private var showTeamLabels = false
  @AppStorage(AppStorageKey.groupMessagesByThread) private var groupMessagesByThread = true
  @AppStorage(AppStorageKey.sortChannelsByName) private var sortChannelsByName = true
  @AppStorage(AppStorageKey.openThreadsInNewWindow) private var openThreadsInNewWindow = true
  @AppStorage("trustedIconDomains") private var trustedIconDomainsText = ""
  @AppStorage(AppStorageKey.appearance) private var appearance = AppAppearance.system
  @AppStorage(AppStorageKey.messageBubbles) private var messageBubbles = true
  @AppStorage(AppStorageKey.ownMessagesOnRight) private var ownMessagesOnRight = true
  let persistence: AccountPersistence
  let activeChannelID: String?
  let notifications: NativeNotifications
  let realtime: RealtimeSession?
  let session: AuthenticationSession
  @State private var confirmingClear = false
  @State private var clearing = false
  @State private var clearError: String?

  var body: some View {
    Form {
      if session.phase == .authenticated {
        Section("Account") {
          LabeledContent("Signed in as", value: session.user.map { "@\($0.username)" } ?? "—")
          LabeledContent("Server", value: session.serverAddress)
          SignOutButton(session: session)
        }
      }
      Picker("Appearance", selection: $appearance) {
        ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
      }
      .onChange(of: appearance) { _, newValue in newValue.apply() }
      Toggle("Show messages in bubbles", isOn: $messageBubbles)
      if messageBubbles {
        Toggle("Show my messages on the right", isOn: $ownMessagesOnRight)
      }
      ChatColorSettings(showsBubbles: messageBubbles)
      Toggle("Show team labels", isOn: $showTeamLabels)
      Toggle("Sort channels by name", isOn: $sortChannelsByName)
      Toggle("Group messages by thread", isOn: $groupMessagesByThread)
      Text(
        "Replies stay inside their threads. Threads with unread replies move to the bottom of the channel with a green dot. This also turns Collapsed Reply Threads on or off for your account, as in other Mattermost apps."
      )
      .font(.caption).foregroundStyle(.secondary)
      Toggle("Always open threads in a new window", isOn: $openThreadsInNewWindow)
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
      TextField(
        "Also load integration icons from", text: $trustedIconDomainsText,
        prompt: Text("example.com"))
      if let suggestion, !TrustedIconDomains.parse(trustedIconDomainsText).contains(suggestion) {
        Button("Add \(suggestion)") {
          trustedIconDomainsText = (TrustedIconDomains.parse(trustedIconDomainsText) + [suggestion])
            .joined(separator: ", ")
        }
      }
      Text(
        "Icons from your Mattermost server always load. Listed domains and their subdomains also load over HTTPS without your sign-in, so those hosts can see your IP address. Separate domains with commas."
      )
      .font(.caption).foregroundStyle(.secondary)
      HStack {
        Button("Clear Cache…", role: .destructive) { confirmingClear = true }
          .disabled(realtime == nil || clearing)
        if clearing { ProgressView().controlSize(.small) }
      }
      Text(
        "Removes cached messages and attachments, then reloads them from the server. Drafts and pending messages are kept."
      )
      .font(.caption).foregroundStyle(.secondary)
      if let clearError { Text(clearError).foregroundStyle(.red) }
      if let notice = persistence.notice { Text(notice).foregroundStyle(.secondary) }
      Text(
        "Local databases rely on macOS permissions and your FileVault settings. They are not independently encrypted."
      )
      .font(.caption).foregroundStyle(.secondary)
    }
    .formStyle(.grouped)
    .frame(width: 480)
    .task { await persistence.maintain(activeChannelID: activeChannelID) }
    .confirmationDialog(
      "Clear the local cache?", isPresented: $confirmingClear, titleVisibility: .visible
    ) {
      Button("Clear Cache", role: .destructive) { clearCache() }
      Button("Cancel", role: .cancel) {}
    } message: {
      Text("Cached messages and attachments are deleted and downloaded again as needed.")
    }
  }

  /// The signed-in server's parent domain, offered but never added automatically.
  private var suggestion: String? {
    realtime?.serverAddress.flatMap(TrustedIconDomains.suggestion(forServer:))
  }

  private func clearCache() {
    guard let realtime, !clearing else { return }
    clearing = true
    clearError = nil
    Task {
      defer { clearing = false }
      do {
        try await realtime.clearCache()
      } catch {
        clearError = "The cache could not be cleared. Try again after the connection settles."
      }
    }
  }
}
