import Foundation
import Synchronization
import Testing

@testable import MattermacCore

private let userJSON = #"{"id":"user1","username":"tester","unneeded":"ignored"}"#
private let postJSON =
  #"{"id":"post1","user_id":"user1","channel_id":"channel1","root_id":"","message":"Synthetic post","create_at":1700000000123,"update_at":1700000000123,"delete_at":0}"#

private actor ScriptedTransport: HTTPTransport {
  enum Step: Sendable {
    case response(Int, String, [String: String] = [:])
    case failure(URLError.Code)
    case suspend
  }

  private var steps: [Step]
  private(set) var requests: [URLRequest] = []

  init(_ steps: [Step]) { self.steps = steps }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    guard !steps.isEmpty else { throw APIError.transportFailed }
    switch steps.removeFirst() {
    case .response(let status, let json, let headers):
      return HTTPResponse(
        data: Data(json.utf8),
        response: HTTPURLResponse(
          url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: headers)!)
    case .failure(let code): throw URLError(code, userInfo: [NSLocalizedDescriptionKey: "secret"])
    case .suspend:
      try await Task.sleep(for: .seconds(60))
      throw APIError.transportFailed
    }
  }
}

private actor Delays {
  private(set) var values: [TimeInterval] = []
  func append(_ value: TimeInterval) { values.append(value) }
}

@Test func channelMemberManagementUsesDistinctAuthenticatedRequests() async throws {
  let roster =
    #"[{"channel_id":"channel1","user_id":"a","roles":"channel_user channel_admin"},"#
    + #"{"channel_id":"channel1","user_id":"b","roles":"channel_user channel_admin","scheme_admin":false},"#
    + #"{"channel_id":"channel1","user_id":"c","roles":"channel_user","scheme_admin":true},"#
    + #"{"channel_id":"channel1","user_id":"d","roles":"channel_user","scheme_admin":false}]"#
  let transport = ScriptedTransport([
    .response(200, roster), .response(201, "{}"), .response(200, "{}"), .response(200, "{}"),
    .failure(.timedOut),
  ])
  let api = try client(transport)
  let token = try SessionToken("syntheticToken")
  let members = try await api.channelMembers(channelID: "channel1", page: 1, token: token)
  #expect(members.map(\.userID) == ["a", "b", "c", "d"])
  #expect(members.map(\.isAdmin) == [true, true, true, false])
  try await api.addChannelMember(channelID: "channel1", userID: "user2", token: token)
  try await api.setChannelAdmin(true, channelID: "channel1", userID: "user2", token: token)
  try await api.removeChannelMember(channelID: "channel1", userID: "user2", token: token)
  await #expect(throws: APIError.timedOut) {
    try await api.addChannelMember(channelID: "channel1", userID: "user3", token: token)
  }
  await #expect(throws: APIError.invalidConfiguration) {
    try await api.removeChannelMember(channelID: "channel1", userID: "", token: token)
  }
  let requests = await transport.requests
  #expect(requests.count == 5)
  #expect(requests.map(\.httpMethod) == ["GET", "POST", "PUT", "DELETE", "POST"])
  #expect(requests[0].url?.path == "/mattermost/api/v4/channels/channel1/members")
  #expect(requests[0].url?.query == "page=1&per_page=200")
  #expect(requests[1].url?.path == "/mattermost/api/v4/channels/channel1/members")
  #expect(
    try JSONDecoder().decode([String: String].self, from: #require(requests[1].httpBody))
      == ["user_id": "user2"])
  #expect(
    requests[2].url?.path == "/mattermost/api/v4/channels/channel1/members/user2/schemeRoles")
  #expect(
    try JSONDecoder().decode([String: Bool].self, from: #require(requests[2].httpBody))
      == ["scheme_admin": true, "scheme_user": true])
  #expect(requests[3].url?.path == "/mattermost/api/v4/channels/channel1/members/user2")
  for request in requests {
    #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer syntheticToken")
  }
}

