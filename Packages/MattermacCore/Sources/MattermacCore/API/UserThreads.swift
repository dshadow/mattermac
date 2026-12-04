import Foundation

/// A followed thread from the collapsed reply threads API. Participants are not retained.
public struct UserThread: Decodable, Sendable, Equatable {
  public let id: String
  public let unreadReplies: Int64
  public let unreadMentions: Int64
  public let lastReplyAt: Int64
  public let post: MattermostPost?

  public init(
    id: String, unreadReplies: Int64, unreadMentions: Int64 = 0, lastReplyAt: Int64,
    post: MattermostPost?
  ) {
    self.id = id
    self.unreadReplies = unreadReplies
    self.unreadMentions = unreadMentions
    self.lastReplyAt = lastReplyAt
    self.post = post
  }

  enum CodingKeys: String, CodingKey {
    case id, post
    case unreadReplies = "unread_replies"
    case unreadMentions = "unread_mentions"
    case lastReplyAt = "last_reply_at"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    unreadReplies = try container.decodeIfPresent(Int64.self, forKey: .unreadReplies) ?? 0
    unreadMentions = try container.decodeIfPresent(Int64.self, forKey: .unreadMentions) ?? 0
    lastReplyAt = try container.decodeIfPresent(Int64.self, forKey: .lastReplyAt) ?? 0
    post = try? container.decodeIfPresent(MattermostPost.self, forKey: .post)
  }
}

private struct UserThreadList: Decodable {
  let threads: [UserThread]?
}

private struct DisplayPreference: Encodable {
  let userID: String
  let category = "display_settings"
  let name = "collapsed_reply_threads"
  let value: String

  enum CodingKeys: String, CodingKey {
    case userID = "user_id"
    case category, name, value
  }
}

extension MattermostAPIClient {
  public static let unreadThreadPageSize = 100

  /// Followed threads with unread replies in one team, including direct and group messages.
  /// The server tracks these only while collapsed reply threads are enabled for the account.
  public func unreadThreads(userID: String, teamID: String, token: SessionToken) async throws
    -> [UserThread]
  {
    guard !userID.isEmpty, !teamID.isEmpty else { throw APIError.invalidConfiguration }
    let list: UserThreadList = try decode(
      await send(
        .userThreads, path: ["users", userID, "teams", teamID, "threads"],
        query: [
          URLQueryItem(name: "unread", value: "true"),
          URLQueryItem(name: "extended", value: "false"),
          URLQueryItem(name: "per_page", value: String(Self.unreadThreadPageSize)),
        ], token: token))
    let threads = list.threads ?? []
    guard threads.count <= Self.unreadThreadPageSize,
      threads.allSatisfy({ !$0.id.isEmpty && ($0.post.map { $0.id == $0.threadID } ?? true) })
    else { throw APIError.decodingFailed }
    return threads
  }

  /// `timestamp` is milliseconds since the Unix epoch; replies up to it become read.
  public func markThreadRead(
    userID: String, teamID: String, threadID: String, timestamp: Int64, token: SessionToken
  ) async throws {
    guard !userID.isEmpty, !teamID.isEmpty, !threadID.isEmpty, timestamp > 0 else {
      throw APIError.invalidConfiguration
    }
    _ = try await send(
      .markThreadRead,
      path: ["users", userID, "teams", teamID, "threads", threadID, "read", String(timestamp)],
      token: token)
  }

  /// Follows or unfollows a thread, so its replies do or do not count as unread for the user.
  public func setThreadFollowing(
    _ following: Bool, userID: String, teamID: String, threadID: String, token: SessionToken
  ) async throws {
    guard !userID.isEmpty, !teamID.isEmpty, !threadID.isEmpty else {
      throw APIError.invalidConfiguration
    }
    _ = try await send(
      following ? .followThread : .unfollowThread,
      path: ["users", userID, "teams", teamID, "threads", threadID, "following"], token: token)
  }

  /// The account-wide "Collapsed Reply Threads" display setting the official clients use.
  public func setCollapsedReplyThreads(_ enabled: Bool, userID: String, token: SessionToken)
    async throws
  {
    guard !userID.isEmpty else { throw APIError.invalidConfiguration }
    _ = try await send(
      .savePreferences, path: ["users", userID, "preferences"], token: token,
      body: encode([DisplayPreference(userID: userID, value: enabled ? "on" : "off")]))
  }
}
