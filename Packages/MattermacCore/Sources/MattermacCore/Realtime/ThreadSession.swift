import Foundation
import Observation

/// One bounded thread window shared across app views. Read markers are local, session-only hints.
@MainActor @Observable public final class ThreadSession {
  public private(set) var rootID: String?
  public private(set) var channelID: String?
  public private(set) var root: MattermostPost?
  public private(set) var replies: [MattermostPost] = []
  public private(set) var isLoading = false
  public private(set) var hasOlder = true
  public private(set) var browsingHistory = false
  public private(set) var notice: String?
  public private(set) var unread: Set<String> = []
  public private(set) var reactions: Set<MattermostReaction> = []
  /// Server follow state of the open thread; nil until the latest replies load.
  public private(set) var isFollowing: Bool?
  public private(set) var isChangingFollow = false
  private var followTask: Task<Void, Never>?
  private var reactionChanges: [MattermostReaction: Bool] = [:]
  public let composition: MessageComposition
  private let storage: AccountPersistence?
  private var client: MattermostAPIClient?
  private var token: SessionToken?
  private var userID: String?
  private var expire: (@MainActor () -> Void)?
  private var invalidate: (@MainActor () -> Void)?
  private var task: Task<Void, Never>?
  private var generation = UUID()
  private var changes: [String: MattermostPost] = [:]
  private var deleted: Set<String> = []
  private var readers: Set<UUID> = []
  /// Reports a thread read at its latest replies, for server thread read state.
  var onRead: (@MainActor (_ rootID: String, _ channelID: String) -> Void)?
  /// Reports a follow change the server accepted.
  var onFollowChange: (@MainActor (_ rootID: String, _ following: Bool) -> Void)?

  /// True while a window shows this thread's latest replies.
  func isReadingLatest(_ rootID: String) -> Bool {
    self.rootID == rootID && !readers.isEmpty && !browsingHistory
  }

  public init(storage: AccountPersistence?) {
    self.storage = storage
    composition = MessageComposition(storage: storage)
  }

  func start(
    client: MattermostAPIClient, credential: SessionCredential,
    publish: @escaping @MainActor (MattermostPost, Bool) async throws -> Void,
    expire: @escaping @MainActor () -> Void,
    invalidate: @escaping @MainActor () -> Void = {}
  ) {
    self.client = client
    token = try? credential.token
    userID = credential.userID
    self.expire = expire
    self.invalidate = invalidate
    composition.start(client: client, credential: credential, publish: publish, expire: expire)
  }

  public func close() {
    cancelLoad()
    rootID = nil
    channelID = nil
    root = nil
    replies = []
    reactions = []
    hasOlder = true
    browsingHistory = false
    readers = []
    notice = nil
    followTask?.cancel()
    followTask = nil
    isFollowing = nil
    isChangingFollow = false
  }

  func stop() {
    close()
    composition.stop()
    client = nil
    token = nil
    userID = nil
    expire = nil
    invalidate = nil
    unread = []
  }

  func cancelLoad() {
    generation = UUID()
    task?.cancel()
    task = nil
    isLoading = false
    changes = [:]
    deleted = []
    reactionChanges = [:]
  }

  public func open(_ post: MattermostPost) {
    guard !post.isSystem, post.deleteAt == 0 else { return }
    if rootID == post.threadID, channelID == post.channelID {
      refresh()
      return
    }
    close()
    rootID = post.threadID
    channelID = post.channelID
    root = post.rootID.isEmpty ? post : nil
    refresh()
  }

  public func setReading(_ reading: Bool, reader: UUID) {
    if reading { readers.insert(reader) } else { readers.remove(reader) }
    if reading, !browsingHistory, let rootID {
      unread.remove(rootID)
      if let channelID { onRead?(rootID, channelID) }
    }
  }