@Test func channelMemberEntriesSortAndLabelStably() {
  let named = MattermostUser(
    id: "2", username: "Bob", firstName: "Bob", lastName: "Stone", mfaActive: nil)
  let bare = MattermostUser(
    id: "1", username: "alice", firstName: "", lastName: nil, mfaActive: nil)
  let entries = ChannelMemberEntry.sorted([
    ChannelMemberEntry(user: named, isAdmin: true), ChannelMemberEntry(user: bare, isAdmin: false),
  ])
  #expect(entries.map(\.id) == ["1", "2"])
  #expect(entries.map(\.displayName) == ["@alice", "Bob Stone (@Bob)"])
}

@Test func channelSettingsUsePatchPrivacyAndOwnMembership() async throws {
  let updated =
    #"{"id":"c1","team_id":"t","name":"n","display_name":"Renamed","type":"O","header":"New"}"#
  let converted = #"{"id":"c1","team_id":"t","name":"n","display_name":"Renamed","type":"P"}"#
  let member = #"{"channel_id":"c1","user_id":"me","roles":"channel_user","scheme_admin":true}"#
  let transport = ScriptedTransport([
    .response(200, member), .response(200, updated), .response(200, converted),
    .response(200, #"{"id":"other","team_id":"t","name":"n","display_name":"X","type":"O"}"#),
  ])
  let api = try client(transport)
  let token = try SessionToken("syntheticToken")
  #expect(try await api.ownChannelMember(channelID: "c1", token: token).isAdmin)
  let patched = try await api.patchChannel(
    channelID: "c1", displayName: "  Renamed ", header: "New", token: token)
  #expect(patched.displayName == "Renamed" && patched.header == "New")
  #expect(try await api.setChannelPrivate(true, channelID: "c1", token: token).type == "P")
  await #expect(throws: APIError.decodingFailed) {
    try await api.setChannelPrivate(false, channelID: "c1", token: token)
  }
  await #expect(throws: APIError.invalidConfiguration) {
    try await api.patchChannel(channelID: "c1", displayName: "  ", header: "", token: token)
  }
  await #expect(throws: APIError.invalidConfiguration) {
    try await api.patchChannel(
      channelID: "c1", displayName: "ok", header: String(repeating: "h", count: 1025),
      token: token)
  }
  let requests = await transport.requests
  #expect(requests.count == 4)
  #expect(requests.map(\.httpMethod) == ["GET", "PUT", "PUT", "PUT"])
  #expect(requests[0].url?.path == "/mattermost/api/v4/channels/c1/members/me")
  #expect(requests[1].url?.path == "/mattermost/api/v4/channels/c1/patch")
  #expect(
    try JSONDecoder().decode([String: String].self, from: #require(requests[1].httpBody))
      == ["display_name": "Renamed", "header": "New"])
  #expect(requests[2].url?.path == "/mattermost/api/v4/channels/c1/privacy")
  #expect(
    try JSONDecoder().decode([String: String].self, from: #require(requests[2].httpBody))
      == ["privacy": "P"])
  #expect(
    try JSONDecoder().decode([String: String].self, from: #require(requests[3].httpBody))
      == ["privacy": "O"])
}

