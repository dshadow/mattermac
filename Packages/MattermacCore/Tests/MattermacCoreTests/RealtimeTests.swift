import Foundation
import Observation
import Synchronization
import Testing

@testable import MattermacCore

private func postJSON(
  _ id: String = "post1", revision: Int = 10, deleted: Int = 0, channel: String = "channel1"
) -> String {
  """
  {"id":"\(id)","user_id":"other","channel_id":"\(channel)","root_id":"",
  "message":"revision \(revision)","create_at":1,"update_at":\(revision),"delete_at":\(deleted),"has_reactions":false}
  """
}

private func eventBytes(
  _ name: String, seq: Int = 0, data: [String: Any] = [:], channel: String = "channel1",
  broadcastUser: String = "", broadcastTeam: String = ""
) throws -> Data {
  try JSONSerialization.data(withJSONObject: [
    "event": name, "seq": seq, "data": data,
    "broadcast": ["channel_id": channel, "user_id": broadcastUser, "team_id": broadcastTeam],
  ])
}

private func page(_ json: [String]) throws -> ChannelPosts {
  let posts = try json.map { try JSONDecoder().decode(MattermostPost.self, from: Data($0.utf8)) }
  return ChannelPosts(
    order: posts.map(\.id), posts: Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) }))
}

private func channel() throws -> MattermostChannel {
  try JSONDecoder().decode(
    MattermostChannel.self,
    from: Data(
      #"{"id":"channel1","team_id":"team1","name":"test","display_name":"Test","type":"O"}"#.utf8))
}

private final class TestSocket: WebSocketConnection {
  struct State {
    var queued: [Data] = []
    var waiter: CheckedContinuation<Data, any Error>?
    var closed = false
    var sent: [Data] = []
    var pingFails = false
    var pings = 0
  }
  let storage = Mutex(State())

  func push(_ data: Data) {
    let waiter = storage.withLock { state -> CheckedContinuation<Data, any Error>? in
      guard !state.closed else { return nil }
      if let waiter = state.waiter {
        state.waiter = nil
        return waiter
      }
      state.queued.append(data)
      return nil
    }
    waiter?.resume(returning: data)
  }

  func receive() async throws -> Data {
    try await withCheckedThrowingContinuation { continuation in
      storage.withLock { state in
        if state.closed {
          continuation.resume(throwing: WebSocketFailure.disconnected)
        } else if !state.queued.isEmpty {
          continuation.resume(returning: state.queued.removeFirst())
        } else {
          state.waiter = continuation
        }
      }
    }
  }

  func send(_ data: Data) async throws { storage.withLock { $0.sent.append(data) } }
  func ping() async throws {
    let fails = storage.withLock { state in
      state.pings += 1
      return state.pingFails
    }
    if fails { throw WebSocketFailure.disconnected }
  }
  func failPings() { storage.withLock { $0.pingFails = true } }
  var pings: Int { storage.withLock { $0.pings } }
  func cancel() {
    let waiter = storage.withLock { state in
      state.closed = true
      let waiter = state.waiter
      state.waiter = nil
      return waiter
    }
    waiter?.resume(throwing: WebSocketFailure.disconnected)
  }
  var closed: Bool { storage.withLock { $0.closed } }
  var sent: [Data] { storage.withLock { $0.sent } }
}

private final class TestSocketTransport: WebSocketTransport {
  struct State {
    var sockets: [TestSocket]
    var requests: [URLRequest] = []
  }
  let storage: Mutex<State>
  init(_ sockets: [TestSocket]) { storage = Mutex(State(sockets: sockets)) }
  func connect(_ request: URLRequest) -> any WebSocketConnection {
    storage.withLock { state in
      state.requests.append(request)
      if !state.sockets.isEmpty { return state.sockets.removeFirst() }
      let socket = TestSocket()
      socket.cancel()
      return socket
    }
  }
  var requests: [URLRequest] { storage.withLock { $0.requests } }
}

private actor RealtimeHTTP: HTTPTransport {
  var teamlessDirectMessages = false
  var channelDismissed = false
  var dismissFailure: APIError?
  func failDismissal(_ failure: APIError?) { dismissFailure = failure }
  var presenceDenied = false
  var identityFailure: APIError?
  var identityRequests = 0
  func failIdentity(_ error: APIError?) { identityFailure = error }
  func useTeamlessDirectMessages(denyPresence: Bool = false) {
    teamlessDirectMessages = true
    presenceDenied = denyPresence
  }
  var posts = [postJSON()]
  var reactions: [String] = []
  var reactionRequests = 0
  var unauthorized = false
  var forbidden = false
  var mentions = 2
  var membershipRequests = 0
  var teamRequests = 0
  var secondChannel = false
  var channel2Requests = 0
  var channel2Failure: APIError?
  var delayChannel2 = false
  func useSecondChannel(failure: APIError? = nil, delay: Bool = false) {
    secondChannel = true
    channel2Failure = failure
    delayChannel2 = delay
  }
  var userRequests = 0
  var requestedUserIDs: [[String]] = []
  var viewedChannels: [String] = []
  var viewFailure: APIError?
  func failViews(_ error: APIError?) { viewFailure = error }
  var older: [String] = []
  var historyRequests = 0
  var historyFailure = false
  var delayHistory = false
  var denyHistory = false
  func setOlder(_ posts: [String], fail: Bool = false, delay: Bool = false, deny: Bool = false) {
    older = posts
    historyFailure = fail
    delayHistory = delay
    denyHistory = deny
  }
  func setPosts(_ posts: [String]) { self.posts = posts }
  func setReactions(_ reactions: [String]) { self.reactions = reactions }
  func expire() { unauthorized = true }
  func deny() { forbidden = true }
  func setMentions(_ value: Int) { mentions = value }
  func send(_ request: URLRequest) async throws -> HTTPResponse {
    let path = request.url!.path
    let json: String
    if request.httpMethod == "DELETE", path.hasSuffix("/members/user1") {
      if let dismissFailure { throw dismissFailure }
      channelDismissed = true
      json = "{}"
    } else if path.hasSuffix("/members/me/view") {
      let body = try JSONSerialization.jsonObject(with: request.httpBody!) as? [String: Any]
      if let channelID = body?["channel_id"] as? String { viewedChannels.append(channelID) }
      if let viewFailure { throw viewFailure }
      mentions = 0
      json = #"{"status":"OK"}"#
    } else if path.hasSuffix("/preferences") {
      if request.httpMethod == "PUT" {
        if let dismissFailure { throw dismissFailure }
        channelDismissed = true
        json = "{}"
      } else {
        json =
          channelDismissed
          ? #"[{"user_id":"user1","category":"direct_channel_show","name":"other","value":"false"}]"#
          : "[]"
      }
    } else if path.hasSuffix("/users/me") {
      identityRequests += 1
      if let identityFailure { throw identityFailure }
      json = #"{"id":"user1","username":"tester"}"#
    } else if path.hasSuffix("/users/logout") {
      json = "{}"
    } else if path.hasSuffix("/teams") {
      teamRequests += 1
      json =
        teamlessDirectMessages
        ? "[]"
        : #"[{"id":"team1","name":"test","display_name":"Test"}]"#
    } else if path.hasSuffix("/channels") {
      json =
        channelDismissed && !teamlessDirectMessages
        ? "[]"
        : teamlessDirectMessages
          ? #"[{"id":"channel1","team_id":"","name":"user1__other","display_name":"","type":"D","total_msg_count":10,"last_post_at":100}]"#
          : secondChannel
            ? #"[{"id":"channel1","team_id":"team1","name":"test","display_name":"Test","type":"O"},{"id":"channel2","team_id":"team1","name":"zeta","display_name":"Zeta","type":"O"}]"#
            : #"[{"id":"channel1","team_id":"team1","name":"test","display_name":"Test","type":"O"}]"#
    } else if path.hasSuffix("/members/me") {
      json = #"{"channel_id":"channel1","msg_count":8,"mention_count":1}"#
    } else if path.hasSuffix("/status/ids") {
      if presenceDenied { throw APIError.forbidden }
      let ids = try JSONDecoder().decode([String].self, from: request.httpBody ?? Data("[]".utf8))
      json =
        ids.contains("third")
        ? #"[{"user_id":"third","status":"dnd"}]"#
        : #"[{"user_id":"other","status":"away"}]"#
    } else if path.hasSuffix("/channels/members") {
      membershipRequests += 1
      json = "[{\"channel_id\":\"channel1\",\"msg_count\":0,\"mention_count\":\(mentions)}]"
    } else if path.hasSuffix("/reactions") {
      reactionRequests += 1
      json = "[" + reactions.joined(separator: ",") + "]"
    } else if path.hasSuffix("/channels/channel2/posts") {
      channel2Requests += 1
      if let channel2Failure { throw channel2Failure }
      if delayChannel2 { try? await Task.sleep(for: .milliseconds(100)) }
      json =
        "{\"order\":[\"c2post\"],\"posts\":{\"c2post\":\(postJSON("c2post", channel: "channel2"))}}"
    } else if path.hasSuffix("/posts") {
      let history = request.url?.query?.contains("before=") == true
      if history {
        historyRequests += 1
        if delayHistory { try? await Task.sleep(for: .milliseconds(100)) }
        if historyFailure { throw APIError.offline }
        if denyHistory { throw APIError.forbidden }
      }
      let source = history ? older : posts
      let objects = try source.map {
        try JSONDecoder().decode(MattermostPost.self, from: Data($0.utf8))
      }
      let entries = zip(objects, source).map { "\"\($0.0.id)\":\($0.1)" }.joined(separator: ",")
      json = "{\"order\":[],\"posts\":{\(entries)}}"
    } else if path.hasSuffix("/users/ids") {
      userRequests += 1
      let ids = try JSONDecoder().decode([String].self, from: request.httpBody ?? Data("[]".utf8))
      requestedUserIDs.append(ids)
      json =
        "["
        + ids.map { id in
          let name = id == "other" ? "synthetic" : "user-\(id)"
          return "{\"id\":\"\(id)\",\"username\":\"\(name)\"}"
        }.joined(separator: ",") + "]"
    } else if path.hasSuffix("/image") {
      json = "synthetic-image"
    } else {
      throw APIError.invalidResponse
    }
    return HTTPResponse(
      data: Data(json.utf8),
      response: HTTPURLResponse(
        url: request.url!, statusCode: unauthorized ? 401 : (forbidden ? 403 : 200),
        httpVersion: nil,
        headerFields: path.hasSuffix("/image") ? ["Content-Type": "image/png"] : nil
      )!)
  }
}

@Test(arguments: [false, true]) @MainActor
func dismissingChannelRemovesSelectionAndSurvivesReconnect(direct: Bool) async throws {
  let initial = TestSocket()
  initial.push(try eventBytes("hello"))
  let next = TestSocket()
  next.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  if direct { await http.useTeamlessDirectMessages() }
  let session = realtime(sockets: TestSocketTransport([initial, next]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  await http.failDismissal(.forbidden)
  await session.dismissChannel("channel1")
  #expect(session.synchronization.selectedChannelID == "channel1")
  #expect(session.synchronization.channels.count == 1)
  #expect(session.channelActionMessage == "Your server does not permit this action.")
  #expect(session.pendingChannelActions.isEmpty)
  await http.failDismissal(nil)
  await session.dismissChannel("channel1")
  try await eventually { session.state == .connected }
  #expect(session.synchronization.channels.isEmpty)
  #expect(session.synchronization.selectedChannelID == nil)
  #expect(session.synchronization.posts.isEmpty)
  #expect(session.channelActionMessage == nil)
  #expect(session.pendingChannelActions.isEmpty)
}

@Test @MainActor func reconnectPreservesRateLimitDeadlineAcrossManualRetryAndNetworkChange()
  async throws
{
  let http = RealtimeHTTP()
  await http.failIdentity(.rateLimited(retryAfter: 120))
  let sockets = TestSocketTransport([])
  let delays = Mutex<[TimeInterval]>([])
  let session = RealtimeSession(
    transport: sockets,
    makeClient: { try MattermostAPIClient(server: $0, transport: http, log: { _ in }) },
    sleep: { delay in
      delays.withLock { $0.append(delay) }
      try await Task.sleep(for: .seconds(60))
    }, random: { 0 })
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .reconnecting }
  #expect(session.connectionMessage?.contains("limiting") == true)
  session.retry()
  try await eventually { delays.withLock { $0.contains { $0 > 110 } } }
  session.networkChanged(available: false)
  session.networkChanged(available: true)
  try await eventually { delays.withLock { $0.filter { $0 > 110 }.count == 2 } }
  #expect(await http.identityRequests == 1)
  #expect(sockets.requests.isEmpty)
}

@Test @MainActor func dnsFailureShowsSafeMessageAndRecoversWhenServerReturns() async throws {
  let http = RealtimeHTTP()
  await http.failIdentity(.network(code: URLError.dnsLookupFailed.rawValue))
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.connectionMessage?.contains("DNS") == true }
  await http.failIdentity(nil)
  try await eventually { session.state == .connected }
  #expect(session.connectionMessage == nil)
  #expect(session.synchronization.posts.count == 1)
}

@Test @MainActor func teamlessDirectMessagesRecoverHistoryUnreadPresenceAndLivePosts() async throws
{
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  await http.useTeamlessDirectMessages()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.navigation.badges["channel1"] != nil }
  #expect(session.navigation.teams.isEmpty)
  #expect(session.synchronization.selectedChannelID == "channel1")
  #expect(session.synchronization.posts.map(\.id) == ["post1"])
  #expect(session.navigation.badges["channel1"]?.messages == 2)
  #expect(session.navigation.statuses["other"] == "away")
  let direct = try #require(session.synchronization.channels.first)
  #expect(session.navigation.title(for: direct, currentUserID: "user1") == "@synthetic")
  socket.push(try eventBytes("posted", seq: 1, data: ["post": postJSON("incoming")]))
  socket.push(
    try eventBytes("status_change", seq: 2, data: ["user_id": "other", "status": "online"]))
  try await eventually { session.synchronization.posts.contains { $0.id == "incoming" } }
  try await eventually { session.synchronization.statuses["other"] == "online" }
}

@Test @MainActor func unavailablePresenceDoesNotHideDirectMessages() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  await http.useTeamlessDirectMessages(denyPresence: true)
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.navigation.badges["channel1"] != nil }
  #expect(session.navigationMessage == nil)
  #expect(session.navigation.statuses.isEmpty)
  #expect(session.synchronization.channels.first?.type == "D")
}

