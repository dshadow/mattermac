import Foundation
import Testing

@testable import MattermacCore

private func searchPost(
  _ id: String, rootID: String = "", message: String = "Synthetic search fixture",
  updateAt: Int64 = 1
) -> MattermostPost {
  MattermostPost(
    id: id, userID: "peer", channelID: "channel", rootID: rootID,
    message: message, createAt: 1, updateAt: updateAt, deleteAt: 0, hasReactions: false)
}

private actor SearchHTTP: HTTPTransport {
  private(set) var requests: [URLRequest] = []
  var status: Int
  let repeats: Bool
  let pause: Bool
  private var continuation: CheckedContinuation<Void, Never>?

  init(status: Int = 200, repeats: Bool = false, pause: Bool = false) {
    self.status = status
    self.repeats = repeats
    self.pause = pause
  }

  func release() {
    continuation?.resume()
    continuation = nil
  }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    if pause, requests.count == 1 { await withCheckedContinuation { continuation = $0 } }
    let path = request.url!.path
    let data: Data
    if path.hasSuffix("/search") {
      let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
      let page = repeats ? 0 : body["page"] as! Int
      let posts = (0..<50).map { searchPost("page\(page)-\($0)") }
      data = try JSONSerialization.data(withJSONObject: [
        "order": posts.map(\.id),
        "posts": Dictionary(
          uniqueKeysWithValues: try posts.map {
            ($0.id, try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)))
          }),
      ])
    } else if path.hasSuffix("/channels/channel") {
      data = Data(
        #"{"id":"channel","team_id":"team","name":"test","display_name":"Test","type":"O"}"#.utf8)
    } else if path.hasSuffix("/channels/channel/posts") {
      data = Data(#"{"order":[],"posts":{}}"#.utf8)
    } else {
      data = try JSONEncoder().encode(searchPost("target", rootID: "root"))
    }
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }
}

@MainActor private final class SearchFixture {
  let session = MessageSearchSession()
  let client: MattermostAPIClient
  var expired = false
  var opened: MattermostChannel?

  init(_ http: SearchHTTP) throws {
    let server = try MattermostServer("https://example.com/subpath")
    client = try MattermostAPIClient(
      server: server, transport: http, retryPolicy: APIRetryPolicy(maximumAttempts: 1),
      log: { _ in })
    let credential = SessionCredential(
      server: server, userID: "me", token: try SessionToken("test"))
    session.start(
      client: client, credential: credential,
      publish: { [weak self] in self?.opened = $0 },
      expire: { [weak self] in self?.expired = true })
  }
}

@Test @MainActor func globalSearchPreservesSyntaxAndReplacesPages() async throws {
  let http = SearchHTTP()
  let f = try SearchFixture(http)
  let terms = #"from:peer in:town-square "exact phrase" after:2026-01-01"#
  await f.session.search(terms, isOrSearch: true)
  #expect(f.session.results.count == 50 && f.session.hasNext)
  await f.session.nextPage()
  #expect(f.session.page == 1 && f.session.results.count == 50)
  #expect(f.session.results.first?.id == "page1-0")
  await f.session.previousPage()
  #expect(f.session.page == 0)
  let requests = await http.requests
  #expect(requests.count == 3)
  #expect(requests[0].httpMethod == "POST")
  #expect(requests[0].url?.path == "/subpath/api/v4/posts/search")
  #expect(requests[0].url?.query == nil)
  #expect(requests[0].value(forHTTPHeaderField: "Authorization") == "Bearer test")
  let body = try JSONSerialization.jsonObject(with: requests[0].httpBody!) as! [String: Any]
  #expect(body["terms"] as? String == terms)
  #expect(body["per_page"] as? Int == 50)
  #expect(body["is_or_search"] as? Bool == true)
  #expect(body["include_deleted_channels"] as? Bool == false)
  #expect(body["time_zone_offset"] as? Int != nil)
}

@Test @MainActor func searchDetectsBackendIgnoringPagination() async throws {
  let f = try SearchFixture(SearchHTTP(repeats: true))
  await f.session.search("synthetic")
  await f.session.nextPage()
  #expect(f.session.page == 0 && !f.session.hasNext)
  #expect(f.session.results.count == 50)
  #expect(f.session.message != nil)
}

@Test @MainActor func teamSearchKeepsScopeAcrossPagination() async throws {
  let http = SearchHTTP()
  let f = try SearchFixture(http)
  await f.session.search("synthetic in:town-square", teamID: "team")
  await f.session.nextPage()
  let requests = await http.requests
  #expect(requests.count == 2)
  #expect(requests.allSatisfy { $0.url?.path == "/subpath/api/v4/teams/team/posts/search" })
}

private let scopedChannel = MattermostChannel(
  id: "channel", teamID: "team", name: "test", displayName: "Test", type: "O")

@Test @MainActor func channelSearchAddsChannelFilterAndTeamRoute() async throws {
  let http = SearchHTTP()
  let f = try SearchFixture(http)
  await f.session.search("synthetic", scope: .channel(scopedChannel))
  await f.session.nextPage()
  #expect(f.session.results.count == 50 && f.session.scope == .channel(scopedChannel))
  let requests = await http.requests
  #expect(requests.allSatisfy { $0.url?.path == "/subpath/api/v4/teams/team/posts/search" })
  let body = try JSONSerialization.jsonObject(with: requests[0].httpBody!) as! [String: Any]
  #expect(body["terms"] as? String == "synthetic in:test")
}