@Test func channelHeaderDecodesAndSurvivesEncoding() throws {
  let decoder = JSONDecoder()
  let channel = try decoder.decode(
    MattermostChannel.self,
    from: Data(
      #"{"id":"c","team_id":"t","name":"n","display_name":"N","type":"O","header":"**Hi** there"}"#
        .utf8))
  #expect(channel.header == "**Hi** there")
  #expect(
    try decoder.decode(MattermostChannel.self, from: JSONEncoder().encode(channel)) == channel)
  let bare = try decoder.decode(
    MattermostChannel.self,
    from: Data(#"{"id":"c","team_id":"t","name":"n","display_name":"N","type":"O"}"#.utf8))
  #expect(bare.header == nil)
}

@Test func systemAdminsAreListedAsChannelAdmins() throws {
  let decode = { (json: String) in
    try JSONDecoder().decode(MattermostUser.self, from: Data(json.utf8))
  }
  let system = try decode(#"{"id":"s","username":"root","roles":"system_user system_admin"}"#)
  let plain = try decode(#"{"id":"p","username":"pat","roles":"system_user"}"#)
  let legacy = try decode(#"{"id":"l","username":"lee"}"#)
  let entries = [system, plain, legacy].map { ChannelMemberEntry(user: $0, isAdmin: false) }
  #expect(entries.map(\.isSystemAdmin) == [true, false, false])
  #expect(entries.map(\.isListedAsAdmin) == [true, false, false])
  #expect(ChannelMemberEntry(user: plain, isAdmin: true).isListedAsAdmin)
}

@Test func muteAndUnmutePatchMarkUnreadWithoutRetry() async throws {
  let transport = ScriptedTransport([
    .response(200, "{}"), .response(200, "{}"), .failure(.timedOut),
  ])
  let api = try client(transport)
  let token = try SessionToken("syntheticToken")
  try await api.setChannelMuted(true, channelID: "channel1", userID: "user1", token: token)
  try await api.setChannelMuted(false, channelID: "channel1", userID: "user1", token: token)
  await #expect(throws: APIError.timedOut) {
    try await api.setChannelMuted(true, channelID: "channel1", userID: "user1", token: token)
  }
  await #expect(throws: APIError.invalidConfiguration) {
    try await api.setChannelMuted(true, channelID: "", userID: "user1", token: token)
  }
  let requests = await transport.requests
  #expect(requests.count == 3)
  for (index, value) in [(0, "mention"), (1, "all")] {
    #expect(requests[index].httpMethod == "PUT")
    #expect(
      requests[index].url?.path == "/mattermost/api/v4/channels/channel1/members/user1/notify_props"
    )
    #expect(requests[index].value(forHTTPHeaderField: "Authorization") == "Bearer syntheticToken")
    let body = try JSONDecoder().decode(
      [String: String].self, from: #require(requests[index].httpBody))
    #expect(body == ["mark_unread": value])
  }
}

@Test func leaveAndCloseUseDistinctAuthenticatedMutationsWithoutRetry() async throws {
  let transport = ScriptedTransport([
    .response(200, "{}"), .response(200, "{}"), .response(200, "{}"), .failure(.timedOut),
  ])
  let api = try client(transport)
  let token = try SessionToken("syntheticToken")
  let direct = try JSONDecoder().decode(
    MattermostChannel.self,
    from: Data(#"{"id":"dm","team_id":"","name":"user1__peer","display_name":"","type":"D"}"#.utf8))
  try await api.leaveChannel(channelID: "channel1", userID: "user1", token: token)
  try await api.setConversationVisible(false, channel: direct, userID: "user1", token: token)
  try await api.setConversationVisible(true, channel: direct, userID: "user1", token: token)
  await #expect(throws: APIError.timedOut) {
    try await api.leaveChannel(channelID: "channel2", userID: "user1", token: token)
  }
  let requests = await transport.requests
  #expect(requests.count == 4)
  #expect(requests[0].httpMethod == "DELETE")
  #expect(requests[0].url?.path == "/mattermost/api/v4/channels/channel1/members/user1")
  #expect(requests[1].httpMethod == "PUT")
  #expect(requests[1].url?.path == "/mattermost/api/v4/users/user1/preferences")
  for (index, value) in [(1, "false"), (2, "true")] {
    let body = try JSONDecoder().decode(
      [ConversationPreference].self, from: #require(requests[index].httpBody))
    #expect(body.count == 1)
    #expect(body[0].userID == "user1")
    #expect(body[0].category == "direct_channel_show")
    #expect(body[0].name == "peer")
    #expect(body[0].value == value)
  }
  #expect(
    requests.allSatisfy {
      $0.value(forHTTPHeaderField: "Authorization") == "Bearer syntheticToken"
    })
}

@Test func sidebarFiltersClosedConversationsButKeepsJoinedChannels() async throws {
  let transport = ScriptedTransport([
    .response(
      200,
      #"[{"id":"dm","team_id":"","name":"peer__user1","display_name":"","type":"D"},{"id":"group","team_id":"","name":"group","display_name":"Group","type":"G"},{"id":"open","team_id":"team1","name":"open","display_name":"Open","type":"O"},{"id":"visible","team_id":"","name":"user1__other","display_name":"","type":"D"}]"#
    ),
    .response(
      200,
      #"[{"user_id":"user1","category":"direct_channel_show","name":"peer","value":"false"},{"user_id":"user1","category":"group_channel_show","name":"group","value":"false"}]"#
    ),
  ])
  let visible = try await client(transport).sidebarChannels(
    userID: "user1", token: SessionToken("syntheticToken"))
  #expect(visible.map(\.id) == ["open", "visible"])
}

@Test func historyCursorAndAvatarUseAuthenticatedSubpathEndpoints() async throws {
  let transport = ScriptedTransport([
    .response(200, "{\"order\":[\"post1\"],\"posts\":{\"post1\":\(postJSON)}}"),
    .response(200, "synthetic-image"),
  ])
  let api = try client(transport)
  let token = try SessionToken("syntheticToken")
  #expect(
    try await api.olderPosts(channelID: "channel1", before: "cursor1", token: token).posts.count
      == 1)
  #expect(try await api.avatar(userID: "user1", token: token) == Data("synthetic-image".utf8))
  let requests = await transport.requests
  #expect(requests[0].url?.query == "before=cursor1&per_page=100")
  #expect(requests[1].url?.path == "/mattermost/api/v4/users/user1/image")
  #expect(
    requests.allSatisfy {
      $0.httpMethod == "GET"
        && $0.value(forHTTPHeaderField: "Authorization") == "Bearer syntheticToken"
    })
}

@Test func teamIconUsesAuthenticatedSubpathAndRejectsInvalidImages() async throws {
  let transport = ScriptedTransport([
    .response(200, "synthetic-image", ["Content-Type": "image/png"]),
    .response(200, "<html>proxy error</html>", ["Content-Type": "text/html"]),
    .response(200, String(repeating: "x", count: 262_145), ["Content-Type": "image/png"]),
    .response(404, "{}"),
  ])
  let api = try client(transport)
  let token = try SessionToken("syntheticToken")
  #expect(try await api.teamIcon(teamID: "team1", token: token) == Data("synthetic-image".utf8))
  for _ in 0..<2 {
    await #expect(throws: APIError.decodingFailed) {
      try await api.teamIcon(teamID: "team1", token: token)
    }
  }
  await #expect(throws: APIError.self) {
    try await api.teamIcon(teamID: "missing", token: token)
  }
  let request = try #require(await transport.requests.first)
  #expect(request.url?.path == "/mattermost/api/v4/teams/team1/image")
  #expect(request.httpMethod == "GET")
  #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer syntheticToken")
  #expect(request.value(forHTTPHeaderField: "Accept") == "image/png")
}

