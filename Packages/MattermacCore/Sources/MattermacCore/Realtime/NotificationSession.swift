import Foundation
import Observation

/// Only routing identifiers leave the session. Message content never enters Notification Center.
public struct ConversationNotification: Sendable, Equatable {
  public let id: String
  public let channelID: String
  public let rootID: String
  public let mentioned: Bool
  public let sound: Bool
}

@MainActor @Observable public final class NotificationSession {
  public private(set) var accountID: UUID?
  public private(set) var badgeCount = 0
  /// Unmuted unread activity without a counted mention or direct message; shown as a dot.
  public private(set) var hasUnread = false
  @ObservationIgnored public var deliver: ((ConversationNotification) -> Void)?
  @ObservationIgnored public var conversationVisible: ((String, String) -> Bool)?
  private var seen: Set<String> = []
  private var order: [String] = []
  private var pending: [ConversationNotification] = []
  private var userID = ""
  private var settings: [String: String] = [:]
  private var members: [String: NavigationMembership] = [:]
  private var channels: [String: MattermostChannel] = [:]
  private var ready = false
  private var doNotDisturb = false
  private var readers: [UUID: String] = [:]

  public init() {}

  public func setVisibleChannel(_ channelID: String?, reader: UUID) {
    readers[reader] = channelID
  }

  public func isVisible(channelID: String) -> Bool {
    readers.values.contains(channelID)
  }

  func invalidateSettings() { ready = false }

  func start(userID: String) {
    stop()
    self.userID = userID
    accountID = UUID()
  }

  func stop() {
    accountID = nil
    badgeCount = 0
    hasUnread = false
    seen = []
    order = []
    pending = []
    members = [:]
    channels = [:]
    settings = [:]
    ready = false
    doNotDisturb = false
    userID = ""
    readers = [:]
  }

  func configure(
    user: MattermostUser, channels: [MattermostChannel],
    members: [String: NavigationMembership], navigation: NavigationSnapshot
  ) {
    guard accountID != nil, user.id == userID else { return }
    settings = user.notifyProps ?? [:]
    if let status = navigation.statuses[userID] { doNotDisturb = status == "dnd" }
    self.members = members
    self.channels = Dictionary(channels.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    badgeCount = channels.reduce(0) { total, channel in
      guard let badge = navigation.badges[channel.id], !badge.muted else { return total }
      let count =
        channel.type == "D" || channel.type == "G"
        ? max(badge.messages, badge.mentions) : badge.mentions
      return min(9999, total + min(9999, max(0, count)))
    }
    hasUnread = channels.contains { channel in
      guard let badge = navigation.badges[channel.id], !badge.muted else { return false }
      return badge.unread
    }
    ready = true
    let queued = pending
    pending = []
    for candidate in queued { publish(candidate) }
  }

  func accept(_ event: WebSocketEvent, origin: SynchronizationOrigin) throws {
    if event.event == "status_change", event.data?.userID == userID {
      doNotDisturb = event.data?.status == "dnd"
      return
    }
    if event.event == "post_deleted" {
      let post = try event.embedded(event.data?.post, as: MattermostPost.self)
      pending.removeAll { $0.id == post.id }
      return
    }
    guard accountID != nil, event.event == "posted" else { return }
    let post = try event.embedded(event.data?.post, as: MattermostPost.self)
    guard !seen.contains(post.id) else { return }
    seen.insert(post.id)
    order.append(post.id)
    if order.count > 4096 { seen.remove(order.removeFirst()) }
    guard origin == .live, post.userID != userID, post.deleteAt == 0, !post.isSystem else {
      return
    }
    let ids =
      event.data?.mentions.flatMap {
        try? JSONDecoder().decode([String].self, from: Data($0.utf8))
      } ?? []
    let mentioned = ids.contains(userID)
    let candidate = ConversationNotification(
      id: post.id, channelID: post.channelID, rootID: post.rootID,
      mentioned: mentioned, sound: false)
    if ready {
      publish(candidate)
    } else {
      pending.append(candidate)
      pending = Array(pending.suffix(100))
    }
  }

  private func publish(_ post: ConversationNotification) {
    guard !doNotDisturb,
      let channel = channels[post.channelID], let member = members[post.channelID],
      member.notifyProps?["mark_unread"] != "mention",
      conversationVisible?(post.channelID, post.rootID) != true
    else { return }
    let props = member.notifyProps ?? [:]
    let override = props["desktop"] ?? "default"
    let level = override == "default" ? (settings["desktop"] ?? "mention") : override
    let direct = channel.type == "D" || channel.type == "G"
    guard level == "all" || (level == "mention" && (post.mentioned || direct)) else { return }
    let soundOverride = props["desktop_sound"] ?? "default"
    let sound =
      soundOverride == "default"
      ? settings["desktop_sound"] != "false" : soundOverride == "true"
    deliver?(
      ConversationNotification(
        id: post.id, channelID: post.channelID, rootID: post.rootID,
        mentioned: post.mentioned, sound: sound))
  }
}
