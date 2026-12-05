import Foundation
import Observation

/// A followed thread with replies the user has not read yet.
public struct UnreadThread: Sendable, Equatable {
  public let rootID: String
  public var channelID: String
  /// Nil until the root post is known; such threads stay hidden from the timeline.
  public var root: MattermostPost?
  public var unreadReplies: Int64
  public var lastReplyAt: Int64

  public init(
    rootID: String, channelID: String, root: MattermostPost?, unreadReplies: Int64,
    lastReplyAt: Int64
  ) {
    self.rootID = rootID
    self.channelID = channelID
    self.root = root
    self.unreadReplies = unreadReplies
    self.lastReplyAt = lastReplyAt
  }
}

/// Unread threads for "Group messages by thread". Server thread state when the server tracks it
/// (collapsed reply threads), merged with live local hints otherwise. Session-only and bounded.
@MainActor @Observable public final class ThreadInbox {
  public static let maximumCount = 200
  static let maximumTeams = 20
  static let maximumRootLoads = 8

  public private(set) var threads: [String: UnreadThread] = [:] {
    didSet {
      let ids = Set(threads.values.filter { $0.root != nil }.map(\.channelID))
      if ids != unreadChannelIDs { unreadChannelIDs = ids }
    }
  }
  /// Channels with an unread thread whose root is known, so the timeline can show it.
  private var unreadChannelIDs: Set<String> = []
  public private(set) var isEnabled = false
  private var client: MattermostAPIClient?
  private var token: SessionToken?
  private var userID: String?
  private var teamFor: (@MainActor (String) -> String?)?
  private var expire: (@MainActor () -> Void)?
  /// Fences refresh responses.
  private var generation = UUID()
  /// Fences everything else; changes only on stop or disable.
  private var epoch = UUID()
  private var refreshTask: Task<Void, Never>?
  private var loadingRoots: Set<String> = []
  /// Threads known followed this session. The server tracks unread replies only for followed
  /// threads, so live replies to any other thread add no local hints; threads followed before
  /// the session arrive through refresh and `thread_updated`.
  private var followed: Set<String> = []
  private var now: @Sendable () -> Date = { Date() }

  public init() {}

  func start(
    client: MattermostAPIClient, credential: SessionCredential,
    team: @escaping @MainActor (String) -> String?,
    expire: @escaping @MainActor () -> Void,
    now: @escaping @Sendable () -> Date = { Date() }
  ) {
    self.client = client
    token = try? credential.token
    userID = credential.userID
    teamFor = team
    self.expire = expire
    self.now = now
  }

  func stop() {
    generation = UUID()
    epoch = UUID()
    refreshTask?.cancel()
    refreshTask = nil
    loadingRoots = []
    followed = []
    threads = [:]
    client = nil
    token = nil
    userID = nil
    teamFor = nil
    expire = nil
  }

  /// Disabling forgets local state; the server keeps its own thread read state.
  func setEnabled(_ enabled: Bool) {
    guard enabled != isEnabled else { return }
    isEnabled = enabled
    if !enabled {
      generation = UUID()
      epoch = UUID()
      refreshTask?.cancel()
      refreshTask = nil
      loadingRoots = []
      followed = []
      threads = [:]
    }
  }

  /// Unread roots of one channel, oldest activity first.
  public func unread(in channelID: String) -> [UnreadThread] {
    threads.values.filter { $0.channelID == channelID }
      .sorted { ($0.lastReplyAt, $0.rootID) < ($1.lastReplyAt, $1.rootID) }
  }

  /// Root-only channel counts omit thread replies, so an unread thread marks its channel unread.
  /// Muted channels keep their server badge.
  public func badge(_ badge: NavigationBadge?, channelID: String) -> NavigationBadge? {
    guard badge?.unread != true, badge?.muted != true, unreadChannelIDs.contains(channelID)
    else { return badge }
    return NavigationBadge(
      unread: true, mentions: badge?.mentions ?? 0, messages: badge?.messages ?? 0)
  }