private func client(
  _ transport: ScriptedTransport,
  policy: APIRetryPolicy = .standard,
  sleep: @escaping @Sendable (TimeInterval) async throws -> Void = { _ in },
  log: @escaping @Sendable (APIRequestEvent) -> Void = { _ in }
) throws -> MattermostAPIClient {
  try MattermostAPIClient(
    server: MattermostServer("https://example.com/mattermost/"), transport: transport,
    requestTimeout: 12, retryPolicy: policy, sleep: sleep, log: log)
}

@Test func channelViewUsesAuthenticatedPostWithoutMarkingPreviousChannelOrRetrying() async throws {
  let transport = ScriptedTransport([.response(200, #"{"status":"OK"}"#), .failure(.timedOut)])
  let api = try client(transport)
  let token = try SessionToken("syntheticToken")
  try await api.viewChannel(channelID: "channel1", token: token)
  await #expect(throws: APIError.timedOut) {
    try await api.viewChannel(channelID: "channel2", token: token)
  }
  let requests = await transport.requests
  #expect(requests.count == 2)
  let request = try #require(requests.first)
  #expect(request.url?.path == "/mattermost/api/v4/channels/members/me/view")
  #expect(request.httpMethod == "POST")
  #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer syntheticToken")
  let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: Any]
  #expect(body?["channel_id"] as? String == "channel1")
  #expect(body?["prev_channel_id"] as? String == "")
  #expect(body?["collapsed_threads_supported"] as? Bool == false)
}

@Test func loginEncodesMFAAndReadsCaseInsensitiveHeader() async throws {
  let transport = ScriptedTransport([.response(200, userJSON, ["tOkEn": "syntheticToken"])])
  let session = try await client(transport).login(
    LoginCredentials(
      loginID: "tester@example.com", password: "syntheticPassword", mfaCode: "001234"))
  #expect(session.user.id == "user1")
  #expect(session.user.mfaActive == nil)
  #expect(session.token.value == "syntheticToken")
  let request = try #require(await transport.requests.first)
  #expect(request.url?.absoluteString == "https://example.com/mattermost/api/v4/users/login")
  #expect(request.httpMethod == "POST")
  #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
  #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
  #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
  #expect(request.timeoutInterval == 12)
  #expect(!request.httpShouldHandleCookies)
  #expect(request.cachePolicy == .reloadIgnoringLocalCacheData)
  let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: String]
  #expect(
    body == ["login_id": "tester@example.com", "password": "syntheticPassword", "token": "001234"])
}