@MainActor private func eventually(_ condition: () -> Bool) async throws {
  for _ in 0..<200 {
    if condition() { return }
    try await Task.sleep(for: .milliseconds(10))
  }
  Issue.record("Condition did not become true within two seconds")
  throw WebSocketFailure.timedOut
}

@MainActor private func eventuallyAsync(_ condition: () async -> Bool) async throws {
  for _ in 0..<200 {
    if await condition() { return }
    try await Task.sleep(for: .milliseconds(10))
  }
  Issue.record("Condition did not become true within two seconds")
  throw WebSocketFailure.timedOut
}

private func realtimeCredential() throws -> SessionCredential {
  SessionCredential(
    server: try MattermostServer("https://example.com/chat"), userID: "user1",
    token: try SessionToken("syntheticSocketSecret"))
}

@MainActor private func realtime(
  sockets: TestSocketTransport, http: RealtimeHTTP,
  authentication: WebSocketAuthentication = .bearerHeader,
  storage: AccountPersistence? = nil,
  iconTransport: any HTTPTransport = RejectingIconTransport()
) -> RealtimeSession {
  RealtimeSession(
    storage: storage,
    transport: sockets, authentication: authentication,
    makeClient: { try MattermostAPIClient(server: $0, transport: http, log: { _ in }) },
    sleep: { _ in try await Task.sleep(for: .milliseconds(10)) }, random: { 0.5 },
    iconTransport: iconTransport)
}

