import Foundation

/// A bearer token remains in memory; persistence belongs to the authentication layer.
public struct SessionToken: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
  CustomReflectable
{
  let value: String

  public init(_ value: String) throws {
    guard !value.isEmpty, value.utf8.allSatisfy({ (33...126).contains($0) }) else {
      throw APIError.invalidCredentials
    }
    self.value = value
  }

  public var description: String { "SessionToken(<redacted>)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public struct LoginCredentials: Encodable, Sendable, CustomStringConvertible,
  CustomDebugStringConvertible, CustomReflectable
{
  private let loginID: String
  private let password: String
  private let token: String?

  public init(loginID: String, password: String, mfaCode: String? = nil) throws {
    guard !loginID.isEmpty, !password.isEmpty else { throw APIError.invalidCredentials }
    self.loginID = loginID
    self.password = password
    token = mfaCode
  }

  enum CodingKeys: String, CodingKey {
    case loginID = "login_id"
    case password, token
  }

  public var description: String { "LoginCredentials(<redacted>)" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: [:]) }
}

public struct LoginSession: Sendable {
  public let user: MattermostUser
  public let token: SessionToken
}

// Decode only fields used by the initial navigation and messaging slice.
public struct MattermostUser: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let username: String
  public let firstName: String?
  public let lastName: String?
  public let mfaActive: Bool?
  public var notifyProps: [String: String]? = nil
  public var deleteAt: Int64? = nil
  /// Space-separated system roles, such as `system_user system_admin`.
  public var roles: String? = nil
  /// From `props.customStatus`; other props are not retained.
  public var customStatus: CustomStatus? = nil

  /// First and last name when set, otherwise `@username`; deactivated users are labelled.
  public var displayName: String {
    if (deleteAt ?? 0) > 0 { return "Deactivated user" }
    let full = [firstName, lastName].compactMap { $0?.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }.joined(separator: " ")
    return full.isEmpty ? "@" + username : full
  }

  /// The custom status unless it has expired.
  public func visibleCustomStatus(now: Date = Date()) -> CustomStatus? {
    customStatus.flatMap { $0.isExpired(now: now) ? nil : $0 }
  }

  enum CodingKeys: String, CodingKey {
    case id, username
    case firstName = "first_name"
    case lastName = "last_name"
    case mfaActive = "mfa_active"
    case notifyProps = "notify_props"
    case deleteAt = "delete_at"
    case roles, props
  }

  private struct PropsKeys: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    static let customStatus = PropsKeys(stringValue: "customStatus")!
  }
}

extension MattermostUser {
  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    username = try container.decode(String.self, forKey: .username)
    firstName = try container.decodeIfPresent(String.self, forKey: .firstName)
    lastName = try container.decodeIfPresent(String.self, forKey: .lastName)
    mfaActive = try container.decodeIfPresent(Bool.self, forKey: .mfaActive)
    notifyProps = try container.decodeIfPresent([String: String].self, forKey: .notifyProps)
    deleteAt = try container.decodeIfPresent(Int64.self, forKey: .deleteAt)
    roles = try container.decodeIfPresent(String.self, forKey: .roles)
    // Props hold arbitrary JSON; a malformed custom status never fails the user.
    let props = try? container.nestedContainer(keyedBy: PropsKeys.self, forKey: .props)
    customStatus = CustomStatus.fromProp(
      (try? props?.decodeIfPresent(String.self, forKey: .customStatus)) ?? nil)
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(id, forKey: .id)
    try container.encode(username, forKey: .username)
    try container.encodeIfPresent(firstName, forKey: .firstName)
    try container.encodeIfPresent(lastName, forKey: .lastName)
    try container.encodeIfPresent(mfaActive, forKey: .mfaActive)
    try container.encodeIfPresent(notifyProps, forKey: .notifyProps)
    try container.encodeIfPresent(deleteAt, forKey: .deleteAt)
    try container.encodeIfPresent(roles, forKey: .roles)
    if let customStatus {
      var props = container.nestedContainer(keyedBy: PropsKeys.self, forKey: .props)
      let json = String(decoding: try JSONEncoder().encode(customStatus), as: UTF8.self)
      try props.encode(json, forKey: .customStatus)
    }
  }
}

public struct MattermostTeam: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: String
  public let displayName: String
  public var teamDescription: String? = nil
  /// `O` for open teams, `I` for invite-only.
  public var type: String? = nil
  public var allowOpenInvite: Bool? = nil

  enum CodingKeys: String, CodingKey {
    case id, name, type
    case displayName = "display_name"
    case teamDescription = "description"
    case allowOpenInvite = "allow_open_invite"
  }

  public var isOpen: Bool { allowOpenInvite ?? (type == "O") }
}

