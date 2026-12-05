import Foundation
import Testing

@testable import MattermacCore

private func inboxPost(
  _ id: String, root: String = "", user: String = "peer", channel: String = "channel",
  time: Int64 = 10
) -> MattermostPost {
  MattermostPost(
    id: id, userID: user, channelID: channel, rootID: root, message: "Synthetic",
    createAt: time, updateAt: time, deleteAt: 0, hasReactions: false)
}

/// Answers by URL path; unmatched paths return 404. Records every request.
private actor InboxTransport: HTTPTransport {
  var routes: [String: (Int, Data)]
  var requests: [URLRequest] = []
  init(_ routes: [String: (Int, Data)] = [:]) { self.routes = routes }
  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    let path = request.url!.path
    let (status, data) = routes[path] ?? (404, Data("{}".utf8))
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }
}

private func json(_ value: some Encodable) throws -> Data { try JSONEncoder().encode(value) }

private func threadList(_ entries: [(MattermostPost, Int64, Int64)]) throws -> Data {
  let threads = try entries.map { post, unread, last in
    [
      "id": post.id, "unread_replies": unread, "unread_mentions": 0, "last_reply_at": last,
      "reply_count": unread,
      "post": try JSONSerialization.jsonObject(with: json(post)),
    ] as [String: Any]
  }
  return try JSONSerialization.data(withJSONObject: ["threads": threads, "total": threads.count])
}

@MainActor private func inboxFixture(_ transport: InboxTransport) throws -> ThreadInbox {
  let server = try MattermostServer("https://example.com/subpath")
  let credential = SessionCredential(server: server, userID: "me", token: try SessionToken("test"))
  let client = try MattermostAPIClient(server: server, transport: transport, log: { _ in })
  let inbox = ThreadInbox()
  inbox.start(
    client: client, credential: credential, team: { _ in "team" }, expire: {},
    now: { Date(timeIntervalSince1970: 100) })
  inbox.setEnabled(true)
  return inbox
}

@MainActor private func settle(_ condition: @MainActor () -> Bool) async throws {
  for _ in 0..<2_000 {
    if condition() { return }
    try await Task.sleep(for: .milliseconds(1))
  }
  Issue.record("Condition not reached")
}

@Test func groupingHidesRepliesAndMovesUnreadRootsToBottom() {
  let posts = [
    inboxPost("a", time: 1), inboxPost("b", time: 2), inboxPost("r1", root: "a", time: 3),
    inboxPost("c", time: 4), inboxPost("r2", root: "b", time: 5),
  ]
  let unread = [
    UnreadThread(rootID: "b", channelID: "channel", root: nil, unreadReplies: 1, lastReplyAt: 5),
    UnreadThread(rootID: "a", channelID: "channel", root: nil, unreadReplies: 2, lastReplyAt: 9),
  ]
  let result = ThreadGrouping.arrange(posts, unread: unread)
  #expect(result.posts.map(\.id) == ["c", "b", "a"])
  #expect(result.unreadIDs == ["a", "b"])
}

@Test func groupingAppendsUnreadRootsOutsideTheLoadedWindow() {
  let old = inboxPost("old", time: 0)
  let unread = [
    UnreadThread(rootID: "old", channelID: "channel", root: old, unreadReplies: 1, lastReplyAt: 8),
    UnreadThread(
      rootID: "unknown", channelID: "channel", root: nil, unreadReplies: 1, lastReplyAt: 9),
  ]
  let result = ThreadGrouping.arrange([inboxPost("x", time: 5)], unread: unread)
  #expect(result.posts.map(\.id) == ["x", "old"])
  #expect(result.unreadIDs == ["old"])
}

@Test @MainActor func liveRepliesFromOthersMarkThreadsUnreadAndOwnRepliesClearThem() async throws {
  let root = inboxPost("root", time: 1)
  let transport = InboxTransport(["/subpath/api/v4/posts/root": (200, try json(root))])
  let inbox = try inboxFixture(transport)
  inbox.setFollowing("root", following: true)
  inbox.observe(inboxPost("r1", root: "root", time: 5), deleted: false, live: true, reading: false)
  inbox.observe(inboxPost("r2", root: "root", time: 7), deleted: false, live: true, reading: false)
  #expect(inbox.threads["root"]?.unreadReplies == 2)
  #expect(inbox.threads["root"]?.lastReplyAt == 7)
  try await settle { inbox.threads["root"]?.root != nil }
  #expect(inbox.unread(in: "channel").map(\.rootID) == ["root"])

  inbox.observe(
    inboxPost("mine", root: "root", user: "me", time: 9), deleted: false, live: true,
    reading: false)
  #expect(inbox.threads.isEmpty)
}