@Test func passwordOnlyLoginOmitsMFA() async throws {
  let transport = ScriptedTransport([.response(200, userJSON, ["Token": "syntheticToken"])])
  _ = try await client(transport).login(LoginCredentials(loginID: "tester", password: "synthetic"))
  let request = try #require(await transport.requests.first)
  let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: String]
  #expect(body?["token"] == nil)
}

@Test func initialReadEndpointsAndLogoutWorkWithoutUI() async throws {
  let transport = ScriptedTransport([
    .response(200, userJSON),
    .response(200, #"[{"id":"team1","name":"test","display_name":"Test"}]"#),
    .response(
      200,
      #"[{"id":"channel1","team_id":"team1","name":"test","display_name":"Test","type":"future"}]"#),
    .response(200, "{\"order\":[\"post1\"],\"posts\":{\"post1\":\(postJSON)}}"),
    .response(200, #"{"status":"OK"}"#),
  ])
  let api = try client(transport)
  let token = try SessionToken("syntheticToken")
  #expect(try await api.currentUser(token: token).username == "tester")
  #expect(try await api.teams(token: token).first?.displayName == "Test")
  #expect(try await api.channels(teamID: "team1", token: token).first?.type == "future")
  let posts = try await api.channelPosts(
    channelID: "channel1", page: PostPage(number: 2, size: 25), token: token)
  #expect(posts.orderedPosts.map(\.id) == ["post1"])
  #expect(posts.posts["post1"]?.createAt == 1_700_000_000_123)
  try await api.logout(token: token)
  let requests = await transport.requests
  #expect(
    requests.map { $0.url!.path } == [
      "/mattermost/api/v4/users/me", "/mattermost/api/v4/users/me/teams",
      "/mattermost/api/v4/users/me/teams/team1/channels",
      "/mattermost/api/v4/channels/channel1/posts", "/mattermost/api/v4/users/logout",
    ])
  #expect(requests.map(\.httpMethod) == ["GET", "GET", "GET", "GET", "POST"])
  #expect(
    requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer syntheticToken" }
  )
  #expect(requests[3].url?.query == "page=2&per_page=25")
}

@Test func postCreationEncodesOnlyWritableFields() async throws {
  let transport = ScriptedTransport([.response(201, postJSON)])
  let post = try await client(transport).createPost(
    CreatePost(channelID: "channel1", message: "Synthetic post", rootID: "root1"),
    token: SessionToken("syntheticToken"))
  #expect(post.id == "post1")
  let request = try #require(await transport.requests.first)
  #expect(request.httpMethod == "POST")
  #expect(request.url?.path == "/mattermost/api/v4/posts")
  let body = try JSONSerialization.jsonObject(with: #require(request.httpBody)) as? [String: String]
  #expect(body == ["channel_id": "channel1", "message": "Synthetic post", "root_id": "root1"])
}

@Test func navigationReadsMembershipsAndBatchesPeerProfiles() async throws {
  let transport = ScriptedTransport([
    .response(200, #"[{"channel_id":"channel1","msg_count":8,"mention_count":2}]"#),
    .response(200, "[\(userJSON)]"),
  ])
  let api = try client(transport)
  let token = try SessionToken("syntheticToken")
  let members = try await api.channelMemberships(teamID: "team1", token: token)
  #expect(members.first?.msgCount == 8)
  #expect(members.first?.mentionCount == 2)
  #expect(try await api.users(ids: ["user1"], token: token).first?.username == "tester")
  let requests = await transport.requests
  #expect(requests[0].url?.path == "/mattermost/api/v4/users/me/teams/team1/channels/members")
  #expect(requests[0].httpMethod == "GET")
  #expect(requests[1].url?.path == "/mattermost/api/v4/users/ids")
  #expect(requests[1].httpMethod == "POST")
  #expect(
    try JSONDecoder().decode([String].self, from: #require(requests[1].httpBody)) == ["user1"])
  await #expect(throws: APIError.invalidConfiguration) {
    try await api.users(ids: Array(repeating: "user1", count: 201), token: token)
  }
}

@Test func reactionReadsUseBearerAndTolerateEmptyServerLists() async throws {
  let transport = ScriptedTransport([
    .response(200, #"[{"user_id":"user1","post_id":"post1","emoji_name":"smile"}]"#),
    .response(200, "null"),
  ])
  let api = try client(transport)
  let token = try SessionToken("syntheticToken")
  #expect(try await api.postReactions(postID: "post1", token: token).first?.emojiName == "smile")
  #expect(try await api.postReactions(postID: "post1", token: token).isEmpty)
  let request = try #require(await transport.requests.first)
  #expect(request.url?.path == "/mattermost/api/v4/posts/post1/reactions")
  #expect(request.httpMethod == "GET")
  #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer syntheticToken")
}

@Test(arguments: [301, 304, 400, 401, 403, 404, 429, 500, 503])
func statusFailuresAreTypedAndSanitized(status: Int) async throws {
  let transport = ScriptedTransport([
    .response(status, #"{"message":"secret","detailed_error":"private"}"#)
  ])
  let api = try client(transport, policy: APIRetryPolicy(maximumAttempts: 1))
  let expected: APIError
  switch status {
  case 401: expected = .unauthorized
  case 403: expected = .forbidden
  case 429: expected = .rateLimited(retryAfter: nil)
  default: expected = .http(status: status, retryAfter: nil)
  }
  await #expect(throws: expected) {
    try await api.currentUser(token: SessionToken("syntheticToken"))
  }
  #expect(await transport.requests.count == 1)
}

@Test func malformedSuccessAndMissingTokenAreTyped() async throws {
  let transport = ScriptedTransport([
    .response(200, "not JSON"), .response(200, userJSON),
    .response(200, userJSON, ["Token": "bad token"]),
  ])
  let api = try client(transport)
  await #expect(throws: APIError.decodingFailed) {
    try await api.currentUser(token: SessionToken("syntheticToken"))
  }
  let credentials = try LoginCredentials(loginID: "tester", password: "synthetic")
  await #expect(throws: APIError.missingSessionToken) { try await api.login(credentials) }
  await #expect(throws: APIError.invalidCredentials) { try await api.login(credentials) }
  #expect(await transport.requests.count == 3)
}

@Test func safeReadsRetryWithBoundedBackoff() async throws {
  let transport = ScriptedTransport([
    .failure(.networkConnectionLost), .response(503, ""), .response(200, userJSON),
  ])
  let delays = Delays()
  let api = try client(transport, sleep: { await delays.append($0) })
  #expect(try await api.currentUser(token: SessionToken("syntheticToken")).id == "user1")
  #expect(await delays.values == [0.5, 1])
  #expect(await transport.requests.count == 3)
}

@Test func retryBudgetEndsAfterThreeAttempts() async throws {
  let transport = ScriptedTransport(Array(repeating: .response(503, ""), count: 3))
  let delays = Delays()
  let api = try client(transport, sleep: { await delays.append($0) })
  await #expect(throws: APIError.http(status: 503, retryAfter: nil)) {
    try await api.currentUser(token: SessionToken("syntheticToken"))
  }
  #expect(await transport.requests.count == 3)
  #expect(await delays.values == [0.5, 1])
}

@Test(arguments: [429, 503])
func serverRetryMinimumIsRespected(status: Int) async throws {
  let transport = ScriptedTransport([
    .response(status, "", ["Retry-After": "3"]), .response(200, userJSON),
  ])
  let delays = Delays()
  _ = try await client(transport, sleep: { await delays.append($0) })
    .currentUser(token: SessionToken("syntheticToken"))
  #expect(await delays.values == [3])
}

@Test func longServerGuidanceReturnsWithoutEarlyRetry() async throws {
  let transport = ScriptedTransport([.response(429, "", ["Retry-After": "120"])])
  let api = try client(transport, sleep: { _ in Issue.record("Should not sleep") })
  await #expect(throws: APIError.rateLimited(retryAfter: 120)) {
    try await api.currentUser(token: SessionToken("syntheticToken"))
  }
  #expect(await transport.requests.count == 1)
}

@Test(arguments: [
  URLError.timedOut, .notConnectedToInternet, .cannotFindHost, .dnsLookupFailed,
  .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate,
  .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot,
])
func networkFailuresAreTyped(code: URLError.Code) async throws {
  let transport = ScriptedTransport([.failure(code)])
  let api = try client(transport, policy: APIRetryPolicy(maximumAttempts: 1))
  let expected: APIError =
    code == .timedOut
    ? .timedOut
    : code == .notConnectedToInternet ? .offline : .network(code: code.rawValue)
  await #expect(throws: expected) {
    try await api.currentUser(token: SessionToken("syntheticToken"))
  }
}