public struct MattermostChannel: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let teamID: String
  public let name: String
  public let displayName: String
  /// Keep unknown future channel types decodable.
  public let type: String
  public var totalMsgCount: Int? = nil
  public var lastPostAt: Int64? = nil
  /// Markdown purpose line shown above the timeline; empty or absent when unset.
  public var header: String? = nil
  /// Root-post count used for unread state while collapsed reply threads are on.
  public var totalMsgCountRoot: Int? = nil

  enum CodingKeys: String, CodingKey {
    case id, name, type, header
    case teamID = "team_id"
    case displayName = "display_name"
    case totalMsgCount = "total_msg_count"
    case lastPostAt = "last_post_at"
    case totalMsgCountRoot = "total_msg_count_root"
  }
}

public struct MattermostPost: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let userID: String
  public let channelID: String
  public let rootID: String
  public let message: String
  /// Mattermost timestamps use milliseconds since the Unix epoch.
  public let createAt: Int64
  public let updateAt: Int64
  public let deleteAt: Int64
  public let hasReactions: Bool?
  public var type: String? = nil
  public var editAt: Int64? = nil
  public var props: PostCorrelation? = nil
  public var pendingPostID: String? = nil
  public var replyCount: Int? = nil
  public var fileIDs: [String]? = nil
  public var isPinned: Bool? = nil

  public var threadID: String { rootID.isEmpty ? id : rootID }

  public var isSystem: Bool { type?.hasPrefix("system_") == true }

  /// Webhook and bot posts may carry a display name and icon. Like the Mattermost web app,
  /// overrides from ordinary user posts are ignored so they cannot impersonate others.
  public var isFromIntegration: Bool { props?.fromWebhook == true || props?.fromBot == true }

  public var overrideUsername: String? {
    guard isFromIntegration, !isSystem,
      let value = props?.overrideUsername?.trimmingCharacters(in: .whitespacesAndNewlines),
      !value.isEmpty
    else { return nil }
    return String(value.prefix(64))
  }

  /// Message attachments that have something to display.
  public var messageAttachments: [PostAttachment] {
    (props?.attachments ?? []).filter(\.hasContent)
  }

  public var overrideIconURL: String? {
    guard isFromIntegration, !isSystem,
      let value = props?.overrideIconURL?.trimmingCharacters(in: .whitespacesAndNewlines),
      !value.isEmpty, value.utf8.count <= 2_048
    else { return nil }
    return value
  }

  public init(
    id: String, userID: String, channelID: String, rootID: String, message: String,
    createAt: Int64, updateAt: Int64, deleteAt: Int64, hasReactions: Bool?,
    type: String? = nil, editAt: Int64? = nil
  ) {
    self.id = id
    self.userID = userID
    self.channelID = channelID
    self.rootID = rootID
    self.message = message
    self.createAt = createAt
    self.updateAt = updateAt
    self.deleteAt = deleteAt
    self.hasReactions = hasReactions
    self.type = type
    self.editAt = editAt
  }

  enum CodingKeys: String, CodingKey {
    case id, message, type
    case props
    case pendingPostID = "pending_post_id"
    case replyCount = "reply_count"
    case fileIDs = "file_ids"
    case isPinned = "is_pinned"
    case editAt = "edit_at"
    case userID = "user_id"
    case channelID = "channel_id"
    case rootID = "root_id"
    case createAt = "create_at"
    case updateAt = "update_at"
    case deleteAt = "delete_at"
    case hasReactions = "has_reactions"
  }
}

public struct ChannelPosts: Decodable, Sendable, Equatable {
  public let order: [String]
  public let posts: [String: MattermostPost]
  /// Per-user `is_following` of thread roots, sent with collapsed reply threads. Kept apart
  /// from posts so per-user state never reaches the shared post cache.
  public let following: [String: Bool]

  init(order: [String], posts: [String: MattermostPost], following: [String: Bool] = [:]) {
    self.order = order
    self.posts = posts
    self.following = following
  }

  enum CodingKeys: String, CodingKey { case order, posts }

  private struct FollowState: Decodable {
    let isFollowing: Bool?
    enum CodingKeys: String, CodingKey { case isFollowing = "is_following" }
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    order = try container.decode([String].self, forKey: .order)
    posts = try container.decode([String: MattermostPost].self, forKey: .posts)
    let states = (try? container.decode([String: FollowState].self, forKey: .posts)) ?? [:]
    following = states.compactMapValues(\.isFollowing)
    // Downstream windows index by post.id. Reject inconsistent dictionaries before
    // they can reach Dictionary(uniqueKeysWithValues:) or identify duplicate UI rows.
    guard posts.allSatisfy({ !$0.key.isEmpty && $0.key == $0.value.id }),
      Set(order).count == order.count
    else { throw APIError.decodingFailed }
  }

