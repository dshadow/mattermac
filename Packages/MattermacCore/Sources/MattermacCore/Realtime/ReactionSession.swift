import Foundation
import Observation

public struct ReactionSummary: Identifiable, Equatable, Sendable {
  public let name: String
  public let count: Int
  public let isOwn: Bool
  /// Other reacting users, sorted for stable presentation; the own user is `isOwn`.
  public let userIDs: [String]
  public var id: String { name }

  /// Names listed in the tooltip before the rest collapse into "N others".
  public static let namedReactorLimit = 10

  public static func group(_ reactions: Set<MattermostReaction>, userID: String?) -> [Self] {
    Dictionary(grouping: reactions, by: \.emojiName).map { name, values in
      let ids = Set(values.map(\.userID))
      return Self(
        name: name, count: ids.count, isOwn: userID.map(ids.contains) ?? false,
        userIDs: ids.filter { $0 != userID }.sorted())
    }.sorted { $0.name < $1.name }
  }

  /// "You, Alice and 2 others reacted with :+1:". Unloaded users count among the others.
  public func reactorsDescription(name: (String) -> String?) -> String {
    let shown = userIDs.prefix(Self.namedReactorLimit)
    var names = (isOwn ? ["You"] : []) + shown.compactMap(name)
    let others = count - names.count
    if others > 0 { names.append(others == 1 ? "1 other" : "\(others) others") }
    let list =
      names.count > 1
      ? names.dropLast().joined(separator: ", ") + " and " + names[names.count - 1]
      : names.first ?? ""
    return "\(list) reacted with :\(self.name):"
  }
}

/// Confirmed writes only. Socket echoes supersede HTTP acknowledgements; no automatic retries.
@MainActor @Observable public final class ReactionSession {
  public private(set) var pending: Set<String> = []
  public private(set) var notices: [String: String] = [:]
  public private(set) var userID: String?
  private var client: MattermostAPIClient?
  private var token: SessionToken?
  private var generation = UUID()
  private var observed: Set<MattermostReaction> = []
  private var catalog: [MattermostEmoji]?
  private var publish: (@MainActor (MattermostReaction, Bool, String) async throws -> Void)?
  private var expire: (@MainActor () -> Void)?

  public init() {}

  func start(
    client: MattermostAPIClient, credential: SessionCredential,
    publish: @escaping @MainActor (MattermostReaction, Bool, String) async throws -> Void,
    expire: @escaping @MainActor () -> Void
  ) {
    stop()
    self.client = client
    token = try? credential.token
    userID = credential.userID
    self.publish = publish
    self.expire = expire
  }

  func cancelPending() {
    generation = UUID()
    pending = []
    observed = []
    notices = [:]
  }

  func stop() {
    cancelPending()
    client = nil
    token = nil
    catalog = nil
    userID = nil
    publish = nil
    expire = nil
  }

  func observe(_ reaction: MattermostReaction) {
    if pending.contains(reaction.postID), observed.count < 2_000 { observed.insert(reaction) }
  }

  public func set(_ name: String, on post: MattermostPost, added: Bool) async {
    guard !post.isSystem, post.deleteAt == 0, !pending.contains(post.id), pending.count < 32,
      name.range(of: #"^[a-zA-Z0-9_+\-]{1,64}$"#, options: .regularExpression) != nil,
      let client, let token, let userID, let publish
    else { return }
    let current = generation
    let reaction = MattermostReaction(userID: userID, postID: post.id, emojiName: name)
    pending.insert(post.id)
    if notices.count >= 32 { notices = [:] }
    notices[post.id] = nil
    defer {
      if generation == current {
        pending.remove(post.id)
        observed = observed.filter { $0.postID != post.id }
      }
    }
    do {
      if added {
        try await client.addReaction(reaction, token: token)
      } else {
        try await client.removeReaction(reaction, token: token)
      }
      guard generation == current, !Task.isCancelled else { return }
      if !observed.contains(reaction) { try await publish(reaction, added, post.channelID) }
    } catch {
      guard generation == current, !Task.isCancelled else { return }
      if error as? APIError == .unauthorized {
        expire?()
      } else {
        notices[post.id] = "Could not confirm reaction. Reconnect to refresh before retrying."
      }
    }
  }

  /// Every custom emoji on the server, cached for this session. Bounded to 5,000 entries.
  public func allCustomEmoji() async throws -> [MattermostEmoji] {
    if let catalog { return catalog }
    guard let client, let token else { return [] }
    let current = generation
    do {
      var values: [MattermostEmoji] = []
      for page in 0..<25 {
        let batch = try await client.listEmoji(page: page, token: token)
        guard generation == current, !Task.isCancelled else { throw CancellationError() }
        values += batch
        if batch.count < 200 { break }
      }
      catalog = values
      return values
    } catch {
      guard generation == current, !Task.isCancelled else { throw CancellationError() }
      if error as? APIError == .unauthorized { expire?() }
      throw error
    }
  }

  public func customEmoji(matching term: String) async throws -> [MattermostEmoji] {
    guard let client, let token else { return [] }
    let current = generation
    do {
      let values = try await client.searchEmoji(term: term, token: token)
      guard generation == current, !Task.isCancelled else { throw CancellationError() }
      return values
    } catch {
      guard generation == current, !Task.isCancelled else { throw CancellationError() }
      if error as? APIError == .unauthorized { expire?() }
      throw error
    }
  }
}