@Test func deactivatedIdentityRequiresReauthentication() async throws {
  let transport = ScriptedTransport([
    .response(200, #"{"id":"user1","username":"removed","delete_at":123}"#)
  ])
  await #expect(throws: APIError.unauthorized) {
    try await client(transport).currentUser(token: SessionToken("syntheticToken"))
  }
  #expect(await transport.requests.count == 1)
}

@Test func malformedPostDictionaryCannotPublishDuplicateIdentities() async throws {
  let transport = ScriptedTransport([
    .response(200, "{\"order\":[],\"posts\":{\"post1\":\(postJSON),\"alias\":\(postJSON)}}"),
    .response(200, "{\"order\":[\"post1\",\"post1\"],\"posts\":{\"post1\":\(postJSON)}}"),
  ])
  let api = try client(transport)
  for _ in 0..<2 {
    await #expect(throws: APIError.decodingFailed) {
      try await api.channelPosts(channelID: "channel1", token: SessionToken("syntheticToken"))
    }
  }
  #expect(await transport.requests.count == 2)
}

@Test func recoveryMessagesDescribeDNSAndTLSWithoutSensitiveDetails() {
  #expect(APIError.network(code: URLError.cannotFindHost.rawValue).recoveryMessage.contains("DNS"))
  for code in [URLError.serverCertificateUntrusted, .serverCertificateHasBadDate] {
    #expect(APIError.network(code: code.rawValue).recoveryMessage.contains("certificate"))
  }
  #expect(APIError.decodingFailed.recoveryMessage.contains("unreadable"))
  #expect(APIError.http(status: 503, retryAfter: nil).recoveryMessage.contains("temporarily"))
}