  /// Dictionary iteration does not preserve the server's timeline order.
  public var orderedPosts: [MattermostPost] { order.compactMap { posts[$0] } }

  /// A full page's `posts` also carries roots of its replies, beyond `per_page`. Those roots
  /// are older than the page, so the newest `limit` channel posts are exactly the page itself.
  func latestWindow(channelID: String, limit: Int) -> ChannelPosts {
    let kept = posts.values.filter { $0.channelID == channelID }
      .sorted { ($0.createAt, $0.id) > ($1.createAt, $1.id) }
      .prefix(limit)
    guard kept.count < posts.count else { return self }
    let ids = Set(kept.map(\.id))
    return ChannelPosts(
      order: order.filter { ids.contains($0) },
      posts: Dictionary(uniqueKeysWithValues: kept.map { ($0.id, $0) }),
      following: following.filter { ids.contains($0.key) })
  }
}

public struct CreatePost: Encodable, Sendable {
  public let fileIDs: [String]?
  public let channelID: String
  public let message: String
  public let rootID: String?
  public let props: PostCorrelation?
  public let pendingPostID: String?

  public init(
    channelID: String, message: String, rootID: String? = nil, correlationID: UUID? = nil,
    fileIDs: [String]? = nil
  ) {
    self.fileIDs = fileIDs
    self.channelID = channelID
    self.message = message
    self.rootID = rootID
    props = correlationID.map { PostCorrelation(clientID: $0.uuidString) }
    pendingPostID = correlationID?.uuidString
  }

  enum CodingKeys: String, CodingKey {
    case message
    case fileIDs = "file_ids"
    case props
    case pendingPostID = "pending_post_id"
    case channelID = "channel_id"
    case rootID = "root_id"
  }
}

/// Retain only our opaque correlation marker, never arbitrary plugin properties.
/// The subset of post props Mattermac reads. Unknown or malformed props never fail decoding.
public struct PostCorrelation: Codable, Sendable, Equatable {
  public let clientID: String?
  public var overrideUsername: String? = nil
  public var overrideIconURL: String? = nil
  public var fromWebhook: Bool = false
  public var fromBot: Bool = false
  public var attachments: [PostAttachment] = []

  enum CodingKeys: String, CodingKey {
    case clientID = "mattermac_client_id"
    case overrideUsername = "override_username"
    case overrideIconURL = "override_icon_url"
    case fromWebhook = "from_webhook"
    case fromBot = "from_bot"
    case attachments
  }

  public init(
    clientID: String?, overrideUsername: String? = nil, overrideIconURL: String? = nil,
    fromWebhook: Bool = false, fromBot: Bool = false
  ) {
    self.clientID = clientID
    self.overrideUsername = overrideUsername
    self.overrideIconURL = overrideIconURL
    self.fromWebhook = fromWebhook
    self.fromBot = fromBot
  }

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    clientID = try? container.decodeIfPresent(String.self, forKey: .clientID)
    overrideUsername = try? container.decodeIfPresent(String.self, forKey: .overrideUsername)
    overrideIconURL = try? container.decodeIfPresent(String.self, forKey: .overrideIconURL)
    // Mattermost writes these flags as the string "true"; tolerate JSON booleans too.
    func flag(_ key: CodingKeys) -> Bool {
      if let value = try? container.decodeIfPresent(Bool.self, forKey: key) { return value }
      return (try? container.decodeIfPresent(String.self, forKey: key)) == "true"
    }
    fromWebhook = flag(.fromWebhook)
    fromBot = flag(.fromBot)
    attachments = Array(
      ((try? container.decodeIfPresent(Lenient<PostAttachment>.self, forKey: .attachments))?
        .values ?? []).prefix(PostAttachment.maximumCount))
  }

  public func encode(to encoder: Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encodeIfPresent(clientID, forKey: .clientID)
    try container.encodeIfPresent(overrideUsername, forKey: .overrideUsername)
    try container.encodeIfPresent(overrideIconURL, forKey: .overrideIconURL)
    if fromWebhook { try container.encode("true", forKey: .fromWebhook) }
    if fromBot { try container.encode("true", forKey: .fromBot) }
    if !attachments.isEmpty { try container.encode(attachments, forKey: .attachments) }
  }
}

struct EditPost: Encodable { let message: String }
