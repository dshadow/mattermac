import MattermacCore
import SwiftUI

/// A separate historical window avoids changing the channel synchronization checkpoint.
struct SearchContextView: View {
  let realtime: RealtimeSession
  @Environment(\.openWindow) private var openWindow

  var body: some View {
    VStack(spacing: 8) {
      HStack {
        Text("Search result · Historical context").font(.headline)
        Spacer()
        Button("Recent messages") { realtime.search.closeContext() }
      }
      if !realtime.search.context.contains(where: { $0.id == realtime.search.focusedPostID }) {
        Text("This message is no longer available.").foregroundStyle(.secondary)
      }
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 8) {
            ForEach(realtime.search.context) { post in
              VStack(alignment: .leading, spacing: 4) {
                MessageRowView(
                  post: post, grouped: false, author: realtime.authors[post.userID],
                  avatar: realtime.avatars[post.userID], reactions: [],
                  emoji: realtime.messageEmoji,
                  attachments: realtime.composition.attachments,
                  postIcon: post.overrideIconURL.flatMap { realtime.postIcons[$0] },
                  loadPostIcon: realtime.loadPostIcon,
                  presence: realtime.presence(for: post.userID))
                if !post.isSystem {
                  Button("Open thread") { openThread(post) }
                    .buttonStyle(.link)
                }
              }
              .padding(4)
              .background(
                post.id == realtime.search.focusedPostID ? Color.accentColor.opacity(0.15) : .clear,
                in: RoundedRectangle(cornerRadius: 6)
              )
              .id(post.id)
              .task(id: realtime.authors[post.userID] == nil) {
                await realtime.loadAuthor(post.userID)
              }
            }
          }
        }
        .onChange(of: realtime.search.focusedPostID, initial: true) { _, id in
          if let id { proxy.scrollTo(id, anchor: .center) }
        }
      }
    }
  }

  private func openThread(_ post: MattermostPost) { openWindow.thread(post, in: realtime) }
}