@Test @MainActor func threadSearchKeepsOnlyThreadPosts() async throws {
  let f = try SearchFixture(SearchHTTP())
  await f.session.search("synthetic", scope: .thread(rootID: "page0-3", channel: scopedChannel))
  #expect(f.session.results.map(\.id) == ["page0-3"])
  f.session.clearSearch()
  #expect(f.session.scope == .everywhere(teamID: nil))
}

@Test func searchScopeFiltersByChannelAndThread() {
  let other = MattermostChannel(id: "dm", teamID: "", name: "a__b", displayName: "", type: "D")
  let reply = MattermostPost(
    id: "reply", userID: "peer", channelID: "dm", rootID: "root", message: "", createAt: 1,
    updateAt: 1, deleteAt: 0, hasReactions: false)
  #expect(MessageSearchScope.channel(other).teamID == nil)
  #expect(MessageSearchScope.channel(other).terms(for: "hi") == "hi in:a__b")
  #expect(MessageSearchScope.everywhere(teamID: "t").terms(for: "hi") == "hi")
  #expect(MessageSearchScope.channel(other).contains(reply))
  #expect(!MessageSearchScope.channel(scopedChannel).contains(reply))
  #expect(MessageSearchScope.thread(rootID: "root", channel: other).contains(reply))
  #expect(!MessageSearchScope.thread(rootID: "elsewhere", channel: other).contains(reply))
}

@Test @MainActor func searchOpenRevalidatesPostAndLoadsBoundedContext() async throws {
  let http = SearchHTTP()
  let f = try SearchFixture(http)
  #expect(await f.session.open(searchPost("target")))
  #expect(f.opened?.id == "channel")
  #expect(f.session.focusedPostID == "target")
  #expect(f.session.contextChannelID == "channel")
  #expect(f.session.context.first?.rootID == "root")
  let requests = await http.requests
  #expect(requests.count == 4)
  #expect(requests[0].url?.path == "/subpath/api/v4/posts/target")
  #expect(requests[2].url?.query?.contains("per_page=25") == true)
  #expect(requests[2].url?.query?.contains("skipFetchThreads=true") == true)
  #expect(requests[3].url?.query?.contains("after=target") == true)
  let edited = searchPost("target", rootID: "root", message: "Edited", updateAt: 2)
  f.session.observe(edited, deleted: false)
  #expect(f.session.context.first?.message == "Edited")
  f.session.observe(edited, deleted: true)
  #expect(f.session.context.isEmpty)
  f.session.stop()
  #expect(f.session.focusedPostID == nil && f.session.context.isEmpty)
}

@Test @MainActor func searchErrorsExpireSessionAndKeepOpenFailuresVisible() async throws {
  let unauthorized = try SearchFixture(SearchHTTP(status: 401))
  await unauthorized.session.search("synthetic")
  #expect(unauthorized.expired)
  let forbidden = try SearchFixture(SearchHTTP(status: 403))
  #expect(await !forbidden.session.open(searchPost("target")))
  #expect(forbidden.opened == nil && forbidden.session.context.isEmpty)
  #expect(forbidden.session.message != nil)
  #expect(!forbidden.session.isOpening)
}

@Test @MainActor func searchDismissAndLogoutFenceLateResponses() async throws {
  for stop in [false, true] {
    let http = SearchHTTP(pause: true)
    let f = try SearchFixture(http)
    let task = Task { await f.session.search("synthetic") }
    for _ in 0..<1_000 {
      if await !http.requests.isEmpty { break }
      try await Task.sleep(for: .milliseconds(1))
    }
    if stop { f.session.stop() } else { f.session.clearSearch() }
    await http.release()
    await task.value
    #expect(f.session.results.isEmpty && !f.session.isSearching)
  }
}

@Test @MainActor func searchOpeningKeepsConcurrentDeletionAndRejectsLateLogout() async throws {
  for stop in [false, true] {
    let http = SearchHTTP(pause: true)
    let f = try SearchFixture(http)
    let task = Task { await f.session.open(searchPost("target")) }
    for _ in 0..<1_000 {
      if await !http.requests.isEmpty { break }
      try await Task.sleep(for: .milliseconds(1))
    }
    if stop {
      f.session.stop()
    } else {
      f.session.observe(searchPost("target", updateAt: 2), deleted: true)
    }
    await http.release()
    let opened = await task.value
    #expect(opened == !stop)
    #expect(f.session.context.isEmpty)
    #expect(!f.session.isOpening)
    if stop { #expect(f.opened == nil) }
  }
}

@Test @MainActor func invalidSearchNeverReachesTransport() async throws {
  let http = SearchHTTP()
  let f = try SearchFixture(http)
  for terms in ["   ", String(repeating: "a", count: 4_097)] {
    await #expect(throws: APIError.invalidConfiguration) {
      try await f.client.searchPosts(terms: terms, token: SessionToken("test"))
    }
  }
  #expect(await http.requests.isEmpty)
}