  /// Replaces local state with the server's unread threads of every listed team. A failing team
  /// keeps the result non-authoritative, so local hints are merged instead of dropped.
  func refresh(teamIDs: [String]) {
    guard isEnabled, let client, let token, let userID else { return }
    refreshTask?.cancel()
    let current = UUID()
    generation = current
    let started = Int64(now().timeIntervalSince1970 * 1000)
    let teams = Array(Set(teamIDs.filter { !$0.isEmpty }).sorted().prefix(Self.maximumTeams))
    guard !teams.isEmpty else { return }
    refreshTask = Task { [weak self] in
      var merged: [String: UnreadThread] = [:]
      var complete = true
      for team in teams {
        do {
          for thread in try await client.unreadThreads(userID: userID, teamID: team, token: token)
          where thread.unreadReplies > 0 {
            guard let post = thread.post, post.deleteAt == 0 else { continue }
            merged[thread.id] = UnreadThread(
              rootID: thread.id, channelID: post.channelID, root: post,
              unreadReplies: thread.unreadReplies, lastReplyAt: thread.lastReplyAt)
          }
        } catch {
          guard let self, self.generation == current, !Task.isCancelled else { return }
          if error as? APIError == .unauthorized {
            self.expire?()
            return
          }
          complete = false
        }
      }
      guard let self, self.generation == current, !Task.isCancelled else { return }
      self.refreshTask = nil
      // Live replies that arrived during the request are newer than the server snapshot.
      for (id, local) in self.threads where !complete || local.lastReplyAt >= started {
        if let server = merged[id] {
          merged[id]?.unreadReplies = max(server.unreadReplies, local.unreadReplies)
          merged[id]?.lastReplyAt = max(server.lastReplyAt, local.lastReplyAt)
        } else {
          merged[id] = local
        }
      }
      self.threads = Self.bounded(merged)
      for thread in self.threads.values where thread.root == nil { self.loadRoot(thread.rootID) }
    }
  }

  /// Called only for revisions accepted by account-fenced synchronization.
  /// `reading` is true while some window shows the thread's latest replies.
  func observe(_ post: MattermostPost, deleted: Bool, live: Bool, reading: Bool) {
    guard isEnabled else { return }
    if post.rootID.isEmpty {
      if deleted {
        threads[post.id] = nil
      } else if threads[post.id] != nil, post.updateAt >= (threads[post.id]?.root?.updateAt ?? 0) {
        threads[post.id]?.root = post
      }
      return
    }
    guard !deleted else { return }
    // The server marks a thread read when the user replies to it.
    // A new reply also follows it again.
    if post.userID == userID {
      threads[post.rootID] = nil
      if (post.editAt ?? 0) == 0 { follow(post.rootID) }
      return
    }
    guard live, !post.isSystem else { return }
    if reading {
      markRead(post.rootID, channelID: post.channelID, at: post.createAt)
      return
    }
    // Server unread entries exist only for followed threads.
    guard followed.contains(post.rootID) || threads[post.rootID] != nil else { return }
    var thread =
      threads[post.rootID]
      ?? UnreadThread(
        rootID: post.rootID, channelID: post.channelID, root: nil, unreadReplies: 0,
        lastReplyAt: 0)
    thread.unreadReplies += 1
    thread.lastReplyAt = max(thread.lastReplyAt, post.createAt)
    threads[post.rootID] = thread
    threads = Self.bounded(threads)
    if threads[post.rootID]?.root == nil { loadRoot(post.rootID) }
  }

  /// The server tracks unread replies only for followed threads.
  func setFollowing(_ rootID: String, following: Bool) {
    guard isEnabled, !rootID.isEmpty else { return }
    if following {
      follow(rootID)
    } else {
      threads[rootID] = nil
      followed.remove(rootID)
    }
  }

  private func follow(_ rootID: String) {
    if !followed.contains(rootID), followed.count >= Self.maximumCount, let any = followed.first {
      followed.remove(any)
    }
    followed.insert(rootID)
  }

  /// Supplies a root already loaded elsewhere, saving a request.
  func provideRoot(_ post: MattermostPost) {
    guard post.rootID.isEmpty, post.deleteAt == 0, threads[post.id]?.root == nil else { return }
    threads[post.id]?.root = post
  }

