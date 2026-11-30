import Foundation
import Testing

@testable import MattermacCore

@MainActor private final class NotificationFixture {
  let session = NotificationSession()
  var delivered: [ConversationNotification] = []
  var user = MattermostUser(
    id: "me", username: "reader", firstName: nil, lastName: nil, mfaActive: nil)
  var channel = MattermostChannel(
    id: "channel", teamID: "team", name: "test", displayName: "Test", type: "O")
  var member = NavigationMembership(channelID: "channel", msgCount: 0, mentionCount: 0)

  init() {
    session.start(userID: "me")
    session.deliver = { [weak self] in self?.delivered.append($0) }
  }

  func configure(messages: Int = 0, mentions: Int = 0) {
    var navigation = NavigationSnapshot()
    navigation.badges[channel.id] = NavigationBadge(
      unread: messages > 0 || mentions > 0, mentions: mentions,
      messages: messages, muted: member.notifyProps?["mark_unread"] == "mention")
    session.configure(
      user: user, channels: [channel], members: [channel.id: member], navigation: navigation)
  }

  func event(
    id: String = UUID().uuidString, author: String = "other", mention: Bool = true,
    name: String = "posted", deleted: Int64 = 0, system: Bool = false
  ) throws -> WebSocketEvent {
    let post = MattermostPost(
      id: id, userID: author, channelID: "channel", rootID: "", message: "private content",
      createAt: 1, updateAt: 1, deleteAt: deleted, hasReactions: false,
      type: system ? "system_join_channel" : "")
    return try WebSocketEvent.decode(
      JSONSerialization.data(withJSONObject: [
        "event": name,
        "data": [
          "post": String(decoding: try JSONEncoder().encode(post), as: UTF8.self),
          "mentions": mention ? "[\"me\"]" : "[]",
        ],
      ]))
  }
}

@MainActor struct NotificationTests {
  @Test func mentionsDirectMessagesAndAllActivity() throws {
    let f = NotificationFixture()
    f.configure()
    try f.session.accept(f.event(mention: false), origin: .live)
    #expect(f.delivered.isEmpty)
    try f.session.accept(f.event(), origin: .live)
    #expect(f.delivered.count == 1)
    #expect(f.delivered[0].mentioned)
    for type in ["D", "G"] {
      f.channel = MattermostChannel(
        id: "channel", teamID: "", name: "dm", displayName: "", type: type)
      f.configure()
      try f.session.accept(f.event(mention: false), origin: .live)
    }
    #expect(f.delivered.count == 3)
    f.user.notifyProps = ["desktop": "all"]
    f.configure()
    try f.session.accept(f.event(mention: false), origin: .live)
    #expect(f.delivered.count == 4)
  }

  @Test func settingsMuteAndSound() throws {
    let f = NotificationFixture()
    f.user.notifyProps = ["desktop": "none"]
    f.configure()
    try f.session.accept(f.event(), origin: .live)
    #expect(f.delivered.isEmpty)
    f.member.notifyProps = ["desktop": "mention", "desktop_sound": "false"]
    f.configure()
    try f.session.accept(f.event(), origin: .live)
    #expect(f.delivered.count == 1)
    #expect(!f.delivered[0].sound)
    f.member.notifyProps = ["desktop": "all", "mark_unread": "mention"]
    f.configure()
    try f.session.accept(f.event(), origin: .live)
    #expect(f.delivered.count == 1)
    f.member.notifyProps = ["desktop": "default", "desktop_sound": "default"]
    f.user.notifyProps = ["desktop": "mention", "desktop_sound": "false"]
    f.configure()
    try f.session.accept(f.event(), origin: .live)
    #expect(!f.delivered.last!.sound)
  }

