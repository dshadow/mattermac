import Foundation

public struct NavigationMembership: Decodable, Sendable {
  public let channelID: String
  public let msgCount: Int
  public let mentionCount: Int
  public var notifyProps: [String: String]? = nil
  public var msgCountRoot: Int? = nil
  public var mentionCountRoot: Int? = nil

  enum CodingKeys: String, CodingKey {
    case channelID = "channel_id"
    case msgCount = "msg_count"
    case mentionCount = "mention_count"
    case notifyProps = "notify_props"
    case msgCountRoot = "msg_count_root"
    case mentionCountRoot = "mention_count_root"
  }
}

/// Server read state only; fetching or selecting a channel never clears these values.
public struct NavigationBadge: Sendable, Equatable {
  public let unread: Bool
  public let mentions: Int
  public var messages: Int = 0
  public var muted: Bool = false
}

public enum ChannelGroup: String, CaseIterable, Sendable {
  case favorites = "Favorites"
  case channels = "Channels"
  case directMessages = "Direct Messages"

  public func contains(_ channel: MattermostChannel, favoriteIDs: Set<String> = []) -> Bool {
    if favoriteIDs.contains(channel.id) { return self == .favorites }
    return switch self {
    case .favorites: false
    case .channels: channel.type != "D" && channel.type != "G"
    case .directMessages: channel.type == "D" || channel.type == "G"
    }
  }
}

public struct NavigationSnapshot: Sendable, Equatable {
  public var teams: [MattermostTeam] = []
  public var users: [String: MattermostUser] = [:]
  public var badges: [String: NavigationBadge] = [:]
  public var statuses: [String: String] = [:]

  public init() {}

  public func title(
    for channel: MattermostChannel, currentUserID: String, currentUsername: String = ""
  ) -> String {
    if channel.type == "G" {
      // Group display names list every member username, including the current user.
      let members = channel.displayName.split(separator: ",")
        .map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty }
      let others =
        currentUsername.isEmpty
        ? members
        : members.filter { $0.caseInsensitiveCompare(currentUsername) != .orderedSame }
      if !others.isEmpty {
        // Known profiles show their names; unknown members keep the server's username.
        let byUsername = Dictionary(
          users.values.map { ($0.username.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        return others.map { username in
          byUsername[username.lowercased()].map(\.displayName) ?? username
        }.joined(separator: ", ")
      }
    }
    if channel.type == "D" {
      let peer =
        channel.name.components(separatedBy: "__").first { $0 != currentUserID }
        ?? currentUserID
      if let user = users[peer] { return user.displayName }
      return channel.displayName.isEmpty ? "Direct message" : channel.displayName
    }
    return channel.displayName.isEmpty ? channel.name : channel.displayName
  }

  /// With collapsed reply threads, replies belong to the thread inbox, so only root posts
  /// count toward channel unread state. Servers without root counts fall back to totals.
  public static func badge(
    channel: MattermostChannel, member: NavigationMembership, collapsedThreads: Bool = false
  ) -> NavigationBadge {
    let muted = member.notifyProps?["mark_unread"] == "mention"
    let useRoot =
      collapsedThreads && channel.totalMsgCountRoot != nil && member.msgCountRoot != nil
    let total = useRoot ? channel.totalMsgCountRoot : channel.totalMsgCount
    let read = useRoot ? (member.msgCountRoot ?? 0) : member.msgCount
    let mentionCount = useRoot ? (member.mentionCountRoot ?? 0) : member.mentionCount
    return NavigationBadge(
      unread: (!muted && (total.map { $0 > read } ?? false)) || mentionCount > 0,
      mentions: max(0, mentionCount),
      messages: max(0, (total ?? read) - read),
      muted: muted)
  }

  public static func recentConversations(_ channels: [MattermostChannel]) -> [MattermostChannel] {
    channels.sorted {
      if ($0.lastPostAt ?? 0) != ($1.lastPostAt ?? 0) {
        return ($0.lastPostAt ?? 0) > ($1.lastPostAt ?? 0)
      }
      return $0.id < $1.id
    }
  }

  /// Orders channels by their visible title using Finder-style comparison.
  public static func sortedByTitle(
    _ channels: [MattermostChannel], title: (MattermostChannel) -> String
  ) -> [MattermostChannel] {
    channels.map { (channel: $0, title: title($0)) }
      .sorted {
        switch $0.title.localizedStandardCompare($1.title) {
        case .orderedAscending: true
        case .orderedDescending: false
        case .orderedSame: $0.channel.id < $1.channel.id
        }
      }
      .map(\.channel)
  }
}
