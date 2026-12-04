import MattermacCore
import SwiftUI

struct ThreadView: View {
  let realtime: RealtimeSession
  let thread: ThreadSession
  /// Separate thread windows hide the pop-out button and close their window instead.
  var detached = false
  @Environment(\.scenePhase) private var scenePhase
  @State private var reader = UUID()
  @State private var deleting: MattermostPost?
  @State private var nearBottom = true
  @State private var scrollToRoot = 0
  @Environment(\.openWindow) private var openWindow
  @Environment(\.dismissWindow) private var dismissWindow

  var body: some View {
    VStack(spacing: 0) {
      HStack {
        Button {
          scrollToRoot += 1
        } label: {
          Text(title).font(.headline).lineLimit(1).truncationMode(.tail)
        }
        .buttonStyle(.plain).help("Scroll to first message")
        .disabled(thread.root == nil)
        .accessibilityHint("Scrolls to the first message")
        Spacer()
        // The server tracks follows only with grouped (collapsed reply) threads.
        if realtime.threadInbox.isEnabled, let following = thread.isFollowing {
          Button(
            following ? "Unfollow thread" : "Follow thread",
            systemImage: following ? "eye.fill" : "eye"
          ) {
            thread.setFollowing(!following)
          }
          .labelStyle(.iconOnly)
          .help(
            following
              ? "Following: new replies mark this thread unread. Click to unfollow."
              : "Not following: new replies stay quiet. Click to follow."
          )
          .disabled(thread.isChangingFollow)
        }
        Button("Latest replies", systemImage: "arrow.clockwise") { latest() }
          .labelStyle(.iconOnly).disabled(thread.isLoading)
        if !detached {
          Button("Open thread in new window", systemImage: "macwindow.badge.plus") {
            Task {
              if let rootID = await realtime.detachThread() {
                openWindow(id: ThreadWindowView.windowID, value: rootID)
              }
            }
          }
          .labelStyle(.iconOnly).help("Open thread in new window")
          .disabled(thread.root == nil)
          Button("Close thread", systemImage: "xmark") { thread.close() }
            .labelStyle(.iconOnly)
        }
      }.padding()
      Divider()
      if let notice = thread.notice {
        Text(notice).font(.callout).foregroundStyle(.secondary).padding()
      }
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 8) {
            if let root = thread.root { row(root).id("thread-root") }
            Divider()
            if thread.isLoading {
              ProgressView("Loading thread…").padding()
            } else if thread.hasOlder {
              Button("Load older replies") { thread.loadOlder() }.padding()
            }
            ForEach(thread.replies) { post in row(post).id(post.id) }
            Color.clear.frame(height: 1).id("thread-bottom")
          }
        }
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .onChange(of: scrollToRoot) { _, _ in
          withAnimation { proxy.scrollTo("thread-root", anchor: .top) }
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
          geometry.contentSize.height - geometry.visibleRect.maxY < 100
        } action: { _, value in
          nearBottom = value
          thread.setReading(scenePhase == .active && value, reader: reader)
        }
        .onChange(of: thread.replies.last?.id) { _, _ in
          if nearBottom, !thread.browsingHistory {
            proxy.scrollTo("thread-bottom", anchor: .bottom)
          }
        }
        .onChange(of: thread.composition.lastSentPost?.id) { _, _ in
          guard let post = thread.composition.lastSentPost,
            post.channelID == thread.channelID, post.rootID == thread.rootID
          else { return }
          nearBottom = true
          if thread.browsingHistory { latest() }
          proxy.scrollTo("thread-bottom", anchor: .bottom)
        }
        .onChange(of: thread.browsingHistory) { _, browsing in
          if !browsing, nearBottom {
            proxy.scrollTo("thread-bottom", anchor: .bottom)
          }
        }
      }
      if thread.browsingHistory || thread.rootID.map({ thread.unread.contains($0) }) == true {
        Button("New activity · Latest replies") { latest() }.padding(8)
      }
      Divider()
      if let channelID = thread.channelID, let rootID = thread.rootID {
        MessageComposerView(
          composition: thread.composition, channelID: channelID, rootID: rootID,
          editablePosts: { (thread.root.map { [$0] } ?? []) + thread.replies }
        )
        .disabled(thread.root == nil)
      }
    }
    .chatBackground()
    .accessibilityLabel("Message thread")
    .onAppear { thread.setReading(scenePhase == .active && nearBottom, reader: reader) }
    .onChange(of: scenePhase) { _, phase in
      thread.setReading(phase == .active && nearBottom, reader: reader)
    }
    .onChange(of: thread.rootID) { _, _ in
      nearBottom = true
      thread.setReading(scenePhase == .active, reader: reader)
    }
    .onDisappear { thread.setReading(false, reader: reader) }
    .sheet(
      item: Binding(
        get: { thread.composition.editing },
        set: { if $0 == nil { thread.composition.cancelEditing() } }
      )
    ) { post in
      MessageEditView(composition: thread.composition, post: post)
    }
    .alert(
      "Delete reply?",
      isPresented: Binding(
        get: { deleting != nil }, set: { if !$0 { deleting = nil } }
      )
    ) {
      Button("Cancel", role: .cancel) { deleting = nil }
      Button("Delete", role: .destructive) {
        guard let post = deleting else { return }
        deleting = nil
        Task { await thread.composition.delete(post) }
      }
    } message: {
      Text("This removes the message from the conversation.")
    }
  }

  private var title: String {
    thread.root.flatMap { ThreadTitle.summary(of: $0.message) } ?? "Thread"
  }

  private func latest() {
    nearBottom = true
    thread.setReading(scenePhase == .active, reader: reader)
    thread.refresh()
  }

  private func row(_ post: MattermostPost) -> some View {
    MessageRowView(
      post: post, grouped: false, author: realtime.authors[post.userID],
      avatar: realtime.avatars[post.userID],
      reactions: thread.reactions.filter { $0.postID == post.id }, emoji: realtime.messageEmoji,
      reactionSession: realtime.reactions, reactionsEnabled: realtime.state == .connected,
      attachments: thread.composition.attachments,
      postIcon: post.overrideIconURL.flatMap { realtime.postIcons[$0] },
      loadPostIcon: realtime.loadPostIcon,
      presence: realtime.presence(for: post.userID), marksReplies: false,
      reactorName: { realtime.authors[$0]?.displayName }, loadReactor: realtime.loadAuthor,
      isOwn: post.userID == thread.composition.userID
    )
    .contextMenu {
      Button("Copy message") {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(post.message, forType: .string)
      }
      if post.userID == thread.composition.userID, !post.isSystem {
        Button("Edit message…") { thread.composition.beginEditing(post) }
          .disabled(thread.composition.isBusy)
        Button("Delete message…", role: .destructive) { deleting = post }
          .disabled(thread.composition.isBusy)
      }
    }
    .task(
      id: "\(post.userID)-\(realtime.state == .connected)-\(realtime.authors[post.userID] == nil)"
    ) {
      await realtime.loadAuthor(post.userID)
    }
  }
}