@Test @MainActor func unreadThreadsMarkTheirChannelBadgeUnreadUnlessMuted() async throws {
  let root = inboxPost("root", time: 1)
  let transport = InboxTransport(["/subpath/api/v4/posts/root": (200, try json(root))])
  let inbox = try inboxFixture(transport)
  inbox.setFollowing("root", following: true)
  let quiet = NavigationBadge(unread: false, mentions: 0)
  #expect(inbox.badge(quiet, channelID: "channel") == quiet)

  inbox.observe(inboxPost("r1", root: "root", time: 5), deleted: false, live: true, reading: false)
  // Hidden until the root is known, matching the timeline.
  #expect(inbox.badge(nil, channelID: "channel") == nil)
  try await settle { inbox.threads["root"]?.root != nil }

  #expect(inbox.badge(quiet, channelID: "channel")?.unread == true)
  #expect(inbox.badge(nil, channelID: "channel")?.unread == true)
  #expect(inbox.badge(quiet, channelID: "other") == quiet)
  let muted = NavigationBadge(unread: false, mentions: 0, muted: true)
  #expect(inbox.badge(muted, channelID: "channel") == muted)

  inbox.markRead("root")
  #expect(inbox.badge(quiet, channelID: "channel") == quiet)
}

@Test @MainActor func historyImportsAndDisabledGroupingDoNotCreateUnreadThreads() throws {
  let inbox = try inboxFixture(InboxTransport())
  inbox.observe(inboxPost("r1", root: "root"), deleted: false, live: false, reading: false)
  #expect(inbox.threads.isEmpty)
  inbox.setEnabled(false)
  inbox.observe(inboxPost("r2", root: "root"), deleted: false, live: true, reading: false)
  #expect(inbox.threads.isEmpty)
}

@Test @MainActor func readingThreadSendsServerReadInsteadOfMarkingUnread() async throws {
  let transport = InboxTransport([
    "/subpath/api/v4/users/me/teams/team/threads/root/read/100000": (200, Data("{}".utf8))
  ])
  let inbox = try inboxFixture(transport)
  inbox.observe(inboxPost("r1", root: "root", time: 5), deleted: false, live: true, reading: true)
  #expect(inbox.threads.isEmpty)
  for _ in 0..<2_000 where await transport.requests.isEmpty {
    try await Task.sleep(for: .milliseconds(1))
  }
  let request = try #require(await transport.requests.first)
  #expect(request.httpMethod == "PUT")
  #expect(request.url?.path == "/subpath/api/v4/users/me/teams/team/threads/root/read/100000")
  #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
}

@Test @MainActor func refreshLoadsServerUnreadThreadsAndDeletedRootsClear() async throws {
  let root = inboxPost("root", time: 1)
  let transport = InboxTransport([
    "/subpath/api/v4/users/me/teams/team/threads": (200, try threadList([(root, 3, 40)]))
  ])
  let inbox = try inboxFixture(transport)
  inbox.refresh(teamIDs: ["team", ""])
  try await settle { !inbox.threads.isEmpty }
  #expect(inbox.threads["root"]?.unreadReplies == 3)
  #expect(inbox.threads["root"]?.root == root)
  let request = try #require(await transport.requests.first)
  let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
  #expect(query.contains(URLQueryItem(name: "unread", value: "true")))
  #expect(query.contains(URLQueryItem(name: "per_page", value: "100")))
  #expect(await transport.requests.count == 1)

  let deleted = MattermostPost(
    id: root.id, userID: root.userID, channelID: root.channelID, rootID: "", message: "",
    createAt: 1, updateAt: 2, deleteAt: 2, hasReactions: false)
  inbox.observe(deleted, deleted: true, live: true, reading: false)
  #expect(inbox.threads.isEmpty)
}

@Test @MainActor func failedRefreshKeepsLocalHints() async throws {
  let root = inboxPost("root", time: 1)
  let transport = InboxTransport(["/subpath/api/v4/posts/root": (200, try json(root))])
  let inbox = try inboxFixture(transport)
  inbox.setFollowing("root", following: true)
  inbox.observe(inboxPost("r1", root: "root", time: 5), deleted: false, live: true, reading: false)
  inbox.refresh(teamIDs: ["team"])
  try await settle {
    inbox.threads["root"]?.root != nil
  }
  for _ in 0..<50 { try await Task.sleep(for: .milliseconds(1)) }
  #expect(inbox.threads["root"]?.unreadReplies == 1)
}

