import AppKit
import MattermacCore
import SwiftUI

@main
struct MattermacApp: App {
  @NSApplicationDelegateAdaptor(RealtimeLifecycle.self) private var lifecycle
  @State private var session: AuthenticationSession
  @State private var persistence: AccountPersistence
  @Environment(\.openWindow) private var openWindow

  init() {
    UserDefaults.standard.register(defaults: AppStorageKey.defaults)
    #if DEBUG
      let localTesting = CommandLine.arguments.contains("--local-test-server")
      let storagePath = localTesting ? "MattermacLocalTest/Accounts" : "Mattermac/Accounts"
    #else
      let localTesting = false
      let storagePath = "Mattermac/Accounts"
    #endif
    let persistence = AccountPersistence(
      root: URL.applicationSupportDirectory.appendingPathComponent(
        storagePath, isDirectory: true))
    _persistence = State(initialValue: persistence)
    _session = State(
      initialValue: AuthenticationSession(
        store: KeychainSessionStore(localTesting: localTesting),
        accountData: persistence,
        realtime: RealtimeSession(
          storage: persistence, allowInsecureLocalhost: localTesting,
          idleTime: SystemIdleTime.seconds),
        allowInsecureLocalhost: localTesting))
    KeychainContinuityProbe.runIfRequested()
    SessionStoreContinuityProbe.runIfRequested()
  }

  var body: some Scene {
    Window("Mattermac", id: "main") {
      AuthenticationView(session: session)
        .frame(minWidth: 760, minHeight: 420)
        .environment(session.realtime?.emojiPreferences)
        .messageLinks(session.realtime)
        .onAppear {
          lifecycle.start(session.realtime)
          lifecycle.notifications.openWindow = { openWindow(id: "main") }
          AppLogger.lifecycle.info("Main window appeared")
        }
        .task(id: session.realtime?.notifications.accountID) {
          if session.realtime?.notifications.accountID != nil {
            await lifecycle.notifications.requestPermission()
          }
        }
    }
    .defaultSize(width: 960, height: 640)
    .defaultLaunchBehavior(.presented)
    .commands {
      WorkspaceCommands()
      CommandGroup(replacing: .appInfo) {
        Button("About Mattermac") {
          NSApp.orderFrontStandardAboutPanel(options: [
            .credits: NSAttributedString(
              string: "Independent, open-source Mattermost client.\nReleased under the MIT License."
            )
          ])
        }
      }
      CommandGroup(after: .appInfo) {
        Button("Check Session") { Task { await session.verify() } }
          .disabled(session.phase != .authenticated || session.isBusy)
      }
    }
    WindowGroup("Thread", id: ThreadWindowView.windowID, for: String.self) { $rootID in
      ThreadWindowView(realtime: session.realtime, rootID: rootID)
        .environment(session.realtime?.emojiPreferences)
        .messageLinks(session.realtime)
    }
    .defaultSize(width: 780, height: 640)
    // Detached sessions live in memory only; restored windows would have nothing to show.
    .restorationBehavior(.disabled)
    Settings {
      SettingsView(
        persistence: persistence,
        activeChannelID: session.realtime?.synchronization.selectedChannelID,
        notifications: lifecycle.notifications,
        realtime: session.realtime, session: session)
    }
  }
}