@Test @MainActor func teamIconsLoadOnceAndClearWhenAccountStops() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  await session.loadTeamIcon("team1")
  #expect(session.teamIcons["team1"] == Data("synthetic-image".utf8))
  await http.deny()
  await session.loadTeamIcon("team1")
  #expect(session.teamIcons["team1"] != nil)
  session.stop()
  #expect(session.teamIcons.isEmpty)
  await session.loadTeamIcon("team1")
  #expect(session.teamIcons.isEmpty)
}

@Test @MainActor func historyPagingRetriesAndFencesLateResponsesAfterStop() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  let older = postJSON("older").replacingOccurrences(of: "\"create_at\":1", with: "\"create_at\":0")
  await http.setOlder([older], fail: true)
  session.loadOlderMessages()
  try await eventually { session.historyMessage != nil }
  #expect(session.synchronization.posts.count == 1)
  #expect(session.hasOlderMessages)
  await http.setOlder([older])
  session.loadOlderMessages()
  session.loadOlderMessages()
  try await eventually { !session.isLoadingHistory }
  #expect(session.historyMessage == nil)
  #expect(session.synchronization.posts.map(\.id) == ["older", "post1"])
  #expect(await http.historyRequests == 2)
  await session.loadAuthor("other")
  #expect(session.authors["other"]?.username == "synthetic")
  #expect(session.avatars["other"] != nil)
  await http.setOlder([], delay: true)
  session.loadOlderMessages()
  try await Task.sleep(for: .milliseconds(10))
  session.stop()
  try await Task.sleep(for: .milliseconds(150))
  #expect(session.synchronization.posts.isEmpty)
  #expect(session.authors.isEmpty)
  #expect(session.avatars.isEmpty)
  #expect(session.historyMessage == nil)
  #expect(!session.isLoadingHistory)
}

@Test @MainActor func historyExhaustionStopsFurtherRequests() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  session.loadOlderMessages()
  try await eventually { !session.isLoadingHistory }
  #expect(!session.hasOlderMessages)
  session.loadOlderMessages()
  #expect(await http.historyRequests == 1)
}

@Test @MainActor func forbiddenHistoryJoinsRunBeforeClearingVisibleAccountData() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = RealtimeSession(
    transport: TestSocketTransport([socket]),
    makeClient: { try MattermostAPIClient(server: $0, transport: http, log: { _ in }) },
    sleep: { _ in try await Task.sleep(for: .seconds(60)) })
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  await session.loadAuthor("other")
  #expect(!session.authors.isEmpty)
  await http.setOlder([], deny: true)
  session.loadOlderMessages()
  try await eventually { session.state == .reconnecting }
  #expect(socket.closed)
  #expect(session.synchronization.posts.isEmpty)
  #expect(session.synchronization.channels.isEmpty)
  #expect(session.authors.isEmpty)
  #expect(session.avatars.isEmpty)
}

@Test @MainActor func historyPublicationUsesDurableRevisionsAndTombstones() async throws {
  var root = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { root.deleteLastPathComponent() }
  root.appendPathComponent("tmp/timeline-persistence/\(UUID().uuidString)")
  let storage = AccountPersistence(root: root)
  let credential = try realtimeCredential()
  let account = SessionAccount(serverAddress: credential.serverAddress, userID: credential.userID)
  try await storage.reconcile(for: account)
  let http = RealtimeHTTP()
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let session = realtime(sockets: TestSocketTransport([socket]), http: http, storage: storage)
  session.start(credential: credential, unauthorized: {})
  try await eventually { session.state == .connected }
  let cache = try #require(storage.cache)
  let stale = postJSON("older").replacingOccurrences(of: "\"create_at\":1", with: "\"create_at\":0")
  let edited = stale.replacingOccurrences(of: "\"update_at\":10", with: "\"update_at\":50")
  let deleted = stale.replacingOccurrences(of: "older", with: "deleted")
  try await cache.importPosts(
    [
      JSONDecoder().decode(MattermostPost.self, from: Data(edited.utf8)),
      JSONDecoder().decode(MattermostPost.self, from: Data(deleted.utf8)),
    ], channelID: "channel1", deletedIDs: ["deleted"])
  await http.setOlder([stale, deleted])
  session.loadOlderMessages()
  try await eventually { !session.isLoadingHistory }
  #expect(session.synchronization.posts.first { $0.id == "older" }?.updateAt == 50)
  #expect(!session.synchronization.posts.contains { $0.id == "deleted" })
  session.stop()
  try await storage.clear(for: account)
}

@Test @MainActor func clearCacheReplacesEqualRevisionPostsInTheVisibleWindow() async throws {
  var root = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { root.deleteLastPathComponent() }
  root.appendPathComponent("tmp/realtime-clear-cache/\(UUID().uuidString)")
  let storage = AccountPersistence(root: root)
  let credential = try realtimeCredential()
  let account = SessionAccount(serverAddress: credential.serverAddress, userID: credential.userID)
  try await storage.reconcile(for: account)
  let http = RealtimeHTTP()
  let first = TestSocket()
  first.push(try eventBytes("hello"))
  let second = TestSocket()
  second.push(try eventBytes("hello"))
  let session = realtime(
    sockets: TestSocketTransport([first, second]), http: http, storage: storage)
  session.start(credential: credential, unauthorized: {})
  try await eventually { session.state == .connected }
  #expect(session.synchronization.posts.first?.message == "revision 10")
  await http.setPosts([postJSON().replacingOccurrences(of: "revision 10", with: "refreshed")])
  try await session.clearCache()
  try await eventually { session.synchronization.posts.first?.message == "refreshed" }
  session.stop()
  try await storage.clear(for: account)
}

@Test @MainActor func realtimeCommitsSQLiteBeforePublishingAndRestoresCacheOffline() async throws {
  var root = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { root.deleteLastPathComponent() }
  root.appendPathComponent("tmp/realtime-persistence/\(UUID().uuidString)")
  let storage = AccountPersistence(root: root)
  let credential = try realtimeCredential()
  let account = SessionAccount(serverAddress: credential.serverAddress, userID: credential.userID)
  try await storage.reconcile(for: account)
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let session = realtime(
    sockets: TestSocketTransport([socket]), http: RealtimeHTTP(), storage: storage)
  session.start(credential: credential, unauthorized: {})
  try await eventually { session.state == .connected }
  let cache = try #require(storage.cache)
  #expect(try await cache.checkpoint(channelID: "channel1") == session.synchronization.checkpoint)
  socket.push(try eventBytes("post_edited", seq: 1, data: ["post": postJSON(revision: 20)]))
  try await eventually { session.synchronization.posts.first?.updateAt == 20 }
  #expect(try await cache.post(id: "post1")?.updateAt == 20)
  session.stop()
  let offline = RealtimeSession(
    storage: storage,
    makeClient: {
      try MattermostAPIClient(server: $0, transport: OfflineCacheHTTP(), log: { _ in })
    })
  offline.start(credential: credential, unauthorized: {})
  try await eventually { offline.state == .reconnecting }
  #expect(offline.synchronization.posts.first?.updateAt == 20)
  #expect(offline.synchronization.mentionPostIDs.isEmpty)
  #expect(offline.navigation.teams.map(\.id) == ["team1"])
  #expect(offline.synchronization.selectedChannelID == "channel1")
  offline.stop()
  try await storage.clear(for: account)
}

