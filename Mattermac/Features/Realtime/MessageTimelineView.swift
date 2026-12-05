import MattermacCore
import SwiftUI

struct MessageTimelineView: View {
  let realtime: RealtimeSession
  @Environment(\.openWindow) private var openWindow
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.controlActiveState) private var controlActiveState
  @AppStorage(AppStorageKey.groupMessagesByThread) private var groupByThread = true
  @AppStorage(AppStorageKey.messageBubbles) private var bubbles = true
  @State private var anchor = ScrollPosition(idType: String.self)
  @State private var nearBottom = true
  @State private var unseen = 0
  @State private var initialized = false
  @State private var awaitingInitialRecovery = true
  @State private var scrolling = false
  @State private var readerID = UUID()
  @State private var deleting: MattermostPost?

  /// Grouping hides replies and moves unread threads to the bottom.
  private var arranged: (posts: [MattermostPost], unreadIDs: Set<String>) {
    let all = realtime.synchronization.posts
    guard groupByThread, let channelID = realtime.synchronization.selectedChannelID else {
      return (all, [])
    }
    return ThreadGrouping.arrange(all, unread: realtime.threadInbox.unread(in: channelID))
  }

  private var posts: [MattermostPost] { arranged.posts }

  private var lastPostReactions: Set<MattermostReaction> {
    guard let id = posts.last?.id else { return [] }
    return realtime.synchronization.reactions.filter { $0.postID == id }
  }

  private var visibleRead: ReadReceipt? {
    guard scenePhase == .active, controlActiveState == .key,
      initialized || posts.isEmpty, nearBottom, !scrolling
    else { return nil }
    return realtime.readReceipt
  }

  var body: some View {
    let timeline = arranged
    let posts = timeline.posts
    let roots = bubbles ? replyRoots : [:]
    VStack(spacing: 8) {
      if let error = realtime.historyMessage {
        HStack {
          Text(error)
          Button("Retry") { realtime.loadOlderMessages() }
        }
        .font(.callout).foregroundStyle(.secondary)
      }
      ScrollViewReader { proxy in
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 0) {
            if !posts.isEmpty {
              HStack {
                Spacer()
                if realtime.isLoadingHistory {
                  ProgressView("Loading older messages…").controlSize(.small)
                } else if realtime.hasOlderMessages {
                  Button("Load older messages") {
                    awaitingInitialRecovery = false
                    realtime.loadOlderMessages()
                  }
                  .disabled(realtime.state != .connected)
                } else {
                  Text("Beginning of conversation").foregroundStyle(.secondary)
                }
                Spacer()
              }
              .padding()
            }
            ForEach(Array(posts.enumerated()), id: \.element.id) { index, post in
              let previous = index > 0 ? posts[index - 1] : nil
              let unreadThread = timeline.unreadIDs.contains(post.id)
              let startsUnread =
                unreadThread && !(previous.map { timeline.unreadIDs.contains($0.id) } ?? false)
              // The separator shares the post's scroll identity so anchoring stays post-based.
              VStack(spacing: 0) {
                if startsUnread {
                  DaySeparatorView(title: "Unread threads")
                } else if !unreadThread,
                  let day = MessagePresentation.dayTitle(post, after: previous)
                {
                  DaySeparatorView(title: day)
                }
                MessageRowView(
                  post: post,
                  grouped: !unreadThread && MessagePresentation.groups(post, after: previous),
                  author: realtime.authors[post.userID], avatar: realtime.avatars[post.userID],
                  reactions: realtime.synchronization.reactions.filter { $0.postID == post.id },
                  emoji: realtime.messageEmoji, reactionSession: realtime.reactions,
                  reactionsEnabled: realtime.state == .connected,
                  attachments: realtime.composition.attachments,
                  replyCount: replyCount(post),
                  unreadThread: unreadThread,
                  openThread: { openThread(post) },
                  postIcon: post.overrideIconURL.flatMap { realtime.postIcons[$0] },
                  loadPostIcon: realtime.loadPostIcon,
                  presence: realtime.presence(for: post.userID),
                  reactorName: { realtime.authors[$0]?.displayName },
                  loadReactor: realtime.loadAuthor,
                  isOwn: post.userID == realtime.composition.userID,
                  endsGroup: endsGroup(at: index, in: posts, unreadIDs: timeline.unreadIDs),
                  replyQuote: bubbles ? replyQuote(for: post, roots: roots) : nil
                )
                .contextMenu {
                  Button("Copy message") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(post.message, forType: .string)
                  }
                  if !post.isSystem, let url = realtime.permalink(for: post) {
                    Button("Copy link") { MessageLinks.copy(url) }
                  }
                  if !post.isSystem {
                    Button("Open thread") { openThread(post) }
                  }
                  if post.userID == realtime.composition.userID, !post.isSystem {
                    Button("Edit message…") { realtime.composition.beginEditing(post) }
                      .disabled(realtime.composition.isBusy)
                    Button("Delete message…", role: .destructive) { deleting = post }
                      .disabled(realtime.composition.isBusy)
                  }
                }
                .task(
                  id:
                    "\(post.userID)-\(realtime.state == .connected)-\(realtime.authors[post.userID] == nil)"
                ) {
                  await realtime.loadAuthor(post.userID)
                }
              }
              .id(post.id)
            }
            Color.clear.frame(height: 1).id("timeline-bottom")
          }
          .scrollTargetLayout()
        }
        .scrollPosition($anchor, anchor: .top)
        .defaultScrollAnchor(.bottom, for: .initialOffset)
        .defaultScrollAnchor(.top, for: .sizeChanges)
        .onScrollPhaseChange { _, phase in
          scrolling = phase != .idle
          if phase == .interacting { awaitingInitialRecovery = false }
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
          geometry.contentSize.height - geometry.visibleRect.maxY < 100
        } action: { _, value in
          nearBottom = value
          realtime.synchronization.followLatest(value, reader: readerID)
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
          geometry.visibleRect.minY < 80
        } action: { _, value in
          if value, scrolling, initialized, realtime.historyMessage == nil {
            realtime.loadOlderMessages()
          }
        }
        .onChange(of: posts.last?.id, initial: true) { _, _ in
          if !initialized, !posts.isEmpty {
            initialized = true
            // Keep the target pending until SwiftUI lays out asynchronously loaded posts.
            anchor.scrollTo(edge: .bottom)
          } else if nearBottom, !realtime.synchronization.isBrowsingHistory {
            proxy.scrollTo("timeline-bottom", anchor: .bottom)
          }
        }
        // A first reaction grows the last row without a new post; keep the bottom in view.
        .onChange(of: lastPostReactions) { _, _ in
          if initialized, nearBottom, !realtime.synchronization.isBrowsingHistory {
            proxy.scrollTo("timeline-bottom", anchor: .bottom)
          }
        }
        .onChange(of: realtime.state == .connected, initial: true) { _, connected in
          guard connected, awaitingInitialRecovery else { return }
          awaitingInitialRecovery = false
          // Cached posts can fit before recovery expands the timeline. That layout change
          // must not turn the initial first-visible post into a permanent reading anchor.
          if !posts.isEmpty, !realtime.synchronization.isBrowsingHistory {
            anchor.scrollTo(edge: .bottom)
          }
        }
        .onChange(of: realtime.synchronization.arrivalRevision) { _, _ in
          if !nearBottom || realtime.synchronization.isBrowsingHistory { unseen += 1 }
        }
        .onChange(of: realtime.composition.lastSentPost?.id) { _, _ in
          guard let post = realtime.composition.lastSentPost,
            post.channelID == realtime.synchronization.selectedChannelID
          else { return }
          unseen = 0
          nearBottom = true
          if realtime.synchronization.isBrowsingHistory
            || realtime.synchronization.hasDeferredMessages
          {
            initialized = false
            realtime.showRecentMessages()
          } else {
            proxy.scrollTo("timeline-bottom", anchor: .bottom)
          }
        }
        .overlay {
          if posts.isEmpty {
            if realtime.state == .connecting || realtime.state == .synchronizing
              || realtime.isLoadingChannel
            {
              ProgressView("Loading messages…")
            } else {
              ContentUnavailableView(
                "No messages", systemImage: "bubble.left.and.bubble.right",
                description: Text("Reconnect to retry if messages could not be loaded."))
            }
          }
        }
      }
      if unseen > 0 || realtime.synchronization.isBrowsingHistory
        || realtime.synchronization.hasDeferredMessages
      {
        Button(unseen > 0 ? "\(unseen) new messages · Latest messages" : "Latest messages") {
          unseen = 0
          initialized = false
          nearBottom = true
          realtime.showRecentMessages()
        }
      }
      if !realtime.synchronization.typing.isEmpty {
        Text("Someone is typing…").font(.caption).foregroundStyle(.secondary)
      }
    }
    .accessibilityLabel("Channel message history")
    .onChange(of: scenePhase == .active && controlActiveState == .key && nearBottom, initial: true)
    {
      _, visible in
      realtime.notifications.setVisibleChannel(
        visible ? realtime.synchronization.selectedChannelID : nil, reader: readerID)
    }
    .task(id: visibleRead) {
      if let receipt = visibleRead { await realtime.acknowledgeRead(receipt) }
    }
    .sheet(
      item: Binding(
        get: { realtime.composition.editing },
        set: { if $0 == nil { realtime.composition.cancelEditing() } }
      )
    ) { post in
      MessageEditView(
        composition: realtime.composition, post: post, reactions: realtime.reactions,
        emoji: realtime.messageEmoji)
    }
    .alert(
      "Delete message?",
      isPresented: Binding(
        get: { deleting != nil }, set: { if !$0 { deleting = nil } }
      )
    ) {
      Button("Cancel", role: .cancel) { deleting = nil }
      Button("Delete", role: .destructive) {
        guard let post = deleting else { return }
        deleting = nil
        Task { await realtime.composition.delete(post) }
      }
    } message: {
      Text("This removes the message from the conversation.")
    }
    .onDisappear {
      realtime.synchronization.followLatest(true, reader: readerID)
      realtime.notifications.setVisibleChannel(nil, reader: readerID)
    }
  }

  /// Loaded thread roots by ID, for reply quotes in bubble mode.
  private var replyRoots: [String: MattermostPost] {
    let all = realtime.synchronization.posts
    let rootIDs = Set(all.lazy.map(\.rootID).filter { !$0.isEmpty })
    guard !rootIDs.isEmpty else { return [:] }
    return Dictionary(
      all.lazy.filter { rootIDs.contains($0.id) }.map { ($0.id, $0) },
      uniquingKeysWith: { first, _ in first })
  }

  /// The row is the last of its author run: the next row starts a new group or is absent.
  private func endsGroup(at index: Int, in posts: [MattermostPost], unreadIDs: Set<String>)
    -> Bool
  {
    guard index + 1 < posts.count else { return true }
    let next = posts[index + 1]
    return unreadIDs.contains(next.id) || !MessagePresentation.groups(next, after: posts[index])
  }

  private func replyQuote(for post: MattermostPost, roots: [String: MattermostPost])
    -> ReplyQuote?
  {
    guard !post.rootID.isEmpty, let root = roots[post.rootID] else { return nil }
    return ReplyQuote(
      authorID: root.userID,
      author: root.overrideUsername ?? realtime.authors[root.userID]?.displayName
        ?? "Unknown author",
      text: MessagePresentation.quoteSnippet(root.message))
  }

  private func replyCount(_ post: MattermostPost) -> Int {
    if realtime.thread.rootID == post.id {
      return max(realtime.thread.root?.replyCount ?? 0, realtime.thread.replies.count)
    }
    let loaded = realtime.synchronization.posts.filter { $0.rootID == post.id }.count
    return max(post.replyCount ?? 0, loaded)
  }

  private func openThread(_ post: MattermostPost) { openWindow.thread(post, in: realtime) }
}
