import Foundation
import Testing

@testable import MattermacCore

private actor DirectMessageHTTP: HTTPTransport {
  var requests: [URLRequest] = []
  var status = 200
  var delayed = false
  var pending: CheckedContinuation<Void, Never>?
  func configure(status: Int = 200, delayed: Bool = false) {
    self.status = status
    self.delayed = delayed
  }
  func release() {
    delayed = false
    pending?.resume()
    pending = nil
  }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    let status = status
    if delayed { await withCheckedContinuation { pending = $0 } }
    let path = request.url!.path
    let json: String
    if path.hasSuffix("/users/search") {
      json = #"[{"id":"peer","username":"synthetic"},{"id":"me","username":"self"}]"#
    } else if path.hasSuffix("/status/ids") {
      json = #"[{"user_id":"peer","status":"away"}]"#
    } else {
      let type = path.hasSuffix("/group") ? "G" : "D"
      json = """
        {"id":"conversation","team_id":"","name":"me__peer","display_name":"",
        "type":"\(type)","total_msg_count":12,"last_post_at":123}
        """
    }
    return HTTPResponse(
      data: Data(json.utf8),
      response: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }
}

private func directMessageAPI(_ http: DirectMessageHTTP) throws -> MattermostAPIClient {
  try MattermostAPIClient(
    server: MattermostServer("https://example.com/chat"), transport: http,
    sleep: { _ in }, log: { _ in })
}

private func directCredential() throws -> SessionCredential {
  try SessionCredential(
    server: MattermostServer("https://example.com/chat"), userID: "me",
    token: SessionToken("synthetic"))
}

@Test func directoryAndConversationContracts() async throws {
  let http = DirectMessageHTTP()
  let api = try directMessageAPI(http)
  let token = try SessionToken("synthetic")
  #expect(try await api.searchUsers(term: "  synthetic  ", token: token).count == 2)
  #expect(
    try await api.openConversation(userIDs: ["peer", "me", "peer"], token: token).type == "D")
  #expect(
    try await api.openConversation(userIDs: ["peer", "me", "third"], token: token).type == "G")
  #expect(try await api.userStatuses(ids: ["peer"], token: token).first?.status == "away")
  let requests = await http.requests
  #expect(
    requests.map { $0.url!.path } == [
      "/chat/api/v4/users/search", "/chat/api/v4/channels/direct",
      "/chat/api/v4/channels/group", "/chat/api/v4/users/status/ids",
    ])
  #expect(requests.allSatisfy { $0.httpMethod == "POST" && $0.url!.query == nil })
  let search = try JSONSerialization.jsonObject(with: requests[0].httpBody!) as! [String: Any]
  #expect(search["term"] as? String == "synthetic")
  #expect(search["limit"] as? Int == 50)
  #expect(search["allow_inactive"] as? Bool == false)
  #expect(try JSONDecoder().decode([String].self, from: requests[1].httpBody!) == ["me", "peer"])
}

@Test func conversationCreationDoesNotReplayUncertainRequests() async throws {
  let http = DirectMessageHTTP()
  await http.configure(status: 503)
  let api = try directMessageAPI(http)
  await #expect(throws: APIError.self) {
    try await api.openConversation(userIDs: ["me", "peer"], token: SessionToken("synthetic"))
  }
  #expect(await http.requests.count == 1)
  await #expect(throws: APIError.invalidConfiguration) {
    try await api.openConversation(userIDs: ["me"], token: SessionToken("synthetic"))
  }
  #expect(await http.requests.count == 1)
}