@Test @MainActor func sidebarMetadataRecoversAndClearsOnStop() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.navigation.badges["channel1"]?.mentions == 2 }
  #expect(session.navigation.teams.map(\.id) == ["team1"])
  #expect(session.navigationMessage == nil)
  await http.setMentions(0)
  socket.push(try eventBytes("channel_viewed", seq: 1))
  try await eventually { session.navigation.badges["channel1"]?.mentions == 0 }
  session.stop()
  #expect(session.navigation.teams.isEmpty)
  #expect(session.navigation.badges.isEmpty)
}

@Test @MainActor func identicalSidebarRefreshDoesNotInvalidateObserversButChangedBadgesDo()
  async throws
{
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.navigation.badges["channel1"]?.mentions == 2 }
  let invalidated = Mutex(false)
  withObservationTracking {
    _ = session.navigation
    _ = session.synchronization.channels
  } onChange: {
    invalidated.withLock { $0 = true }
  }
  socket.push(try eventBytes("channel_viewed", seq: 1))
  var refreshed = false
  for _ in 0..<200 {
    let count = await http.membershipRequests
    if count >= 2, !session.isLoadingNavigation {
      refreshed = true
      break
    }
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(refreshed)
  #expect(!invalidated.withLock { $0 })
  await http.setMentions(3)
  socket.push(try eventBytes("post_unread", seq: 2))
  try await eventually { session.navigation.badges["channel1"]?.mentions == 3 }
  #expect(invalidated.withLock { $0 })
}

@Test @MainActor func repeatedPresenceEventsDoNotInvalidateSidebarObservers() throws {
  let coordinator = SynchronizationCoordinator()
  let bytes = try eventBytes("status_change", data: ["user_id": "peer", "status": "online"])
  let event = try WebSocketEvent.decode(bytes)
  try coordinator.apply(event, origin: .live, userID: "user1")
  let invalidated = Mutex(false)
  withObservationTracking {
    _ = coordinator.statuses
  } onChange: {
    invalidated.withLock { $0 = true }
  }
  try coordinator.apply(event, origin: .live, userID: "user1")
  #expect(!invalidated.withLock { $0 })
  try coordinator.apply(
    WebSocketEvent.decode(
      eventBytes("status_change", data: ["user_id": "peer", "status": "away"])),
    origin: .live, userID: "user1")
  #expect(invalidated.withLock { $0 })
}

private struct OfflineCacheHTTP: HTTPTransport {
  func send(_ request: URLRequest) async throws -> HTTPResponse { throw APIError.offline }
}

@Test @MainActor func fetchingHistoryNeverMarksReadAndVisibleAcknowledgementsAreCoalesced()
  async throws
{
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.navigation.badges["channel1"]?.mentions == 2 }
  #expect(await http.viewedChannels.isEmpty)
  let receipt = try #require(session.readReceipt)
  async let first: Void = session.acknowledgeRead(receipt)
  async let second: Void = session.acknowledgeRead(receipt)
  _ = await (first, second)
  #expect(await http.viewedChannels == ["channel1"])
  await session.acknowledgeRead(receipt)
  #expect(await http.viewedChannels.count == 1)
  try await eventually { session.navigation.badges["channel1"]?.mentions == 0 }
  session.loadOlderMessages()
  try await eventually { !session.isLoadingHistory }
  #expect(session.readReceipt == nil)
  #expect(await http.viewedChannels.count == 1)
}

@Test @MainActor func readAcknowledgementsFenceSwitchesArrivalsAndVisibilityCancellation()
  async throws
{
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  let receipt = try #require(session.readReceipt)
  let hidden = Task { await session.acknowledgeRead(receipt) }
  hidden.cancel()
  await hidden.value
  #expect(await http.viewedChannels.isEmpty)
  let arriving = Task { await session.acknowledgeRead(receipt) }
  try await Task.sleep(for: .milliseconds(20))
  socket.push(try eventBytes("posted", seq: 1, data: ["post": postJSON("incoming")]))
  try await eventually { session.synchronization.arrivalRevision > 0 }
  await arriving.value
  #expect(await http.viewedChannels.isEmpty)
  let latest = try #require(session.readReceipt)
  let switching = Task { await session.acknowledgeRead(latest) }
  try await Task.sleep(for: .milliseconds(20))
  session.synchronization.selectChannel("other-channel")
  await switching.value
  #expect(await http.viewedChannels.isEmpty)
  session.stop()
  await session.acknowledgeRead(latest)
  #expect(await http.viewedChannels.isEmpty)
}

@Test @MainActor func failedReadPreservesCountsAndSessionExpiryClearsState() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  var expired = false
  session.start(credential: try realtimeCredential(), unauthorized: { expired = true })
  try await eventually { session.navigation.badges["channel1"]?.mentions == 2 }
  let receipt = try #require(session.readReceipt)
  await http.failViews(.offline)
  await session.acknowledgeRead(receipt)
  #expect(session.readStateMessage != nil)
  #expect(session.navigation.badges["channel1"]?.mentions == 2)
  await http.failViews(.unauthorized)
  await session.acknowledgeRead(receipt)
  #expect(expired)
  #expect(session.readReceipt == nil)
  #expect(session.navigation.badges.isEmpty)
}

@Test @MainActor func unreadCountersReconcileAfterReconnectAndPreferenceEvents() async throws {
  let first = TestSocket()
  let next = TestSocket()
  first.push(try eventBytes("hello"))
  next.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([first, next]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.navigation.badges["channel1"]?.mentions == 2 }
  await http.setMentions(5)
  first.cancel()
  try await eventually { session.navigation.badges["channel1"]?.mentions == 5 }
  await http.setMentions(1)
  next.push(try eventBytes("preferences_changed", seq: 1))
  try await eventually { session.navigation.badges["channel1"]?.mentions == 1 }
  #expect(await http.viewedChannels.isEmpty)
}

@Test @MainActor func permissionInvalidationPurgesPersistedContentBeforeFailedRecovery()
  async throws
{
  var root = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { root.deleteLastPathComponent() }
  root.appendPathComponent("tmp/realtime-permissions/\(UUID().uuidString)")
  let storage = AccountPersistence(root: root)
  let credential = try realtimeCredential()
  let account = SessionAccount(serverAddress: credential.serverAddress, userID: credential.userID)
  try await storage.reconcile(for: account)
  let http = RealtimeHTTP()
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let session = realtime(sockets: TestSocketTransport([socket]), http: http, storage: storage)
  session.start(credential: credential, unauthorized: {})
  try await eventually { session.state == .connected }
  await http.deny()
  socket.push(
    try eventBytes(
      "user_removed", seq: 1, data: ["channel_id": "channel1", "remover_id": "admin"],
      channel: "", broadcastUser: "user1"))
  try await eventually { session.state == .reconnecting }
  #expect(session.synchronization.posts.isEmpty)
  #expect(session.synchronization.channels.isEmpty)
  #expect(session.navigation.teams.isEmpty)
  #expect(session.navigation.badges.isEmpty)
  let cache = try #require(storage.cache)
  #expect(try await cache.post(id: "post1") == nil)
  session.stop()
  try await storage.clear(for: account)
}

@Test(arguments: [
  ("user_removed", ["user_id": "user1", "remover_id": "admin"]),
  ("leave_team", ["user_id": "user1", "team_id": "team1"]),
  ("channel_deleted", ["channel_id": "channel1", "delete_at": "5"]),
])
@MainActor func eventsTargetingCurrentAccountStillInvalidatePermissions(
  name: String, data: [String: String]
) async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let session = realtime(sockets: TestSocketTransport([socket]), http: RealtimeHTTP())
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  await session.loadAuthor("other")
  socket.push(try eventBytes(name, seq: 1, data: data))
  try await eventually { session.state == .reconnecting }
  #expect(socket.closed)
  #expect(session.authors.isEmpty)
}

