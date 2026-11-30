import MattermacCore
import SwiftUI

/// Side panel listing the selected channel's pinned messages, newest first.
struct PinnedMessagesView: View {
  let realtime: RealtimeSession
  @Environment(\.openWindow) private var openWindow
  private var pinned: PinnedMessagesSession { realtime.pinned }

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text("Pinned Messages").font(.headline)
        Spacer()
        Button("Reload pinned messages", systemImage: "arrow.clockwise") { reload() }
          .labelStyle(.iconOnly).disabled(pinned.isLoading)
        Button("Close pinned messages", systemImage: "xmark") { pinned.hide() }
          .labelStyle(.iconOnly)
      }.padding()
      Divider()
      if let message = pinned.message ?? realtime.search.message {
        Text(message).font(.callout).foregroundStyle(.secondary).padding()
      }
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 8) {
          if pinned.isLoading && pinned.posts.isEmpty {
            ProgressView("Loading pinned messages…").padding()
          }
          ForEach(pinned.posts) { post in row(post).id(post.id) }
        }
        .padding(.vertical, 8)
      }
      .overlay {
        if pinned.isLoaded, pinned.posts.isEmpty {
          ContentUnavailableView(
            "No pinned messages", systemImage: "pin",
            description: Text("Pinned messages in this channel appear here."))
        }
      }
    }
    .accessibilityLabel("Pinned messages")
  }

  private func reload() {
    guard let channelID = pinned.channelID else { return }
    Task { await pinned.load(channelID: channelID) }
  }

  private func row(_ post: MattermostPost) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      MessageRowView(
        post: post, grouped: false, author: realtime.authors[post.userID],
        avatar: realtime.avatars[post.userID], reactions: [],
        emoji: realtime.messageEmoji,
        attachments: realtime.composition.attachments,
        postIcon: post.overrideIconURL.flatMap { realtime.postIcons[$0] },
        loadPostIcon: realtime.loadPostIcon,
        presence: realtime.presence(for: post.userID))
      HStack(spacing: 12) {
        Button("Jump") { jump(to: post) }
          .disabled(realtime.search.isOpening)
          .accessibilityHint("Shows the message in the conversation")
        if !post.isSystem {
          Button("Open thread") { openWindow.thread(post, in: realtime) }
        }
      }
      .buttonStyle(.link)
      .padding(.leading, 4)
    }
    .padding(.horizontal, 8)
    .contextMenu {
      Button("Jump to message") { jump(to: post) }
      Button("Copy message") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(post.message, forType: .string)
      }
    }
    .task(id: "\(post.userID)-\(realtime.authors[post.userID] == nil)") {
      await realtime.loadAuthor(post.userID)
    }
  }

  private func jump(to post: MattermostPost) {
    Task { _ = await realtime.search.open(post) }
  }
}

/// Title-row pin icon with the channel's pinned message count. Toggles the pinned panel.
struct PinnedMessagesButton: View {
  let realtime: RealtimeSession
  let channelID: String
  private var pinned: PinnedMessagesSession { realtime.pinned }

  var body: some View {
    let count = pinned.count(for: channelID)
    let isShown = pinned.isPresented && pinned.channelID == channelID
    Button {
      if isShown { pinned.hide() } else { pinned.show() }
    } label: {
      HStack(spacing: 2) {
        Image(systemName: isShown ? "pin.fill" : "pin")
          .font(.title3)
        if let count {
          Text(count, format: .number).font(.callout).monospacedDigit()
        }
      }
      .foregroundStyle(isShown ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
      .contentShape(Rectangle())
    }
    .buttonStyle(.plain)
    .help(isShown ? "Hide Pinned Messages" : "Pinned Messages")
    .accessibilityLabel("Pinned Messages")
    .accessibilityValue(count.map { "\($0)" } ?? "")
    // Reload on channel change and on every reconnection, which may have missed pin events.
    .task(id: "\(channelID)-\(realtime.state == .connected)") {
      guard realtime.state == .connected else { return }
      await pinned.load(channelID: channelID)
    }
  }
}