@Test(arguments: [
  ScriptedTransport.Step.response(503, ""), .response(429, "", ["Retry-After": "1"]),
  .failure(.timedOut), .failure(.networkConnectionLost),
])
private func writesAndLoginNeverRetry(step: ScriptedTransport.Step) async throws {
  let transport = ScriptedTransport([step, step, step])
  let api = try client(transport, sleep: { _ in Issue.record("Writes must not retry") })
  let token = try SessionToken("syntheticToken")
  do {
    _ = try await api.createPost(CreatePost(channelID: "channel1", message: "Test"), token: token)
  } catch {}
  do { _ = try await api.login(LoginCredentials(loginID: "tester", password: "synthetic")) } catch {
  }
  do { try await api.logout(token: token) } catch {}
  #expect(await transport.requests.count == 3)
}

@Test func cancellationStopsInflightRequest() async throws {
  let transport = ScriptedTransport([.suspend])
  let api = try client(transport)
  let task = Task { try await api.currentUser(token: SessionToken("syntheticToken")) }
  // Bounded wait for the request to start; cancellation must reach the suspended transport.
  for _ in 0..<1000 {
    if await !transport.requests.isEmpty { break }
    try await Task.sleep(for: .milliseconds(1))
  }
  task.cancel()
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(await transport.requests.count == 1)
}