@Test @MainActor func otherUsersMembershipAndMetadataEventsKeepConnection() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let transport = TestSocketTransport([socket])
  let session = realtime(sockets: transport, http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  await session.loadAuthor("other")
  let membershipBefore = await http.membershipRequests
  let events: [(String, [String: Any], String)] = [
    ("user_removed", ["user_id": "other", "remover_id": "admin"], "channel1"),
    ("user_added", ["user_id": "other", "team_id": "team1"], "channel1"),
    ("leave_team", ["user_id": "other", "team_id": "team1"], ""),
    ("channel_deleted", ["channel_id": "elsewhere", "delete_at": 5], ""),
    ("channel_created", ["channel_id": "elsewhere", "team_id": "team1"], ""),
    ("channel_updated", ["channel": "{}"], "channel1"),
    ("channel_member_updated", ["channelMember": "{}"], ""),
    ("added_to_team", ["team_id": "team2", "user_id": "other"], ""),
    ("update_team", ["team": "{}"], ""),
  ]
  for (offset, event) in events.enumerated() {
    socket.push(try eventBytes(event.0, seq: offset + 1, data: event.1, channel: event.2))
  }
  socket.push(
    try eventBytes("posted", seq: events.count + 1, data: ["post": postJSON("after")]))
  try await eventually { session.synchronization.posts.contains { $0.id == "after" } }
  try await eventuallyAsync { await http.membershipRequests > membershipBefore }
  #expect(!socket.closed)
  #expect(transport.requests.count == 1)
  #expect(session.state == .connected)
  #expect(session.authors["other"]?.username == "synthetic")
  #expect(session.synchronization.channels.map(\.id) == ["channel1"])
}

@Test @MainActor func navigationRefreshReloadsTeams() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  try await eventually { !session.isLoadingNavigation }
  try await eventuallyAsync { await http.teamRequests >= 1 }
  let before = await http.teamRequests
  socket.push(try eventBytes("update_team", seq: 1, data: ["team": "{}"], channel: ""))
  try await eventuallyAsync { await http.teamRequests > before }
}

@Test @MainActor func userUpdatedEvictsOnlyThatAuthor() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  await session.loadAuthor("other")
  await session.loadAuthor("third")
  socket.push(
    try eventBytes(
      "user_updated", seq: 1, data: ["user": ["id": "third", "username": "renamed"]],
      channel: ""))
  try await eventually { session.authors["third"] == nil }
  #expect(session.authors["other"]?.username == "synthetic")
  #expect(session.avatars["other"] != nil)
  await session.loadAuthor("third")
  #expect(session.authors["third"]?.username == "user-third")
}

@Test @MainActor func concurrentAuthorLoadsShareOneBatchedRequest() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  try await eventually { !session.isLoadingNavigation }
  let before = await http.userRequests
  let ids = (0..<150).map { "author\($0)" }
  await withTaskGroup(of: Void.self) { group in
    for id in ids { group.addTask { await session.loadAuthor(id) } }
  }
  #expect(await http.userRequests - before == 1)
  #expect(ids.allSatisfy { session.authors[$0] != nil })
  #expect(ids.allSatisfy { session.avatars[$0] != nil })
}

/// Mattermost adds roots of replies to a full page's `posts` map, beyond `per_page`.
@Test @MainActor func fullPageWithReplyRootsConnectsWithPersistentCache() async throws {
  var root = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { root.deleteLastPathComponent() }
  root.appendPathComponent("tmp/realtime-full-page/\(UUID().uuidString)")
  let storage = AccountPersistence(root: root)
  let credential = try realtimeCredential()
  let account = SessionAccount(serverAddress: credential.serverAddress, userID: credential.userID)
  try await storage.reconcile(for: account)
  let http = RealtimeHTTP()
  let rootPost = """
    {"id":"oldroot","user_id":"other","channel_id":"channel1","root_id":"",
    "message":"root","create_at":1,"update_at":1,"delete_at":0,"has_reactions":false}
    """
  let replies = (0..<200).map { index in
    """
    {"id":"reply\(1000 + index)","user_id":"other","channel_id":"channel1","root_id":"oldroot",
    "message":"reply","create_at":\(100 + index),"update_at":\(100 + index),"delete_at":0,
    "has_reactions":false}
    """
  }
  await http.setPosts([rootPost] + replies)
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let session = realtime(sockets: TestSocketTransport([socket]), http: http, storage: storage)
  session.start(credential: credential, unauthorized: {})
  try await eventually { session.state == .connected }
  #expect(session.synchronization.posts.count == 200)
  #expect(!session.synchronization.posts.contains { $0.id == "oldroot" })
  #expect(!socket.closed)
  session.stop()
  try await storage.clear(for: account)
}

@Test @MainActor func switchingChannelsKeepsSocketAndLoadsSelectedHistory() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  await http.useSecondChannel()
  let transport = TestSocketTransport([socket])
  let session = realtime(sockets: transport, http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually {
    session.state == .connected && session.synchronization.channels.count == 2
  }
  #expect(session.synchronization.selectedChannelID == "channel1")
  #expect(session.synchronization.posts.map(\.id) == ["post1"])
  // Let the delayed navigation load (which also verifies identity) finish first.
  try await eventuallyAsync {
    await http.identityRequests >= 2 && !session.isLoadingNavigation
  }
  let identityBefore = await http.identityRequests
  session.selectChannel("channel2")
  try await eventually {
    !session.isLoadingChannel && session.synchronization.posts.map(\.id) == ["c2post"]
  }
  #expect(session.state == .connected)
  #expect(!socket.closed)
  #expect(transport.requests.count == 1)
  #expect(await http.identityRequests == identityBefore)
  #expect(session.synchronization.checkpoint != nil)
  #expect(session.readReceipt?.channelID == "channel2")
  // Live events keep flowing on the same socket for the newly selected channel.
  socket.push(
    try eventBytes(
      "posted", seq: 1, data: ["post": postJSON("c2live", channel: "channel2")],
      channel: "channel2"))
  try await eventually { session.synchronization.posts.contains { $0.id == "c2live" } }
  session.selectChannel("channel1")
  try await eventually {
    !session.isLoadingChannel && session.synchronization.posts.map(\.id) == ["post1"]
  }
  #expect(transport.requests.count == 1)
}

@Test @MainActor func rapidChannelSwitchingKeepsOnlyLatestSelection() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  await http.useSecondChannel(delay: true)
  let transport = TestSocketTransport([socket])
  let session = realtime(sockets: transport, http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually {
    session.state == .connected && session.synchronization.channels.count == 2
  }
  session.selectChannel("channel2")
  session.selectChannel("channel1")
  try await Task.sleep(for: .milliseconds(200))
  #expect(!session.isLoadingChannel)
  #expect(session.synchronization.selectedChannelID == "channel1")
  #expect(session.synchronization.posts.map(\.id) == ["post1"])
  #expect(session.state == .connected)
  #expect(transport.requests.count == 1)
}

@Test @MainActor func failedChannelSwitchFallsBackToFullRecovery() async throws {
  let first = TestSocket()
  first.push(try eventBytes("hello"))
  let next = TestSocket()
  next.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  await http.useSecondChannel(failure: .offline)
  let transport = TestSocketTransport([first, next])
  let session = realtime(sockets: transport, http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually {
    session.state == .connected && session.synchronization.channels.count == 2
  }
  session.selectChannel("channel2")
  try await eventually { transport.requests.count >= 2 }
  #expect(first.closed)
  #expect(session.synchronization.selectedChannelID == "channel2")
}

@Test @MainActor func unchangedNetworkPathProbesSocketInsteadOfRedialing() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let transport = TestSocketTransport([socket])
  let session = realtime(sockets: transport, http: RealtimeHTTP())
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  // A path update while dialing must not abandon the dial.
  session.networkChanged(available: true)
  try await eventually { session.state == .connected }
  #expect(transport.requests.count == 1)
  for _ in 0..<5 { session.networkChanged(available: true) }
  try await eventually { socket.pings >= 1 }
  try await Task.sleep(for: .milliseconds(50))
  #expect(session.state == .connected)
  #expect(!socket.closed)
  #expect(transport.requests.count == 1)
  #expect(session.synchronization.posts.map(\.id) == ["post1"])
}

