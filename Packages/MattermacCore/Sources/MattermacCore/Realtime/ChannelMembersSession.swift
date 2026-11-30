import Foundation
import Observation

public struct ChannelMemberEntry: Identifiable, Equatable, Sendable {
  public let user: MattermostUser
  public var isAdmin: Bool
  public var id: String { user.id }

  public init(user: MattermostUser, isAdmin: Bool) {
    self.user = user
    self.isAdmin = isAdmin
  }

  /// System admins administer every channel, so official clients list them as channel admins
  /// even when their channel membership carries only `channel_user`.
  public var isSystemAdmin: Bool {
    (user.roles ?? "").split(separator: " ").contains("system_admin")
  }

  public var isListedAsAdmin: Bool { isAdmin || isSystemAdmin }

  public var displayName: String {
    let full = [user.firstName, user.lastName].compactMap { $0 }.filter { !$0.isEmpty }
      .joined(separator: " ")
    return full.isEmpty ? "@" + user.username : full + " (@" + user.username + ")"
  }

  /// Case-insensitive username order, with the user ID as a stable tie-breaker.
  public static func sorted(_ entries: [Self]) -> [Self] {
    entries.sorted {
      let order = $0.user.username.localizedCaseInsensitiveCompare($1.user.username)
      return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
    }
  }
}

/// Channel roster exists only while the members sheet is open. Writes publish after the server
/// confirms them; session fences reject late responses for a previous channel or account.
@MainActor @Observable public final class ChannelMembersSession {
  public private(set) var channelID: String?
  public private(set) var entries: [ChannelMemberEntry] = []
  public private(set) var results: [MattermostUser] = []
  public private(set) var isLoading = false
  public private(set) var isSearching = false
  public private(set) var pending: Set<String> = []
  public private(set) var message: String?
  public private(set) var currentUserID: String?
  private var client: MattermostAPIClient?
  private var credential: SessionCredential?
  private var generation = UUID()
  private var searchID = UUID()
  private var changed: (@MainActor (String) -> Void)?
  private var expire: (@MainActor () -> Void)?

  static let maximumPages = 50

  public init() {}

  public var admins: [ChannelMemberEntry] { entries.filter(\.isListedAsAdmin) }
  public var members: [ChannelMemberEntry] { entries.filter { !$0.isListedAsAdmin } }

  func start(
    client: MattermostAPIClient, credential: SessionCredential,
    changed: @escaping @MainActor (String) -> Void,
    expire: @escaping @MainActor () -> Void
  ) {
    stop()
    self.client = client
    self.credential = credential
    currentUserID = credential.userID
    self.changed = changed
    self.expire = expire
  }

  func stop() {
    close()
    client = nil
    credential = nil
    currentUserID = nil
    changed = nil
    expire = nil
  }

  public func close() {
    generation = UUID()
    channelID = nil
    entries = []
    pending = []
    message = nil
    isLoading = false
    clearSearch()
  }

  public func clearSearch() {
    searchID = UUID()
    results = []
    isSearching = false
  }

  public func load(channelID id: String) async {
    close()
    guard !id.isEmpty, let client, let credential else { return }
    channelID = id
    let current = generation
    isLoading = true
    defer { if current == generation { isLoading = false } }
    do {
      var records: [ChannelMemberRecord] = []
      for page in 0..<Self.maximumPages {
        let batch = try await client.channelMembers(
          channelID: id, page: page, token: credential.token)
        guard current == generation, !Task.isCancelled else { return }
        records += batch
        if batch.count < MattermostAPIClient.channelMembersPageSize { break }
      }
      var users: [String: MattermostUser] = [:]
      let ids = Array(Set(records.map(\.userID))).sorted()
      for offset in stride(from: 0, to: ids.count, by: 200) {
        let batch = Array(ids[offset..<min(offset + 200, ids.count)])
        for user in try await client.users(ids: batch, token: credential.token) {
          users[user.id] = user
        }
        guard current == generation, !Task.isCancelled else { return }
      }
      entries = ChannelMemberEntry.sorted(
        records.compactMap { record in
          users[record.userID].flatMap {
            ($0.deleteAt ?? 0) > 0 ? nil : ChannelMemberEntry(user: $0, isAdmin: record.isAdmin)
          }
        })
    } catch {
      guard current == generation, !Task.isCancelled else { return }
      handle(error, fallback: "Could not load channel members. Try again.")
    }
  }

  public func search(_ term: String) async {
    clearSearch()
    let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty, let client, let credential else { return }
    let current = generation
    let request = searchID
    isSearching = true
    defer { if request == searchID { isSearching = false } }
    do {
      try await Task.sleep(for: .milliseconds(300))
      let users = try await client.searchUsers(term: term, token: credential.token)
      guard current == generation, request == searchID, !Task.isCancelled else { return }
      let existing = Set(entries.map(\.id))
      results = users.filter { !existing.contains($0.id) }
    } catch {
      guard current == generation, request == searchID, !Task.isCancelled else { return }
      handle(error, fallback: "Could not find users. Try again.")
    }
  }

  public func add(_ user: MattermostUser) async {
    await mutate(user.id, fallback: "Could not add @\(user.username). Try again.") {
      client, channelID, token in
      try await client.addChannelMember(channelID: channelID, userID: user.id, token: token)
    } publish: { session in
      session.results.removeAll { $0.id == user.id }
      session.entries = ChannelMemberEntry.sorted(
        session.entries + [ChannelMemberEntry(user: user, isAdmin: false)])
    }
  }

  public func remove(_ entry: ChannelMemberEntry) async {
    guard entry.id != currentUserID else { return }
    await mutate(entry.id, fallback: "Could not remove @\(entry.user.username). Try again.") {
      client, channelID, token in
      try await client.removeChannelMember(channelID: channelID, userID: entry.id, token: token)
    } publish: { session in
      session.entries.removeAll { $0.id == entry.id }
    }
  }

  public func setAdmin(_ admin: Bool, for entry: ChannelMemberEntry) async {
    guard entry.isAdmin != admin else { return }
    await mutate(entry.id, fallback: "Could not change the role of @\(entry.user.username).") {
      client, channelID, token in
      try await client.setChannelAdmin(admin, channelID: channelID, userID: entry.id, token: token)
    } publish: { session in
      if let index = session.entries.firstIndex(where: { $0.id == entry.id }) {
        session.entries[index].isAdmin = admin
      }
    }
  }

  private func mutate(
    _ userID: String, fallback: String,
    request: (MattermostAPIClient, String, SessionToken) async throws -> Void,
    publish: (ChannelMembersSession) -> Void
  ) async {
    guard !pending.contains(userID), let client, let credential, let channelID else { return }
    let current = generation
    pending.insert(userID)
    message = nil
    defer { if current == generation { pending.remove(userID) } }
    do {
      try await request(client, channelID, credential.token)
      guard current == generation else { return }
      publish(self)
      changed?(channelID)
    } catch {
      guard current == generation else { return }
      handle(error, fallback: fallback)
    }
  }

  private func handle(_ error: any Error, fallback: String) {
    if error as? APIError == .unauthorized {
      expire?()
    } else if error as? APIError == .forbidden {
      message = "Your server does not permit this action."
    } else {
      message = fallback
    }
  }
}
