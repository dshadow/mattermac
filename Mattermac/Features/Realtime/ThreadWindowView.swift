import MattermacCore
import SwiftUI

/// A thread moved out of the side panel. The window owns its detached session until closed.
struct ThreadWindowView: View {
  static let windowID = "thread"

  let realtime: RealtimeSession?
  let rootID: String?
  @Environment(\.dismissWindow) private var dismissWindow

  private var thread: ThreadSession? {
    rootID.flatMap { realtime?.detachedThreads[$0] }
  }

  var body: some View {
    Group {
      if let realtime, let thread, thread.rootID != nil {
        ThreadView(realtime: realtime, thread: thread, detached: true)
          .navigationTitle(title(realtime, thread))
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

  private func title(_ realtime: RealtimeSession, _ thread: ThreadSession) -> String {
    guard
      let channel = realtime.synchronization.channels.first(where: { $0.id == thread.channelID })
    else { return "Thread" }
    let userID = thread.composition.userID ?? ""
    let name = realtime.navigation.title(
      for: channel, currentUserID: userID,
      currentUsername: realtime.authors[userID]?.username ?? "")
    return "Thread · " + name
  }
}

extension OpenWindowAction {
  /// Focuses an existing thread window, otherwise opens the thread in the side panel.
  @MainActor func thread(_ post: MattermostPost, in realtime: RealtimeSession) {
    if realtime.detachedThreads[post.threadID] != nil {
      self(id: ThreadWindowView.windowID, value: post.threadID)
    } else {
      realtime.thread.open(post)
    }
  }
}