@Test @MainActor func failedNetworkProbeReconnects() async throws {
  let first = TestSocket()
  first.push(try eventBytes("hello"))
  let next = TestSocket()
  next.push(try eventBytes("hello"))
  let transport = TestSocketTransport([first, next])
  let session = realtime(sockets: transport, http: RealtimeHTTP())
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  first.failPings()
  session.networkChanged(available: true)
  try await eventually { transport.requests.count == 2 }
  #expect(first.closed)
  try await eventually { session.state == .connected }
}

@Test func websocketURLPreservesDeploymentSubpathAndRequiresTLS() throws {
  #expect(
    try MattermostServer("https://example.com/chat/").webSocketURL().absoluteString
      == "wss://example.com/chat/api/v4/websocket")
  #expect(throws: APIError.invalidServerURL) { try MattermostServer("http://example.com") }
  #expect(
    try MattermostServer("http://localhost:8065", allowInsecureLocalhost: true).webSocketURL()
      .scheme == "ws")
}

@Test func serverSequenceSeparatesRepliesDuplicatesAndGaps() throws {
  var sequence = WebSocketSequence()
  let hello = try WebSocketEvent.decode(eventBytes("hello"))
  #expect(try sequence.accept(hello))
  #expect(try !sequence.accept(hello))
  let reply = try WebSocketEvent.decode(Data(#"{"status":"OK","seq_reply":1}"#.utf8))
  #expect(try !sequence.accept(reply))
  #expect(throws: WebSocketFailure.sequenceGap) {
    try sequence.accept(WebSocketEvent.decode(eventBytes("future_unknown", seq: 2)))
  }
  #expect(try sequence.accept(WebSocketEvent.decode(eventBytes("future_unknown", seq: 1))))
}

@Test func backoffHasBoundedExponentialJitter() {
  let policy = WebSocketBackoff()
  #expect(policy.delay(attempt: 0, randomUnit: 0) == 0.5)
  #expect(policy.delay(attempt: 3, randomUnit: 1) == 8)
  #expect(policy.delay(attempt: 100, randomUnit: 1) == 30)
  #expect(policy.delay(attempt: 100, randomUnit: 0) == 15)
}

@Test @MainActor func importCannotUndoEditDeletionOrCrossWindowFence() throws {
  let sync = SynchronizationCoordinator()
  sync.setChannels([try channel()])
  let first = try #require(sync.beginImport())
  try sync.apply(
    WebSocketEvent.decode(eventBytes("post_edited", data: ["post": postJSON(revision: 20)])),
    origin: .live, userID: "user1")
  #expect(sync.commit(try page([postJSON()]), ticket: first))
  #expect(sync.posts.first?.updateAt == 20)
  let second = try #require(sync.beginImport())
  try sync.apply(
    WebSocketEvent.decode(
      eventBytes("post_deleted", data: ["post": postJSON(revision: 30, deleted: 30)])),
    origin: .live, userID: "user1")
  #expect(sync.commit(try page([postJSON(revision: 40)]), ticket: second))
  #expect(sync.posts.isEmpty)
  let stale = try #require(sync.beginImport())
  sync.reset()
  sync.setChannels([try channel()])
  #expect(!sync.commit(try page([postJSON()]), ticket: stale))
  #expect(sync.checkpoint == nil)
}

@Test @MainActor func authoritativeRecoveryRemovesMissedDeletesAndSuppressesMentions() throws {
  let sync = SynchronizationCoordinator()
  sync.setChannels([try channel()])
  let posted = try WebSocketEvent.decode(
    eventBytes("posted", data: ["post": postJSON(), "mentions": #"["user1"]"#]))
  try sync.apply(posted, origin: .recovery, userID: "user1")
  #expect(sync.mentionPostIDs.isEmpty)
  let ticket = try #require(sync.beginImport())
  sync.commit(try page([]), ticket: ticket)
  #expect(sync.posts.isEmpty)
  try sync.apply(posted, origin: .live, userID: "user1")
  try sync.apply(posted, origin: .live, userID: "user1")
  #expect(sync.posts.count == 1)
  #expect(sync.mentionPostIDs.isEmpty)
  let newPost = try WebSocketEvent.decode(
    eventBytes("posted", data: ["post": postJSON("post2"), "mentions": #"["user1"]"#]))
  try sync.apply(newPost, origin: .live, userID: "user1")
  try sync.apply(newPost, origin: .live, userID: "user1")
  #expect(sync.mentionPostIDs == ["post2"])
}

@Test @MainActor func routesPresenceTypingReactionsAndMetadata() throws {
  let sync = SynchronizationCoordinator()
  sync.setChannels([try channel()])
  try sync.apply(
    WebSocketEvent.decode(eventBytes("posted", data: ["post": postJSON()])), origin: .live,
    userID: "user1")
  try sync.apply(
    WebSocketEvent.decode(
      eventBytes("status_change", data: ["user_id": "other", "status": "online"])), origin: .live,
    userID: "user1")
  #expect(sync.statuses["other"] == "online")
  let now = Date()
  try sync.apply(
    WebSocketEvent.decode(eventBytes("typing", data: ["user_id": "other"])), origin: .live,
    userID: "user1", now: now)
  #expect(sync.typing.count == 1)
  sync.expireTyping(now: now.addingTimeInterval(9))
  #expect(sync.typing.isEmpty)
  let reaction = #"{"user_id":"other","post_id":"post1","emoji_name":"smile"}"#
  for name in ["reaction_added", "reaction_added", "reaction_removed"] {
    try sync.apply(
      WebSocketEvent.decode(eventBytes(name, data: ["reaction": reaction])), origin: .live,
      userID: "user1")
  }
  #expect(sync.reactionChanges.values.first == false)
  #expect(
    try sync.apply(
      WebSocketEvent.decode(eventBytes("channel_updated")), origin: .live, userID: "user1"))
  #expect(throws: WebSocketFailure.malformedMessage) {
    try sync.apply(
      WebSocketEvent.decode(eventBytes("posted", data: ["post": "broken"])), origin: .live,
      userID: "user1")
  }
}

@Test @MainActor func oneSocketPerSessionAndCleanShutdown() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let transport = TestSocketTransport([socket])
  let session = realtime(sockets: transport, http: RealtimeHTTP())
  defer { session.stop() }
  let credential = try realtimeCredential()
  session.start(credential: credential, unauthorized: {})
  try await eventually { session.state == .connected }
  session.start(credential: credential, unauthorized: {})
  #expect(transport.requests.count == 1)
  #expect(transport.requests.first?.url?.path == "/chat/api/v4/websocket")
  #expect(
    transport.requests.first?.value(forHTTPHeaderField: "Authorization")
      == "Bearer syntheticSocketSecret")
  #expect(session.synchronization.posts.count == 1)
  socket.push(try eventBytes("post_edited", seq: 1, data: ["post": postJSON(revision: 20)]))
  try await eventually { session.synchronization.posts.first?.updateAt == 20 }
  socket.push(
    try eventBytes("post_deleted", seq: 2, data: ["post": postJSON(revision: 30, deleted: 30)]))
  try await eventually { session.synchronization.posts.isEmpty }
  session.stop()
  #expect(socket.closed)
  #expect(session.state == .stopped)
  #expect(session.synchronization.channels.isEmpty)
}

@Test @MainActor func localRealtimeUsesOptedInHTTPAndWebSocket() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let transport = TestSocketTransport([socket])
  let http = RealtimeHTTP()
  let session = RealtimeSession(
    transport: transport, allowInsecureLocalhost: true,
    makeClient: { try MattermostAPIClient(server: $0, transport: http, log: { _ in }) })
  defer { session.stop() }
  session.start(
    credential: SessionCredential(
      server: try MattermostServer("http://127.0.0.1:8065", allowInsecureLocalhost: true),
      userID: "user1", token: try SessionToken("syntheticSocketSecret")), unauthorized: {})
  try await eventually { session.state == .connected }
  #expect(transport.requests.first?.url?.absoluteString == "ws://127.0.0.1:8065/api/v4/websocket")
}

@Test @MainActor func sequenceGapReconnectsAndRebuildsWindowWithoutDuplicates() async throws {
  let first = TestSocket()
  let second = TestSocket()
  first.push(try eventBytes("hello"))
  second.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let transport = TestSocketTransport([first, second])
  let session = realtime(sockets: transport, http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  await http.setPosts([postJSON("post2", revision: 50)])
  first.push(try eventBytes("posted", seq: 3, data: ["post": postJSON("missed")]))
  try await eventually { transport.requests.count == 2 && session.state == .connected }
  #expect(first.closed)
  #expect(session.synchronization.posts.map(\.id) == ["post2"])
  #expect(session.synchronization.mentionPostIDs.isEmpty)
}

@Test @MainActor func challengeAuthenticatesAndRejectedChallengeExpires() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  socket.push(try eventBytes("future_plugin", seq: 1))
  socket.push(Data(#"{"status":"OK","seq_reply":1}"#.utf8))
  let transport = TestSocketTransport([socket])
  let session = realtime(sockets: transport, http: RealtimeHTTP(), authentication: .challenge)
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  #expect(transport.requests.first?.value(forHTTPHeaderField: "Authorization") == nil)
  let sent = try #require(socket.sent.first)
  let challenge = try #require(JSONSerialization.jsonObject(with: sent) as? [String: Any])
  #expect(challenge["action"] as? String == "authentication_challenge")
  #expect((challenge["data"] as? [String: String])?["token"] == "syntheticSocketSecret")
  session.stop()

  let rejected = TestSocket()
  rejected.push(Data(#"{"status":"FAIL","seq_reply":1}"#.utf8))
  let failed = realtime(
    sockets: TestSocketTransport([rejected]), http: RealtimeHTTP(), authentication: .challenge)
  defer { failed.stop() }
  var expired = false
  failed.start(credential: try realtimeCredential(), unauthorized: { expired = true })
  try await eventually { expired }
  #expect(rejected.closed)
  #expect(failed.state == .stopped)
}

@Test @MainActor func sleepNetworkAndExpiredRESTStopSocketWork() async throws {
  let first = TestSocket()
  let second = TestSocket()
  first.push(try eventBytes("hello"))
  second.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let transport = TestSocketTransport([first, second])
  let session = realtime(sockets: transport, http: http)
  defer { session.stop() }
  var expired = false
  session.start(credential: try realtimeCredential(), unauthorized: { expired = true })
  try await eventually { session.state == .connected }
  session.suspend()
  #expect(first.closed)
  session.networkChanged(available: false)
  session.resume()
  #expect(session.state == .suspended)
  #expect(transport.requests.count == 1)
  session.networkChanged(available: true)
  try await eventually { session.state == .connected }
  await http.expire()
  session.retry()
  try await eventually { expired }
  #expect(second.closed)
  #expect(transport.requests.count == 2)
}

@Test func socketDeadlineCancelsSuspendedReceive() async throws {
  let socket = TestSocket()
  await #expect(throws: (any Error).self) {
    try await withSocketDeadline(socket, seconds: 0.01) { try await socket.receive() }
  }
  #expect(socket.closed)
}

private actor DelayedIdentityHTTP: HTTPTransport {
  let fallback = RealtimeHTTP()
  var first = true
  var entered = false
  var entryWaiter: CheckedContinuation<Void, Never>?
  var releaseWaiter: CheckedContinuation<Void, Never>?

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    if !first { return try await fallback.send(request) }
    first = false
    entered = true
    entryWaiter?.resume()
    entryWaiter = nil
    await withCheckedContinuation { releaseWaiter = $0 }
    return HTTPResponse(
      data: Data(),
      response: HTTPURLResponse(
        url: request.url!, statusCode: 401, httpVersion: nil, headerFields: nil)!)
  }

  func waitForEntry() async {
    if entered { return }
    await withCheckedContinuation { entryWaiter = $0 }
  }

  func release() {
    releaseWaiter?.resume()
    releaseWaiter = nil
  }
}

@Test @MainActor func oldUnauthorizedCallbackCannotExpireReplacementSession() async throws {
  let http = DelayedIdentityHTTP()
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let transport = TestSocketTransport([socket])
  let session = RealtimeSession(
    transport: transport,
    makeClient: {
      try MattermostAPIClient(server: $0, transport: http, log: { _ in })
    })
  defer { session.stop() }
  var oldExpired = false
  var newExpired = false
  session.start(credential: try realtimeCredential(), unauthorized: { oldExpired = true })
  await http.waitForEntry()
  session.stop()
  session.start(credential: try realtimeCredential(), unauthorized: { newExpired = true })
  try await eventually { session.state == .connected }
  await http.release()
  // Let the old task resume; its generation fence must reject the late 401.
  await Task.yield()
  #expect(!oldExpired && !newExpired)
  #expect(session.state == .connected)
  #expect(transport.requests.count == 1)
}

@MainActor private final class RealtimeCredentialStore: SessionCredentialStore {
  var credential: SessionCredential?
  func load() throws -> SessionCredential? { credential }
  func save(_ credential: SessionCredential) throws { self.credential = credential }
  func delete() throws { credential = nil }
}

@Test @MainActor func authenticationOwnsSocketExpirationAndLogout() async throws {
  let first = TestSocket()
  let second = TestSocket()
  first.push(try eventBytes("hello"))
  second.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let transport = TestSocketTransport([first, second])
  let live = realtime(sockets: transport, http: http)
  defer { live.stop() }
  let store = RealtimeCredentialStore()
  store.credential = try realtimeCredential()
  let auth = AuthenticationSession(
    store: store, realtime: live,
    makeClient: {
      try MattermostAPIClient(server: $0, transport: http, log: { _ in })
    })
  await auth.restore()
  try await eventually { live.state == .connected }
  await http.expire()
  live.retry()
  try await eventually { auth.phase == .reauthenticationRequired }
  #expect(first.closed)
  #expect(live.synchronization.posts.isEmpty)
  #expect(store.credential != nil)
  await auth.logout()
  #expect(auth.phase == .signedOut)
  #expect(store.credential == nil)
  #expect(live.state == .stopped)
}

@Test func unknownPayloadIsDiscardedAndFrameSizeIsBounded() throws {
  let event = try WebSocketEvent.decode(
    Data(#"{"event":"plugin_future","seq":0,"data":{"post":{},"status":true}}"#.utf8))
  #expect(event.event == "plugin_future")
  #expect(event.data == nil)
  #expect(throws: WebSocketFailure.capacityExceeded) {
    try WebSocketEvent.decode(Data(repeating: 0, count: 1_048_577))
  }
}

@Test @MainActor func reconnectRecoversMissedReactionRemoval() async throws {
  let first = TestSocket()
  let second = TestSocket()
  first.push(try eventBytes("hello"))
  second.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  await http.setPosts([postJSON().replacingOccurrences(of: "false", with: "true")])
  await http.setReactions([#"{"post_id":"post1","user_id":"other","emoji_name":"smile"}"#])
  let session = realtime(sockets: TestSocketTransport([first, second]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  #expect(session.synchronization.reactions.count == 1)
  await http.setReactions([])
  session.retry()
  try await eventually { session.state == .connected }
  #expect(session.synchronization.reactions.isEmpty)
  #expect(await http.reactionRequests == 2)
}

@Test @MainActor func restReactionBaselineCannotUndoConcurrentSocketRemoval() throws {
  let sync = SynchronizationCoordinator()
  sync.setChannels([try channel()])
  let initial = try #require(sync.beginImport())
  let posts = try page([postJSON()])
  sync.commit(posts, ticket: initial)
  let reactionJSON = #"{"post_id":"post1","user_id":"other","emoji_name":"smile"}"#
  let reaction = try JSONDecoder().decode(MattermostReaction.self, from: Data(reactionJSON.utf8))
  let ticket = try #require(sync.beginImport())
  try sync.apply(
    WebSocketEvent.decode(eventBytes("reaction_removed", data: ["reaction": reactionJSON])),
    origin: .recovery, userID: "user1")
  sync.commit(posts, reactions: [reaction], ticket: ticket)
  #expect(sync.reactions.isEmpty)
}

@Test @MainActor func olderReactionsOverlayEventsBeforeIncomingPostsBecomeVisible() throws {
  let sync = SynchronizationCoordinator()
  sync.setChannels([try channel()])
  sync.commit(try page([postJSON()]), ticket: try #require(sync.beginImport()))
  let ticket = try #require(sync.beginImport())
  let json = #"{"post_id":"older","user_id":"other","emoji_name":"smile"}"#
  let reaction = try JSONDecoder().decode(MattermostReaction.self, from: Data(json.utf8))
  try sync.apply(
    WebSocketEvent.decode(eventBytes("reaction_removed", data: ["reaction": json])),
    origin: .live, userID: "me")
  // An unrelated publication must not discard events for the pending history page.
  try sync.apply(
    WebSocketEvent.decode(eventBytes("post_edited", data: ["post": postJSON(revision: 20)])),
    origin: .live, userID: "me")
  sync.prepend(try page([postJSON("older")]), reactions: [reaction], ticket: ticket)
  #expect(sync.posts.contains { $0.id == "older" })
  #expect(sync.reactions.isEmpty)
  let next = try #require(sync.beginImport())
  sync.prepend(try page([postJSON("older")]), reactions: [reaction], ticket: next)
  #expect(sync.reactions == [reaction])
  try sync.apply(
    WebSocketEvent.decode(
      eventBytes("post_deleted", data: ["post": postJSON("older", deleted: 30)])),
    origin: .live, userID: "me")
  #expect(sync.reactions.isEmpty)
}

@Test @MainActor func restDeletionCannotBeResurrectedByDelayedSocketPost() throws {
  let sync = SynchronizationCoordinator()
  sync.setChannels([try channel()])
  let ticket = try #require(sync.beginImport())
  sync.commit(try page([postJSON(deleted: 30)]), ticket: ticket)
  try sync.apply(
    WebSocketEvent.decode(
      eventBytes("posted", data: ["post": postJSON(), "mentions": #"["user1"]"#])), origin: .live,
    userID: "user1")
  #expect(sync.posts.isEmpty)
  #expect(sync.mentionPostIDs.isEmpty)
}

@Test @MainActor func detachingThreadMovesItToOwnSessionUntilClosedOrStopped() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let session = realtime(sockets: TestSocketTransport([socket]), http: RealtimeHTTP())
  defer { session.stop() }
  #expect(await session.detachThread() == nil)
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  let root = MattermostPost(
    id: "root", userID: "user1", channelID: "channel1", rootID: "", message: "Synthetic root",
    createAt: 1, updateAt: 1, deleteAt: 0, hasReactions: nil)
  session.thread.open(root)
  #expect(await session.detachThread() == "root")
  #expect(session.thread.rootID == nil)
  let detached = try #require(session.detachedThreads["root"])
  #expect(detached.rootID == "root" && detached.channelID == "channel1")
  #expect(detached !== session.thread)
  // Reopening the same thread reuses the existing window session.
  session.thread.open(root)
  #expect(await session.detachThread() == "root")
  #expect(session.detachedThreads["root"] === detached)
  await session.closeDetachedThread("root")
  #expect(session.detachedThreads.isEmpty)
  #expect(detached.rootID == nil)
  session.thread.open(root)
  _ = await session.detachThread()
  #expect(session.detachedThreads.count == 1)
  session.stop()
  #expect(session.detachedThreads.isEmpty)
}

@Test @MainActor func openingDetachedThreadSkipsSidePanel() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let session = realtime(sockets: TestSocketTransport([socket]), http: RealtimeHTTP())
  defer { session.stop() }
  let reply = MattermostPost(
    id: "reply", userID: "user1", channelID: "channel1", rootID: "root", message: "Reply",
    createAt: 2, updateAt: 2, deleteAt: 0, hasReactions: nil)
  #expect(await session.openDetachedThread(reply) == nil)
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  #expect(await session.openDetachedThread(reply) == "root")
  #expect(session.thread.rootID == nil)
  let detached = try #require(session.detachedThreads["root"])
  #expect(detached.rootID == "root" && detached.channelID == "channel1")
  // Opening again reuses the existing window session.
  #expect(await session.openDetachedThread(reply) == "root")
  #expect(session.detachedThreads["root"] === detached)
  await session.closeDetachedThread("root")
  // A thread already in the side panel moves out of it.
  let root = MattermostPost(
    id: "root", userID: "user1", channelID: "channel1", rootID: "", message: "Synthetic root",
    createAt: 1, updateAt: 1, deleteAt: 0, hasReactions: nil)
  session.thread.open(root)
  #expect(await session.openDetachedThread(reply) == "root")
  #expect(session.thread.rootID == nil)
  #expect(session.detachedThreads.count == 1)
}

/// Default for tests: any external icon request is a failure the test did not expect.
private struct RejectingIconTransport: HTTPTransport {
  func send(_ request: URLRequest) async throws -> HTTPResponse {
    Issue.record("Unexpected external icon request to \(request.url?.host ?? "")")
    throw APIError.invalidResponse
  }
}

private actor RecordingIconTransport: HTTPTransport {
  private(set) var requests: [URLRequest] = []

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    return HTTPResponse(
      data: Data(repeating: 1, count: 8),
      response: HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil,
        headerFields: ["Content-Type": "image/png"])!)
  }
}

@Test @MainActor func trustedIconDomainsLoadExternalIconsWithoutCredentials() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let icons = RecordingIconTransport()
  let session = realtime(
    sockets: TestSocketTransport([socket]), http: RealtimeHTTP(), iconTransport: icons)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  let icon = "https://images.example.org/hook.png"
  // Not trusted yet: nothing is requested.
  #expect(!session.canLoadPostIcon(icon))
  await session.loadPostIcon(icon)
  #expect(await icons.requests.isEmpty)
  session.trustedIconDomains = TrustedIconDomains.parse("example.org")
  #expect(session.canLoadPostIcon(icon))
  #expect(!session.canLoadPostIcon("https://images.example.org.evil.test/hook.png"))
  #expect(!session.canLoadPostIcon("http://images.example.org/hook.png"))
  await session.loadPostIcon(icon)
  #expect(session.postIcons[icon]?.count == 8)
  let request = try #require(await icons.requests.first)
  #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
  #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
  #expect(request.httpShouldHandleCookies == false)
}

@Test @MainActor func authorLoadsFetchPresenceForMessageAvatars() async throws {
  let socket = TestSocket()
  socket.push(try eventBytes("hello"))
  let http = RealtimeHTTP()
  let session = realtime(sockets: TestSocketTransport([socket]), http: http)
  defer { session.stop() }
  session.start(credential: try realtimeCredential(), unauthorized: {})
  try await eventually { session.state == .connected }
  #expect(session.presence(for: "third") == nil)
  await session.loadAuthor("third")
  #expect(session.presence(for: "third") == "dnd")
  // Live socket changes win over the fetched snapshot.
  socket.push(
    try eventBytes(
      "status_change", seq: 1, data: ["user_id": "third", "status": "online"], channel: ""))
  try await eventually { session.presence(for: "third") == "online" }
  session.stop()
  #expect(session.presence(for: "third") == nil)
}
