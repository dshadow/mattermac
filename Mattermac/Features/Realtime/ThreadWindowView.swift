import MattermacCore
import SwiftUI

/// A thread moved out of the side panel. The window owns its detached session until closed.
struct ThreadWindowView: View {
  static let windowID = "thread"

  let realtime: RealtimeSession?
  let rootID: String?
  @Environment(\.dismissWindow) private var dismissWindow
  @State private var searchScope: MessageSearchScope?

  private var thread: ThreadSession? {
    rootID.flatMap { realtime?.detachedThreads[$0] }
  }

  var body: some View {
    Group {
      if let realtime, let thread, thread.rootID != nil {
        ThreadView(realtime: realtime, thread: thread, detached: true)
          .navigationTitle(title(realtime, thread))
          // ThreadView draws the title in the toolbar; the window menu keeps this name.
          .toolbar(removing: .title)
          .chatToolbarBackground()
          .sheet(item: $searchScope) { scope in
            MessageSearchView(realtime: realtime, initialScope: scope)
          }
          .focusedSceneValue(
            \.threadSearch,
            threadScope(realtime, thread).map { scope in
              ThreadSearchAction { searchScope = scope }
            })
      } else {
        ContentUnavailableView {
          Label("Thread unavailable", systemImage: "bubble.left.and.bubble.right")
        } description: {
          Text("This thread closed because the session ended or access changed.")
        } actions: {
          Button("Close Window") { dismissWindow() }
        }
        .navigationTitle("Thread")
      }
    }
    .frame(minWidth: 360, minHeight: 360)
    .onDisappear {
      guard let rootID, let realtime else { return }
      Task { await realtime.closeDetachedThread(rootID) }
    }
  }

  private func threadScope(_ realtime: RealtimeSession, _ thread: ThreadSession)
    -> MessageSearchScope?
  {
    guard let rootID = thread.rootID,
      let channel = realtime.synchronization.channels.first(where: { $0.id == thread.channelID })
    else { return nil }
    return .thread(rootID: rootID, channel: channel)
  }

  private func summary(_ thread: ThreadSession) -> String {
    thread.root.flatMap { ThreadTitle.summary(of: $0.message) } ?? "Thread"
  }

  private func title(_ realtime: RealtimeSession, _ thread: ThreadSession) -> String {
    guard
      let channel = realtime.synchronization.channels.first(where: { $0.id == thread.channelID })
    else { return summary(thread) }
    let userID = thread.composition.userID ?? ""
    let name = realtime.navigation.title(
      for: channel, currentUserID: userID,
      currentUsername: realtime.authors[userID]?.username ?? "")
    return summary(thread) + " · " + name
  }
}

extension OpenWindowAction {
  /// Focuses an existing thread window. Otherwise opens the thread in the side panel,
  /// or in a new window when the user prefers thread windows.
  @MainActor func thread(_ post: MattermostPost, in realtime: RealtimeSession) {
    if realtime.detachedThreads[post.threadID] != nil {
      self(id: ThreadWindowView.windowID, value: post.threadID)
    } else if UserDefaults.standard.bool(forKey: AppStorageKey.openThreadsInNewWindow) {
      Task {
        if let rootID = await realtime.openDetachedThread(post) {
          self(id: ThreadWindowView.windowID, value: rootID)
        }
      }
    } else {
      realtime.thread.open(post)
    }
  }
}
