import Foundation
import Testing

@testable import MattermacCore

private func navigationChannel(type: String = "O", count: Int? = nil) -> MattermostChannel {
  MattermostChannel(
    id: "channel", teamID: "team", name: "me__peer", displayName: "",
    type: type, totalMsgCount: count)
}

@Test func navigationBadgesUseServerCountsAndClampMentions() throws {
  let member = try JSONDecoder().decode(
    NavigationMembership.self,
    from: Data(#"{"channel_id":"channel","msg_count":8,"mention_count":0}"#.utf8))
  #expect(NavigationSnapshot.badge(channel: navigationChannel(count: 9), member: member).unread)
  #expect(!NavigationSnapshot.badge(channel: navigationChannel(count: 8), member: member).unread)
  #expect(!NavigationSnapshot.badge(channel: navigationChannel(count: 7), member: member).unread)
  #expect(!NavigationSnapshot.badge(channel: navigationChannel(), member: member).unread)
  let mention = try JSONDecoder().decode(
    NavigationMembership.self,
    from: Data(#"{"channel_id":"channel","msg_count":8,"mention_count":3}"#.utf8))
  #expect(NavigationSnapshot.badge(channel: navigationChannel(), member: mention).mentions == 3)
  #expect(NavigationSnapshot.badge(channel: navigationChannel(), member: mention).unread)
}

@Test func threadModeBadgesIgnoreRepliesUsingRootCounts() throws {
  let member = try JSONDecoder().decode(
    NavigationMembership.self,
    from: Data(
      (#"{"channel_id":"channel","msg_count":8,"mention_count":1,"#
        + #""msg_count_root":5,"mention_count_root":0}"#).utf8))
  var channel = navigationChannel(count: 10)
  channel.totalMsgCountRoot = 5
  let grouped = NavigationSnapshot.badge(channel: channel, member: member, collapsedThreads: true)
  #expect(!grouped.unread)
  #expect(grouped.mentions == 0)
  #expect(grouped.messages == 0)
  #expect(NavigationSnapshot.badge(channel: channel, member: member).unread)
  channel.totalMsgCountRoot = 6
  #expect(NavigationSnapshot.badge(channel: channel, member: member, collapsedThreads: true).unread)
  channel.totalMsgCountRoot = nil
  #expect(NavigationSnapshot.badge(channel: channel, member: member, collapsedThreads: true).unread)
}

@Test func groupsIncludeEveryChannelExactlyOnce() {
  #expect(ChannelGroup.allCases == [.favorites, .channels, .directMessages])
  for type in ["O", "P", "D", "G", "future"] {
    let channel = navigationChannel(type: type)
    #expect(ChannelGroup.allCases.filter { $0.contains(channel) }.count == 1)
    #expect(ChannelGroup.channels.contains(channel) == !["D", "G"].contains(type))
    #expect(ChannelGroup.directMessages.contains(channel) == ["D", "G"].contains(type))
    #expect(
      ChannelGroup.allCases.filter { $0.contains(channel, favoriteIDs: [channel.id]) }
        == [.favorites])
    #expect(
      ChannelGroup.allCases.filter { $0.contains(channel, favoriteIDs: ["another-channel"]) }
        == ChannelGroup.allCases.filter { $0.contains(channel) })
  }
}

@Test func mutedAndNotificationPreferencesKeepActivitySeparateFromMentions() throws {
  for type in ["O", "D", "G"] {
    let member = try JSONDecoder().decode(
      NavigationMembership.self,
      from: Data(
        #"{"channel_id":"channel","msg_count":8,"mention_count":0,"notify_props":{"mark_unread":"mention","desktop":"none","push":"none"}}"#
          .utf8))
    let badge = NavigationSnapshot.badge(
      channel: navigationChannel(type: type, count: 10), member: member)
    #expect(badge.muted)
    #expect(!badge.unread)
    #expect(badge.messages == 2)
    #expect(badge.mentions == 0)
  }
  let mentioned = try JSONDecoder().decode(
    NavigationMembership.self,
    from: Data(
      #"{"channel_id":"channel","msg_count":8,"mention_count":2,"notify_props":{"mark_unread":"mention"}}"#
        .utf8))
  #expect(NavigationSnapshot.badge(channel: navigationChannel(count: 10), member: mentioned).unread)
  let notificationsOff = try JSONDecoder().decode(
    NavigationMembership.self,
    from: Data(
      #"{"channel_id":"channel","msg_count":8,"mention_count":0,"notify_props":{"desktop":"none","push":"none","mark_unread":"all"}}"#
        .utf8))
  #expect(
    NavigationSnapshot.badge(channel: navigationChannel(count: 10), member: notificationsOff).unread
  )
}

@Test func directMessageNamesUsePeerProfilesAndSafeFallbacks() throws {
  var snapshot = NavigationSnapshot()
  let direct = navigationChannel(type: "D")
  #expect(snapshot.title(for: direct, currentUserID: "me") == "Direct message")
  snapshot.users["peer"] = try JSONDecoder().decode(
    MattermostUser.self,
    from: Data(#"{"id":"peer","username":"synthetic-peer"}"#.utf8))
  #expect(snapshot.title(for: direct, currentUserID: "me") == "@synthetic-peer")
  #expect(snapshot.title(for: navigationChannel(), currentUserID: "me") == "me__peer")
}

@Test func groupTitlesOmitCurrentUser() {
  let snapshot = NavigationSnapshot()
  let group = MattermostChannel(
    id: "group", teamID: "", name: "hash", displayName: "alice, Me, bob", type: "G")
  #expect(
    snapshot.title(for: group, currentUserID: "id", currentUsername: "me") == "alice, bob")
  #expect(snapshot.title(for: group, currentUserID: "id") == "alice, Me, bob")
  let onlyMe = MattermostChannel(
    id: "solo", teamID: "", name: "hash", displayName: "me", type: "G")
  #expect(snapshot.title(for: onlyMe, currentUserID: "id", currentUsername: "me") == "me")
}

@Test @MainActor func restartRestoresExplicitSelectionAcrossTeams() async throws {
  var directory = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { directory.deleteLastPathComponent() }
  directory.appendPathComponent("tmp/navigation-tests/\(UUID().uuidString)")
  let persistence = PersistenceController(directory: directory)
  try await persistence.open()
  let cache = CacheRepository(persistence)
  let teams = [
    MattermostTeam(id: "one", name: "one", displayName: "First"),
    MattermostTeam(id: "two", name: "two", displayName: "Second"),
  ]
  let user = try JSONDecoder().decode(
    MattermostUser.self,
    from: Data(#"{"id":"me","username":"synthetic"}"#.utf8))
  try await cache.saveIdentity(user, teams: teams)
  try await cache.replaceChannels([
    MattermostChannel(id: "a", teamID: "one", name: "first", displayName: "First", type: "O"),
    MattermostChannel(id: "b", teamID: "two", name: "second", displayName: "Second", type: "P"),
  ])
  try await cache.selectChannel("b")
  try await persistence.close()
  let reopened = PersistenceController(directory: directory)
  try await reopened.open()
  let restored = CacheRepository(reopened)
  let coordinator = SynchronizationCoordinator()
  coordinator.restore(try await restored.snapshot())
  #expect(coordinator.selectedChannelID == "b")
  #expect(coordinator.channels.first { $0.id == coordinator.selectedChannelID }?.teamID == "two")
  #expect(try await restored.teams().count == 2)
  try await reopened.close(removeFiles: true)
}

@Test func conversationTitlesPreferFullNames() throws {
  var snapshot = NavigationSnapshot()
  snapshot.users["peer"] = try JSONDecoder().decode(
    MattermostUser.self,
    from: Data(#"{"id":"peer","username":"alice","first_name":"Alice","last_name":"Doe"}"#.utf8))
  snapshot.users["gone"] = try JSONDecoder().decode(
    MattermostUser.self, from: Data(#"{"id":"gone","username":"bob","delete_at":5}"#.utf8))
  #expect(snapshot.title(for: navigationChannel(type: "D"), currentUserID: "me") == "Alice Doe")
  let group = MattermostChannel(
    id: "group", teamID: "", name: "hash", displayName: "ALICE, me, bob, carol", type: "G")
  #expect(
    snapshot.title(for: group, currentUserID: "me", currentUsername: "me")
      == "Alice Doe, Deactivated user, carol")
}

@Test func displayNameFallsBackToUsername() throws {
  let user = try JSONDecoder().decode(
    MattermostUser.self,
    from: Data(#"{"id":"u","username":"carol","first_name":" ","last_name":""}"#.utf8))
  #expect(user.displayName == "@carol")
}