@Test @MainActor func directorySearchClearsAndRejectsLateResultsAfterLogout() async throws {
  let http = DirectMessageHTTP()
  let session = DirectMessageSession()
  session.start(
    client: try directMessageAPI(http), credential: try directCredential(),
    publish: { _ in }, expire: {})
  await session.search("synthetic")
  #expect(session.results.map(\.id) == ["peer"])
  await session.search(" ")
  #expect(session.results.isEmpty)
  await http.configure(delayed: true)
  let worker = Task { await session.search("late") }
  for _ in 0..<100 {
    if await http.pending != nil { break }
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(await http.pending != nil)
  session.stop()
  await http.release()
  await worker.value
  #expect(session.results.isEmpty)
  #expect(!session.isSearching)
}

@Test @MainActor func openingConversationFencesLogoutAndHandlesPermissionsAndExpiry() async throws {
  let http = DirectMessageHTTP()
  let session = DirectMessageSession()
  var published = 0
  var expired = false
  session.start(
    client: try directMessageAPI(http), credential: try directCredential(),
    publish: { _ in published += 1 }, expire: { expired = true })
  await http.configure(status: 403)
  #expect(await !session.open(userIDs: ["peer"]))
  #expect(session.message == "Your server does not permit this action.")
  await http.configure(status: 401)
  #expect(await !session.open(userIDs: ["peer"]))
  #expect(expired)
  await http.configure(delayed: true)
  let worker = Task { await session.open(userIDs: ["peer"]) }
  for _ in 0..<100 {
    if await http.pending != nil { break }
    try await Task.sleep(for: .milliseconds(10))
  }
  session.stop()
  await http.release()
  #expect(await !worker.value)
  #expect(published == 0)
  #expect(!session.isOpening)
}

@Test func conversationOrderingAndUnreadCountsSurviveCodableRoundTrip() throws {
  let channels = try JSONDecoder().decode(
    [MattermostChannel].self,
    from: Data(
      """
      [{"id":"old","team_id":"","name":"me__peer","display_name":"","type":"D",
        "last_post_at":100,"total_msg_count":12},
       {"id":"recent","team_id":"","name":"group","display_name":"Group","type":"G",
        "last_post_at":200},
       {"id":"empty","team_id":"","name":"empty","display_name":"","type":"D"}]
      """.utf8))
  let restored = try JSONDecoder().decode(
    [MattermostChannel].self, from: JSONEncoder().encode(channels))
  #expect(NavigationSnapshot.recentConversations(restored).map(\.id) == ["recent", "old", "empty"])
  let badge = NavigationSnapshot.badge(
    channel: channels[0],
    member: NavigationMembership(channelID: "old", msgCount: 8, mentionCount: 2))
  #expect(badge.messages == 4 && badge.mentions == 2 && badge.unread)
}

@Test @MainActor func conversationOpenPublishesOnceAndClearsDirectory() async throws {
  let http = DirectMessageHTTP()
  let session = DirectMessageSession()
  var published: [String] = []
  session.start(
    client: try directMessageAPI(http), credential: try directCredential(),
    publish: { published.append($0.id) }, expire: {})
  await session.search("synthetic")
  await http.configure(delayed: true)
  let worker = Task { await session.open(userIDs: ["peer"]) }
  for _ in 0..<100 {
    if await http.pending != nil { break }
    try await Task.sleep(for: .milliseconds(10))
  }
  #expect(session.isOpening)
  #expect(await !session.open(userIDs: ["third"]))
  await http.release()
  #expect(await worker.value)
  #expect(published == ["conversation"])
  #expect(session.results.isEmpty && !session.isOpening)
  let requests = await http.requests
  #expect(requests.count == 3)
  #expect(requests.last?.httpMethod == "PUT")
  #expect(requests.last?.url?.path == "/chat/api/v4/users/me/preferences")
}

@Test func channelsSortByTitleNaturallyWithStableTies() throws {
  let channels = try JSONDecoder().decode(
    [MattermostChannel].self,
    from: Data(
      """
      [{"id":"c","team_id":"t","name":"town-square","display_name":"Town Square","type":"O"},
       {"id":"b","team_id":"t","name":"dev-10","display_name":"dev 10","type":"P"},
       {"id":"a","team_id":"t","name":"dev-2","display_name":"Dev 2","type":"O"},
       {"id":"e","team_id":"t","name":"same-2","display_name":"Same","type":"O"},
       {"id":"d","team_id":"t","name":"same-1","display_name":"same","type":"O"}]
      """.utf8))
  let sorted = NavigationSnapshot.sortedByTitle(channels, title: \.displayName)
  #expect(sorted.map(\.id) == ["a", "b", "d", "e", "c"])
}