  /// Clears the hint locally and, for server-tracked threads, on the server too.
  public func markRead(_ rootID: String, channelID: String? = nil, at timestamp: Int64? = nil) {
    guard isEnabled else { return }
    let thread = threads.removeValue(forKey: rootID)
    guard thread != nil || timestamp != nil, let client, let token, let userID else { return }
    guard let channelID = channelID ?? thread?.channelID else { return }
    guard let team = teamFor?(channelID) else { return }
    let stamp = max(timestamp ?? 0, Int64(now().timeIntervalSince1970 * 1000))
    let current = epoch
    Task { [weak self] in
      do {
        try await client.markThreadRead(
          userID: userID, teamID: team, threadID: rootID, timestamp: stamp, token: token)
      } catch {
        // Servers without collapsed reply threads reject this; local state already changed.
        guard let self, self.epoch == current else { return }
        if error as? APIError == .unauthorized { self.expire?() }
      }
    }
  }

  /// `thread_updated` and `thread_read_changed` from the server's per-user thread tracking.
  func apply(_ event: WebSocketEvent, teamIDs: [String]) {
    guard isEnabled else { return }
    switch event.event {
    case "thread_read_changed":
      guard let id = event.data?.threadID, !id.isEmpty else {
        refresh(teamIDs: teamIDs)
        return
      }
      if let unread = event.data?.unreadReplies, unread > 0 {
        threads[id]?.unreadReplies = unread
      } else {
        threads[id] = nil
      }
    case "thread_updated":
      guard let thread = try? event.embedded(event.data?.thread, as: UserThread.self) else {
        return
      }
      guard thread.unreadReplies > 0 else {
        threads[thread.id] = nil
        return
      }
      // The server sends unread thread updates only for followed threads.
      follow(thread.id)
      let root = thread.post.flatMap { $0.deleteAt == 0 ? $0 : nil } ?? threads[thread.id]?.root
      guard let channelID = root?.channelID ?? threads[thread.id]?.channelID else { return }
      threads[thread.id] = UnreadThread(
        rootID: thread.id, channelID: channelID, root: root,
        unreadReplies: thread.unreadReplies, lastReplyAt: thread.lastReplyAt)
      threads = Self.bounded(threads)
      if threads[thread.id]?.root == nil { loadRoot(thread.id) }
    default: break
    }
  }

  private func loadRoot(_ rootID: String) {
    guard let client, let token, !loadingRoots.contains(rootID),
      loadingRoots.count < Self.maximumRootLoads
    else { return }
    loadingRoots.insert(rootID)
    let current = epoch
    Task { [weak self] in
      let result: Result<MattermostPost, any Error>
      do {
        result = .success(try await client.post(id: rootID, token: token))
      } catch {
        result = .failure(error)
      }
      guard let self, self.epoch == current else { return }
      self.loadingRoots.remove(rootID)
      switch result {
      case .success(let post) where post.rootID.isEmpty:
        if self.threads[rootID] != nil { self.threads[rootID]?.root = post }
      case .failure(let error) where error as? APIError == .unauthorized:
        self.expire?()
      default:
        // Deleted, inaccessible or not a root: nothing to show.
        self.threads[rootID] = nil
      }
    }
  }

  private static func bounded(_ values: [String: UnreadThread]) -> [String: UnreadThread] {
    guard values.count > maximumCount else { return values }
    let kept = values.values
      .sorted { ($0.lastReplyAt, $0.rootID) > ($1.lastReplyAt, $1.rootID) }
      .prefix(maximumCount)
    return Dictionary(uniqueKeysWithValues: kept.map { ($0.rootID, $0) })
  }
}

/// Channel timeline presentation for "Group messages by thread".
public enum ThreadGrouping {
  /// Hides replies and moves roots of unread threads, in activity order, below everything else.
  /// Returns the arranged posts and the identifiers of the moved unread roots.
  public static func arrange(_ posts: [MattermostPost], unread: [UnreadThread])
    -> (posts: [MattermostPost], unreadIDs: Set<String>)
  {
    let loaded = Dictionary(
      posts.filter(\.rootID.isEmpty).map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    var moved: [MattermostPost] = []
    var ids: Set<String> = []
    for thread in unread where !ids.contains(thread.rootID) {
      guard let root = loaded[thread.rootID] ?? thread.root, root.deleteAt == 0 else { continue }
      moved.append(root)
      ids.insert(root.id)
    }
    let kept = posts.filter { $0.rootID.isEmpty && !ids.contains($0.id) }
    return (kept + moved, ids)
  }
}