@Test func cancellationDuringBackoffPreventsNextAttempt() async throws {
  let transport = ScriptedTransport([.response(503, "")])
  let enteredSleep = Mutex(false)
  let api = try client(
    transport,
    sleep: { _ in
      enteredSleep.withLock { $0 = true }
      try await Task.sleep(for: .seconds(60))
    })
  let task = Task { try await api.currentUser(token: SessionToken("syntheticToken")) }
  for _ in 0..<1000 {
    if enteredSleep.withLock({ $0 }) { break }
    try await Task.sleep(for: .milliseconds(1))
  }
  task.cancel()
  await #expect(throws: CancellationError.self) { try await task.value }
  #expect(await transport.requests.count == 1)
}

@Test func loggingContainsOnlyFixedRequestMetadata() async throws {
  let events = Mutex<[APIRequestEvent]>([])
  let transport = ScriptedTransport([.response(200, userJSON, ["Token": "syntheticSecret"])])
  let api = try client(transport, log: { event in events.withLock { $0.append(event) } })
  _ = try await api.login(
    LoginCredentials(loginID: "private@example.com", password: "privatePassword"))
  #expect(
    events.withLock { $0 } == [
      APIRequestEvent(operation: .login, attempt: 1, outcome: .started),
      APIRequestEvent(operation: .login, attempt: 1, outcome: .response(status: 200)),
    ])
  let token = try SessionToken("syntheticSecret")
  let credentials = try LoginCredentials(
    loginID: "private@example.com", password: "privatePassword")
  #expect(String(reflecting: token) == "SessionToken(<redacted>)")
  #expect(String(reflecting: credentials) == "LoginCredentials(<redacted>)")
  #expect(Mirror(reflecting: token).children.isEmpty)
  #expect(Mirror(reflecting: credentials).children.isEmpty)
}