  /// Follows or unfollows the open thread on the server, which tracks unread replies only for
  /// followed threads while collapsed reply threads are on.
  public func setFollowing(_ following: Bool) {
    guard !isChangingFollow, let rootID, let channelID, let client, let token, let userID,
      let team = composition.commandTeam?(channelID)
    else { return }
    isChangingFollow = true
    notice = nil
    followTask = Task { [weak self] in
      do {
        try await client.setThreadFollowing(
          following, userID: userID, teamID: team, threadID: rootID, token: token)
        guard let self, !Task.isCancelled, self.rootID == rootID else { return }
        self.isChangingFollow = false
        self.followTask = nil
        self.isFollowing = following
        self.onFollowChange?(rootID, following)
      } catch {
        guard let self, !Task.isCancelled, self.rootID == rootID else { return }
        self.isChangingFollow = false
        self.followTask = nil
        if error as? APIError == .unauthorized {
          self.expire?()
        } else {
          self.notice = "Could not \(following ? "follow" : "unfollow") thread. Try again."
        }
      }
    }
  }

  /// A follow change from the server or another window.
  func observeFollow(_ rootID: String, following: Bool) {
    guard self.rootID == rootID, !isChangingFollow else { return }
    isFollowing = following
  }

  public func refresh() { load(older: false) }
  public func loadOlder() { load(older: true) }

  private func load(older: Bool) {
    guard !isLoading, let rootID, let channelID, let client, let token else { return }
    guard !older || hasOlder else { return }
    let cursor = older ? replies.first.map { PostCursor(createdAt: $0.createAt, id: $0.id) } : nil
    guard !older || cursor != nil else { return }
    let current = UUID()
    generation = current
    isLoading = true
    reactionChanges = [:]
    changes = [:]
    deleted = []
    notice = nil
    task = Task { [weak self] in
      guard let self else { return }
      defer {
        if generation == current {
          isLoading = false
          task = nil
          changes = [:]
          deleted = []
          reactionChanges = [:]
        }
      }
      do {
        let prior = replies
        let cacheTicket = try await storage?.cache?.beginImport() ?? .max
        guard generation == current, !Task.isCancelled else { return }
        let page = try await client.threadPosts(rootID: rootID, before: cursor, token: token)
        let baseline = try await client.recoverReactions(page, token: token)
        guard generation == current, !Task.isCancelled else { return }
        guard
          page.posts.values.allSatisfy({
            $0.channelID == channelID && ($0.id == rootID || $0.rootID == rootID)
          })
        else { throw APIError.decodingFailed }
        let rawReplies = page.posts.values.filter { $0.rootID == rootID }
        let oldest = rawReplies.min(by: Self.order)
        // Only a latest page's covered interval is authoritative. Displaced history survives.
        let covered = Set(
          prior.filter { post in
            guard !older else { return false }
            guard rawReplies.count >= 99, let oldest else { return true }
            return (post.createAt, post.id) >= (oldest.createAt, oldest.id)
          }.map(\.id))
        try await storage?.cache?.importPosts(
          Array(page.posts.values), channelID: channelID,
          authoritativeWindow: older ? nil : covered, ticket: cacheTicket,
          updateChannelWindow: false)
        guard generation == current, !Task.isCancelled else { return }
        var values = page.posts
        if let cache = storage?.cache {
          let accepted = try await cache.posts(ids: Array(values.keys), channelID: channelID)
          values = Dictionary(uniqueKeysWithValues: accepted.map { ($0.id, $0) })
        }
        guard generation == current, !Task.isCancelled else { return }
        for (id, post) in changes { values[id] = post }
        for id in deleted { values[id] = nil }
        // Reply totals are metadata and can change without a new root message revision.
        if var acceptedRoot = values[rootID], let total = page.posts[rootID]?.replyCount {
          acceptedRoot.replyCount = total
          values[rootID] = acceptedRoot
        }
        root = values[rootID].flatMap { $0.deleteAt == 0 ? $0 : nil }
        let incoming = values.values.filter { $0.rootID == rootID && $0.deleteAt == 0 }
        if older {
          var combined = Dictionary(uniqueKeysWithValues: replies.map { ($0.id, $0) })
          for post in incoming { combined[post.id] = post }
          for id in deleted { combined[id] = nil }
          replies = Array(combined.values.sorted(by: Self.order).prefix(200))
          browsingHistory = true
        } else {
          replies = Array(incoming.sorted(by: Self.order).suffix(200))
          browsingHistory = false
          // No thread membership omits the flag: not following.
          if !isChangingFollow { isFollowing = page.following[rootID] ?? false }
          if !readers.isEmpty {
            unread.remove(rootID)
            onRead?(rootID, channelID)
          }
        }
        let advanced =
          cursor.map { cursor in
            rawReplies.contains { ($0.createAt, $0.id) < (cursor.createdAt, cursor.id) }
          } ?? !rawReplies.isEmpty
        hasOlder = advanced && rawReplies.count >= 99
        let incomingIDs = Set(page.posts.keys)
        if older {
          reactions = reactions.filter { !incomingIDs.contains($0.postID) }
          reactions.formUnion(baseline)
        } else {
          reactions = Set(baseline)
        }
        for (reaction, added) in reactionChanges {
          if added { reactions.insert(reaction) } else { reactions.remove(reaction) }
        }
        trimReactions()
        if root == nil { notice = "Thread root is unavailable. Refresh to check access." }
      } catch {
        guard generation == current, !Task.isCancelled else { return }
        if error as? APIError == .unauthorized {
          expire?()
        } else if error as? APIError == .forbidden
          || error as? APIError == .http(status: 404, retryAfter: nil)
        {
          root = nil
          replies = []
          reactions = []
          notice = "Thread is unavailable or access was removed."
          if error as? APIError == .forbidden { invalidate?() }
        } else {
          notice = "Could not load thread. Refresh to retry."
        }
      }
    }
  }

