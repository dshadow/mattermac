import Foundation
import Observation

/// Pinned posts of the selected channel: a memory-only snapshot refreshed on channel selection
/// and kept current by live `is_pinned` edits and deletions.
@MainActor @Observable public final class PinnedMessagesSession {
  public private(set) var channelID: String?
  /// Newest first, matching the Mattermost pinned messages panel.
  public private(set) var posts: [MattermostPost] = []
  public private(set) var isLoaded = false
  public private(set) var isLoading = false
  public private(set) var message: String?
  /// The side panel shows the list for `channelID` while this is set.
  public private(set) var isPresented = false
  private var client: MattermostAPIClient?
  private var credential: SessionCredential?
  private var expire: (@MainActor () -> Void)?
  private var generation = UUID()
  /// Live changes that arrive while a load is in flight, applied over its response.
  private var pendingChanges: [String: (post: MattermostPost, deleted: Bool)] = [:]

  nonisolated static let maximumCount = 1_000

  public init() {}

  /// Count for the header badge; nil until the selected channel's list has loaded.
  public func count(for channelID: String) -> Int? {
    self.channelID == channelID && isLoaded ? posts.count : nil
  }

  func start(
    client: MattermostAPIClient, credential: SessionCredential,
    expire: @escaping @MainActor () -> Void
  ) {
    stop()
    self.client = client
    self.credential = credential
    self.expire = expire
  }

  func stop() {
    reset(channelID: nil)
    client = nil
    credential = nil
    expire = nil
  }

  public func show() { isPresented = true }
  public func hide() { isPresented = false }

  /// Loads the channel's pinned posts. Switching channels drops the previous list at once.
  public func load(channelID: String) async {
    guard let client, let credential else { return }
    if self.channelID != channelID { reset(channelID: channelID) }
    let current = UUID()
    generation = current
    isLoading = true
    message = nil
    pendingChanges = [:]
    defer {
      if generation == current {
        isLoading = false
        pendingChanges = [:]
      }
    }
    do {
      let page = try await client.pinnedPosts(channelID: channelID, token: credential.token)
      guard generation == current, !Task.isCancelled else { return }
      var accepted: [String: MattermostPost] = [:]
      for post in page.posts.values
      where post.channelID == channelID && post.deleteAt == 0 && post.isPinned != false {
        accepted[post.id] = post
      }
      for (id, change) in pendingChanges {
        if change.deleted || change.post.isPinned != true {
          accepted[id] = nil
        } else if change.post.updateAt >= (accepted[id]?.updateAt ?? 0) {
          accepted[id] = change.post
        }
      }
      posts = Self.sorted(Array(accepted.values))
      isLoaded = true
    } catch {
      guard generation == current, !Task.isCancelled else { return }
      if error as? APIError == .unauthorized {
        expire?()
      } else if error as? APIError == .forbidden {
        message = "Your server does not permit access to pinned messages."
      } else {
        message = "Pinned messages could not be loaded. Try again."
      }
    }
  }

  /// Applies accepted live post changes: pin, unpin, edit, or delete.
  func observe(_ post: MattermostPost, deleted: Bool) {
    guard post.channelID == channelID else { return }
    if isLoading { pendingChanges[post.id] = (post, deleted) }
    let index = posts.firstIndex { $0.id == post.id }
    if deleted || post.deleteAt > 0 || post.isPinned == false {
      if let index { posts.remove(at: index) }
    } else if let index {
      if post.updateAt >= posts[index].updateAt { posts[index] = post }
    } else if post.isPinned == true, posts.count < Self.maximumCount {
      posts = Self.sorted(posts + [post])
    }
  }

  private func reset(channelID: String?) {
    generation = UUID()
    self.channelID = channelID
    posts = []
    isLoaded = false
    isLoading = false
    message = nil
    isPresented = false
    pendingChanges = [:]
  }

  private static func sorted(_ posts: [MattermostPost]) -> [MattermostPost] {
    posts.sorted { ($0.createAt, $0.id) > ($1.createAt, $1.id) }
  }
}
