import Foundation
import Observation

struct UserSearch: Encodable {
  let term: String
  let limit = 50
  let allowInactive = false
  enum CodingKeys: String, CodingKey {
    case term, limit
    case allowInactive = "allow_inactive"
  }
}

public struct UserPresence: Decodable, Sendable {
  public let userID: String
  public let status: String
  enum CodingKeys: String, CodingKey {
    case userID = "user_id"
    case status
  }
}

/// Directory results exist only while the picker is open. Session fences reject late responses.
@MainActor @Observable public final class DirectMessageSession {
  public private(set) var results: [MattermostUser] = []
  public private(set) var isSearching = false
  public private(set) var isOpening = false
  public private(set) var message: String?
  private var client: MattermostAPIClient?
  private var credential: SessionCredential?
  private var generation = UUID()
  private var searchID = UUID()
  private var publish: (@MainActor (MattermostChannel) async throws -> Void)?
  private var expire: (@MainActor () -> Void)?

  public init() {}

  public func start(
    client: MattermostAPIClient, credential: SessionCredential,
    publish: @escaping @MainActor (MattermostChannel) async throws -> Void,
    expire: @escaping @MainActor () -> Void
  ) {
    stop()
    self.client = client
    self.credential = credential
    self.publish = publish
    self.expire = expire
  }

  public func stop() {
    generation = UUID()
    clearSearch()
    isOpening = false
    client = nil
    credential = nil
    publish = nil
    expire = nil
  }

  public func clearSearch() {
    searchID = UUID()
    results = []
    message = nil
    isSearching = false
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
      results = users.filter { $0.id != credential.userID }
    } catch {
      guard current == generation, request == searchID, !Task.isCancelled else { return }
      handle(error, fallback: "Could not find users. Try again.")
    }
  }

  public func open(userIDs: [String]) async -> Bool {
    guard !isOpening, !userIDs.isEmpty, let client, let credential, let publish else {
      return false
    }
    let current = generation
    isOpening = true
    message = nil
    defer { if current == generation { isOpening = false } }
    do {
      let channel = try await client.openConversation(
        userIDs: userIDs + [credential.userID], token: credential.token)
      guard current == generation, !Task.isCancelled else { return false }
      try await client.setConversationVisible(
        true, channel: channel, userID: credential.userID, token: credential.token)
      guard current == generation, !Task.isCancelled else { return false }
      try await publish(channel)
      guard current == generation, !Task.isCancelled else { return false }
      clearSearch()
      return true
    } catch {
      guard current == generation, !Task.isCancelled else { return false }
      handle(error, fallback: "Could not open conversation. Retry to check or open it again.")
      return false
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
