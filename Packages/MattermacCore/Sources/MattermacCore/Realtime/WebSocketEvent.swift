import Foundation

/// Decode only supported payloads; unknown event data is discarded, not retained or logged.
public struct WebSocketEvent: Decodable, Sendable {
  public let event: String?
  public let sequence: Int64?
  public let replySequence: Int64?
  public let status: String?
  public let data: Payload?
  public let broadcast: Broadcast?

  public struct Broadcast: Decodable, Sendable {
    public let channelID: String?
    /// Set when the server addresses the event to one user only.
    public let userID: String?
    public let teamID: String?
    enum CodingKeys: String, CodingKey {
      case channelID = "channel_id"
      case userID = "user_id"
      case teamID = "team_id"
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      channelID = try? container.decodeIfPresent(String.self, forKey: .channelID)
      userID = try? container.decodeIfPresent(String.self, forKey: .userID)
      teamID = try? container.decodeIfPresent(String.self, forKey: .teamID)
    }
  }

  public struct Payload: Decodable, Sendable {
    public let post: String?
    public let reaction: String?
    public let userID: String?
    public let channelID: String?
    public let teamID: String?
    public let status: String?
    public let mentions: String?
    public let postID: String?
    /// `user_updated` embeds the user object; only its identifier is retained.
    public let updatedUserID: String?
    /// `thread_updated` embeds a thread response as JSON text.
    public let thread: String?
    /// `thread_read_changed` identifies one thread, or none when all threads were read.
    public let threadID: String?
    public let unreadReplies: Int64?
    /// `thread_follow_changed`: whether the user now follows `threadID`.
    public let followState: Bool?
    /// `preferences_changed`/`preferences_deleted` embed a preference array as JSON text.
    public let preferences: String?

    struct UserReference: Decodable { let id: String }

    enum CodingKeys: String, CodingKey {
      case post, reaction, status, mentions, user, thread, preferences
      case userID = "user_id"
      case channelID = "channel_id"
      case teamID = "team_id"
      case postID = "post_id"
      case threadID = "thread_id"
      case unreadReplies = "unread_replies"
      case followState = "state"
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      post = try container.decodeIfPresent(String.self, forKey: .post)
      reaction = try container.decodeIfPresent(String.self, forKey: .reaction)
      userID = try container.decodeIfPresent(String.self, forKey: .userID)
      channelID = try container.decodeIfPresent(String.self, forKey: .channelID)
      teamID = try? container.decodeIfPresent(String.self, forKey: .teamID)
      status = try container.decodeIfPresent(String.self, forKey: .status)
      mentions = try container.decodeIfPresent(String.self, forKey: .mentions)
      postID = try container.decodeIfPresent(String.self, forKey: .postID)
      updatedUserID = (try? container.decodeIfPresent(UserReference.self, forKey: .user))?.id
      thread = try? container.decodeIfPresent(String.self, forKey: .thread)
      threadID = try? container.decodeIfPresent(String.self, forKey: .threadID)
      unreadReplies = try? container.decodeIfPresent(Int64.self, forKey: .unreadReplies)
      followState = try? container.decodeIfPresent(Bool.self, forKey: .followState)
      preferences = try? container.decodeIfPresent(String.self, forKey: .preferences)
    }
  }

  enum CodingKeys: String, CodingKey {
    case event, status, data, broadcast
    case sequence = "seq"
    case replySequence = "seq_reply"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    event = try container.decodeIfPresent(String.self, forKey: .event)
    sequence = try container.decodeIfPresent(Int64.self, forKey: .sequence)
    replySequence = try container.decodeIfPresent(Int64.self, forKey: .replySequence)
    status = try container.decodeIfPresent(String.self, forKey: .status)
    broadcast = try? container.decodeIfPresent(Broadcast.self, forKey: .broadcast)
    // Plugin/future events may reuse field names with incompatible types. Skip their data.
    let supported = [
      "posted", "post_edited", "post_deleted", "status_change", "typing",
      "reaction_added", "reaction_removed",
    ]
    // Targeting data only narrows invalidation. Unreadable data stays nil, which callers
    // treat conservatively as affecting the current account.
    let targeting = [
      "user_removed", "leave_team", "channel_deleted", "user_updated", "thread_updated",
      "thread_read_changed", "thread_follow_changed", "preferences_changed",
      "preferences_deleted",
    ]
    if supported.contains(event ?? "") {
      data = try container.decodeIfPresent(Payload.self, forKey: .data)
    } else if targeting.contains(event ?? "") {
      data = try? container.decodeIfPresent(Payload.self, forKey: .data)
    } else {
      data = nil
    }
  }

  public static func decode(_ bytes: Data) throws -> WebSocketEvent {
    guard bytes.count <= 1_048_576 else { throw WebSocketFailure.capacityExceeded }
    do { return try JSONDecoder().decode(Self.self, from: bytes) } catch {
      RealtimeDiagnostics.decodingFailed("websocket-event", error: error)
      throw WebSocketFailure.malformedMessage
    }
  }

  /// Preferences carried by a preference event; empty when absent or unreadable.
  var changedPreferences: [ConversationPreference] {
    guard ["preferences_changed", "preferences_deleted"].contains(event ?? ""),
      let value = data?.preferences
    else { return [] }
    return (try? embedded(value, as: [ConversationPreference].self)) ?? []
  }

  func embedded<Value: Decodable>(_ value: String?, as: Value.Type) throws -> Value {
    guard let value else { throw WebSocketFailure.malformedMessage }
    do { return try JSONDecoder().decode(Value.self, from: Data(value.utf8)) } catch {
      RealtimeDiagnostics.decodingFailed("\(event ?? "none").\(Value.self)", error: error)
      throw WebSocketFailure.malformedMessage
    }
  }
}

struct WebSocketSequence {
  private var next: Int64 = 0
  mutating func accept(_ event: WebSocketEvent) throws -> Bool {
    // Action replies have a separate client sequence; they never advance server sequence.
    guard event.event != nil else { return false }
    guard let sequence = event.sequence, sequence >= 0, sequence < Int64.max else {
      throw WebSocketFailure.malformedMessage
    }
    if sequence < next { return false }
    guard sequence == next else { throw WebSocketFailure.sequenceGap }
    next += 1
    return true
  }
}

public enum WebSocketAuthentication: Sendable { case bearerHeader, challenge }

struct AuthenticationChallenge: Encodable {
  let seq = 1
  let action = "authentication_challenge"
  let data: TokenData
  struct TokenData: Encodable { let token: String }
}

public struct WebSocketBackoff: Sendable {
  public init() {}
  public func delay(attempt: Int, randomUnit: Double = Double.random(in: 0...1)) -> TimeInterval {
    // Equal jitter: never tight-loop, never exceed 30 seconds.
    let ceiling = min(30, pow(2, Double(max(0, min(attempt, 5)))))
    return ceiling * (0.5 + 0.5 * min(1, max(0, randomUnit)))
  }
}