@Test @MainActor func threadSocketEventsUpdateAndClearUnreadState() throws {
  let inbox = try inboxFixture(InboxTransport())
  let root = inboxPost("root", time: 1)
  let thread = try JSONSerialization.data(withJSONObject: [
    "id": "root", "unread_replies": 2, "last_reply_at": 30,
    "post": try JSONSerialization.jsonObject(with: json(root)),
  ])
  let updated = try JSONSerialization.data(withJSONObject: [
    "event": "thread_updated", "seq": 1,
    "data": ["thread": String(decoding: thread, as: UTF8.self)],
  ])
  inbox.apply(try WebSocketEvent.decode(updated), teamIDs: ["team"])
  #expect(inbox.threads["root"]?.unreadReplies == 2)
  #expect(inbox.threads["root"]?.root == root)

  let read = try JSONSerialization.data(withJSONObject: [
    "event": "thread_read_changed", "seq": 2,
    "data": ["thread_id": "root", "unread_replies": 0, "unread_mentions": 0, "timestamp": 40],
  ])
  inbox.apply(try WebSocketEvent.decode(read), teamIDs: ["team"])
  #expect(inbox.threads.isEmpty)
}

@Test func collapsedReplyThreadsPreferenceAndChannelViewUseServerContract() async throws {
  let transport = InboxTransport([
    "/subpath/api/v4/users/me/preferences": (200, Data(#"{"status":"OK"}"#.utf8)),
    "/subpath/api/v4/channels/members/me/view": (200, Data(#"{"status":"OK"}"#.utf8)),
  ])
  let client = try MattermostAPIClient(
    server: MattermostServer("https://example.com/subpath"), transport: transport, log: { _ in })
  let token = try SessionToken("test")
  try await client.setCollapsedReplyThreads(true, userID: "me", token: token)
  try await client.viewChannel(channelID: "channel", collapsedThreads: true, token: token)
  let requests = await transport.requests
  #expect(requests.first?.httpMethod == "PUT")
  let preferences =
    try JSONSerialization.jsonObject(with: #require(requests.first?.httpBody))
    as? [[String: String]]
  #expect(
    preferences == [
      [
        "user_id": "me", "category": "display_settings", "name": "collapsed_reply_threads",
        "value": "on",
      ]
    ])
  let view =
    try JSONSerialization.jsonObject(with: #require(requests.last?.httpBody)) as? [String: Any]
  #expect(view?["collapsed_threads_supported"] as? Bool == true)
}

@Test @MainActor func liveRepliesToThreadsNeverFollowedStayRead() throws {
  let inbox = try inboxFixture(InboxTransport())
  inbox.observe(inboxPost("r1", root: "root", time: 5), deleted: false, live: true, reading: false)
  inbox.observe(inboxPost("r2", root: "root", time: 6), deleted: false, live: true, reading: false)
  #expect(inbox.threads.isEmpty)
  #expect(
    inbox.badge(NavigationBadge(unread: false, mentions: 0), channelID: "channel")?.unread
      == false)
}

@Test @MainActor func unfollowedThreadsDropAndIgnoreLiveRepliesUntilFollowedAgain() throws {
  let inbox = try inboxFixture(InboxTransport())
  inbox.setFollowing("root", following: true)
  inbox.observe(inboxPost("r1", root: "root", time: 5), deleted: false, live: true, reading: false)
  #expect(inbox.threads["root"] != nil)

  inbox.setFollowing("root", following: false)
  #expect(inbox.threads["root"] == nil)
  inbox.observe(inboxPost("r2", root: "root", time: 6), deleted: false, live: true, reading: false)
  #expect(inbox.threads["root"] == nil)

  // Replying follows the thread again on the server.
  inbox.observe(
    inboxPost("mine", root: "root", user: "me", time: 7), deleted: false, live: true,
    reading: false)
  inbox.observe(inboxPost("r3", root: "root", time: 8), deleted: false, live: true, reading: false)
  #expect(inbox.threads["root"]?.unreadReplies == 1)

  inbox.setFollowing("root", following: false)
  inbox.setFollowing("root", following: true)
  inbox.observe(inboxPost("r4", root: "root", time: 9), deleted: false, live: true, reading: false)
  #expect(inbox.threads["root"]?.unreadReplies == 1)
}