  @Test func suppressOwnSystemDeletedEditedAndVisibleMessages() throws {
    let f = NotificationFixture()
    f.configure()
    try f.session.accept(f.event(author: "me"), origin: .live)
    try f.session.accept(f.event(deleted: 2), origin: .live)
    try f.session.accept(f.event(system: true), origin: .live)
    try f.session.accept(f.event(name: "post_edited"), origin: .live)
    f.session.conversationVisible = { _, _ in true }
    try f.session.accept(f.event(), origin: .live)
    #expect(f.delivered.isEmpty)
    f.session.conversationVisible = { _, _ in false }
    try f.session.accept(f.event(), origin: .live)
    #expect(f.delivered.count == 1)
  }

  @Test func recoveryAndReconnectDoNotReplayNotifications() throws {
    let f = NotificationFixture()
    f.configure()
    let recovery = try f.event(id: "recovered")
    try f.session.accept(recovery, origin: .recovery)
    try f.session.accept(recovery, origin: .live)
    #expect(f.delivered.isEmpty)
    let live = try f.event(id: "live")
    try f.session.accept(live, origin: .live)
    f.configure()  // Reconnect refreshes settings without resetting notification history.
    try f.session.accept(live, origin: .live)
    try f.session.accept(f.event(id: "after-reconnect"), origin: .live)
    #expect(f.delivered.map(\.id) == ["live", "after-reconnect"])
  }

  @Test func queueWaitsForSettingsAndAccountStopDropsWork() throws {
    let f = NotificationFixture()
    try f.session.accept(f.event(id: "queued"), origin: .live)
    #expect(f.delivered.isEmpty)
    f.configure()
    #expect(f.delivered.map(\.id) == ["queued"])
    let account = f.session.accountID
    f.session.invalidateSettings()
    try f.session.accept(f.event(id: "old-account"), origin: .live)
    f.session.stop()
    f.configure()
    #expect(f.session.accountID == nil)
    #expect(f.session.badgeCount == 0)
    f.session.start(userID: "me")
    #expect(f.session.accountID != account)
    f.configure()
    #expect(f.delivered.count == 1)
  }

  @Test func dockBadgeUsesMentionsAndDirectUnreadWithoutDoubleCounting() {
    let f = NotificationFixture()
    f.configure(messages: 10, mentions: 2)
    #expect(f.session.badgeCount == 2)
    // Channel activity without mentions is not counted but still marks the dock unread.
    f.configure(messages: 3)
    #expect(f.session.badgeCount == 0)
    #expect(f.session.hasUnread)
    f.configure()
    #expect(!f.session.hasUnread)
    f.channel = MattermostChannel(
      id: "channel", teamID: "", name: "dm", displayName: "", type: "D")
    f.configure(messages: 10, mentions: 2)
    #expect(f.session.badgeCount == 10)
    f.member.notifyProps = ["mark_unread": "mention"]
    f.configure(messages: 10, mentions: 2)
    #expect(f.session.badgeCount == 0)
    #expect(!f.session.hasUnread)
    f.configure(messages: 3)
    f.session.stop()
    #expect(!f.session.hasUnread)
  }

  @Test func visibleReadersIndependentAndRemovable() {
    let f = NotificationFixture()
    let one = UUID()
    let two = UUID()
    f.session.setVisibleChannel("channel", reader: one)
    f.session.setVisibleChannel("channel", reader: two)
    f.session.setVisibleChannel(nil, reader: one)
    #expect(f.session.isVisible(channelID: "channel"))
    f.session.setVisibleChannel(nil, reader: two)
    #expect(!f.session.isVisible(channelID: "channel"))
  }

  @Test func pendingDeletionAndDoNotDisturbSuppressNotifications() throws {
    let f = NotificationFixture()
    try f.session.accept(f.event(id: "deleted"), origin: .live)
    try f.session.accept(f.event(id: "deleted", name: "post_deleted", deleted: 2), origin: .live)
    f.configure()
    #expect(f.delivered.isEmpty)
    for status in ["dnd", "online"] {
      let event = try WebSocketEvent.decode(
        JSONSerialization.data(withJSONObject: [
          "event": "status_change", "data": ["user_id": "me", "status": status],
        ]))
      try f.session.accept(event, origin: .live)
      try f.session.accept(f.event(), origin: .live)
    }
    #expect(f.delivered.count == 1)
  }
}