  /// Called only after account-fenced synchronization accepts a post revision.
  func observe(_ post: MattermostPost, deleted isDeleted: Bool, live: Bool) {
    if !post.rootID.isEmpty, live, !isDeleted, post.userID != userID,
      post.rootID != rootID || readers.isEmpty || browsingHistory
    {
      if unread.count >= 200, let oldest = unread.sorted().first { unread.remove(oldest) }
      unread.insert(post.rootID)
    }
    guard post.channelID == channelID, post.threadID == rootID else { return }
    // Replying follows the thread on the server.
    if live, !isDeleted, !post.rootID.isEmpty, post.userID == userID, isFollowing != nil {
      observeFollow(post.rootID, following: true)
    }
    if isLoading {
      if changes.count + deleted.count >= 1_000 {
        cancelLoad()
        notice = "Thread changed rapidly. Refresh to recover history."
      } else if isDeleted {
        deleted.insert(post.id)
        changes[post.id] = nil
      } else if !deleted.contains(post.id) {
        changes[post.id] = post
      }
    }
    if post.id == rootID {
      if isDeleted { close() } else if post.updateAt >= (root?.updateAt ?? 0) { root = post }
      return
    }
    if isDeleted {
      reactions = reactions.filter { $0.postID != post.id }
      if replies.contains(where: { $0.id == post.id }), let count = root?.replyCount {
        root?.replyCount = max(0, count - 1)
      }
      replies.removeAll { $0.id == post.id }
      return
    }
    if let index = replies.firstIndex(where: { $0.id == post.id }) {
      if post.updateAt >= replies[index].updateAt { replies[index] = post }
    } else if !browsingHistory {
      if let count = root?.replyCount { root?.replyCount = count + 1 }
      replies.append(post)
      replies = Array(replies.sorted(by: Self.order).suffix(200))
      trimReactions()
    }
  }

  func observeReaction(_ reaction: MattermostReaction, added: Bool) throws {
    guard rootID != nil else { return }
    if isLoading {
      guard reactionChanges.count < 2_000 || reactionChanges[reaction] != nil else {
        throw WebSocketFailure.capacityExceeded
      }
      reactionChanges[reaction] = added
    }
    guard root?.id == reaction.postID || replies.contains(where: { $0.id == reaction.postID })
    else { return }
    if added {
      guard reactions.count < 2_000 || reactions.contains(reaction) else {
        throw WebSocketFailure.capacityExceeded
      }
      reactions.insert(reaction)
    } else {
      reactions.remove(reaction)
    }
  }

  private func trimReactions() {
    let ids = Set(replies.map(\.id) + [root?.id].compactMap { $0 })
    reactions = reactions.filter { ids.contains($0.postID) }
  }

  private static func order(_ lhs: MattermostPost, _ rhs: MattermostPost) -> Bool {
    (lhs.createAt, lhs.id) < (rhs.createAt, rhs.id)
  }
}
