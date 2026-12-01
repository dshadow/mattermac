import Foundation
import Testing

@testable import MattermacCore

private actor ReactionHTTP: HTTPTransport {
  private(set) var requests: [URLRequest] = []
  private var status: Int
  private var pauseWrites: Bool
  private var continuation: CheckedContinuation<Void, Never>?

  init(status: Int = 200, pauseWrites: Bool = false) {
    self.status = status
    self.pauseWrites = pauseWrites
  }

  func release() {
    pauseWrites = false
    continuation?.resume()
    continuation = nil
  }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    if pauseWrites { await withCheckedContinuation { continuation = $0 } }
    let data =
      request.url!.path.hasSuffix("/search")
      ? Data(#"[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaa","name":"custom_mark"}]"#.utf8)
      : Data("{}".utf8)
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }
}

private func reactionPost(_ id: String = "post", rootID: String = "") -> MattermostPost {
  MattermostPost(
    id: id, userID: "peer", channelID: "channel", rootID: rootID,
    message: "Synthetic reaction fixture", createAt: 1, updateAt: 1, deleteAt: 0,
    hasReactions: true)
}

@MainActor private final class ReactionFixture {
  let session = ReactionSession()
  var published: [MattermostReaction: Bool] = [:]
  var expired = false

  init(_ http: ReactionHTTP) throws {
    let server = try MattermostServer("https://example.com/subpath")
    let credential = SessionCredential(
      server: server, userID: "me", token: try SessionToken("test"))
    let client = try MattermostAPIClient(
      server: server, transport: http, sleep: { _ in }, log: { _ in })
    session.start(
      client: client, credential: credential,
      publish: { [weak self] reaction, added, channel in
        #expect(channel == "channel")
        self?.published[reaction] = added
      }, expire: { [weak self] in self?.expired = true })
  }
}

@MainActor private func waitForReactionRequest(_ http: ReactionHTTP) async throws {
  for _ in 0..<1_000 {
    if await !http.requests.isEmpty { return }
    try await Task.sleep(for: .milliseconds(1))
  }
  Issue.record("Reaction request did not start")
}

@Test func reactionSummariesCountUniqueUsersAndMarkOwnReaction() {
  let own = MattermostReaction(userID: "me", postID: "post", emojiName: "+1")
  let peer = MattermostReaction(userID: "peer", postID: "post", emojiName: "+1")
  let heart = MattermostReaction(userID: "peer", postID: "post", emojiName: "heart")
  let summary = ReactionSummary.group(Set([own, own, peer, heart]), userID: "me")
  #expect(summary.map(\.name) == ["+1", "heart"])
  #expect(summary.map(\.count) == [2, 1])
  #expect(summary.map(\.isOwn) == [true, false])
  #expect(summary.map(\.userIDs) == [["peer"], ["peer"]])
}

@Test func reactorsDescriptionNamesUsersAndCountsUnloadedOnes() {
  let reactions = Set(
    ["me", "a", "b", "c"].map { MattermostReaction(userID: $0, postID: "post", emojiName: "+1") })
  let summary = ReactionSummary.group(reactions, userID: "me")[0]
  let names = ["a": "Alice", "b": "Bob"]
  #expect(
    summary.reactorsDescription { names[$0] } == "You, Alice, Bob and 1 other reacted with :+1:")
  let single = ReactionSummary.group(
    [MattermostReaction(userID: "a", postID: "post", emojiName: "heart")], userID: "me")[0]
  #expect(single.reactorsDescription { names[$0] } == "Alice reacted with :heart:")
  #expect(single.reactorsDescription { _ in nil } == "1 other reacted with :heart:")
}

@Test func reactorsDescriptionCollapsesBeyondNamedLimit() {
  let ids = (0..<15).map { "u\($0)" }
  let reactions = Set(ids.map { MattermostReaction(userID: $0, postID: "post", emojiName: "tada") })
  let summary = ReactionSummary.group(reactions, userID: nil)[0]
  let text = summary.reactorsDescription { "N\($0)" }
  #expect(text.hasSuffix(" and 5 others reacted with :tada:"))
}

@Test @MainActor func reactionWritesUseOwnUserAndCorrectMethodsWithoutReplay() async throws {
  let http = ReactionHTTP()
  let fixture = try ReactionFixture(http)
  await fixture.session.set("+1", on: reactionPost(), added: true)
  await fixture.session.set("+1", on: reactionPost(), added: false)
  let names = try await fixture.session.customEmoji(matching: "mark")
  #expect(names.map(\.name) == ["custom_mark"])
  let requests = await http.requests
  try #require(requests.count == 3)
  #expect(requests.map(\.httpMethod) == ["POST", "DELETE", "POST"])
  #expect(requests[0].url?.path == "/subpath/api/v4/reactions")
  #expect(requests[1].url?.path == "/subpath/api/v4/users/me/posts/post/reactions/+1")
  #expect(requests[2].url?.path == "/subpath/api/v4/emoji/search")
  let sent = try JSONDecoder().decode(MattermostReaction.self, from: requests[0].httpBody!)
  #expect(sent.userID == "me" && sent.postID == "post" && sent.emojiName == "+1")
  #expect(requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer test" })
  #expect(fixture.published[sent] == false)
  #expect(fixture.session.pending.isEmpty)
  let failing = ReactionHTTP(status: 503)
  let failed = try ReactionFixture(failing)
  await failed.session.set("heart", on: reactionPost(), added: true)
  #expect(await failing.requests.count == 1)
  #expect(failed.published.isEmpty)
  #expect(failed.session.notices["post"] != nil)
}

@Test @MainActor func reactionWritesCoalesceAndIgnoreOldAccountCompletion() async throws {
  let http = ReactionHTTP(pauseWrites: true)
  let fixture = try ReactionFixture(http)
  let work = Task { await fixture.session.set("heart", on: reactionPost(), added: true) }
  try await waitForReactionRequest(http)
  #expect(fixture.published.isEmpty)
  #expect(fixture.session.pending == ["post"])
  await fixture.session.set("smile", on: reactionPost(), added: true)
  #expect(await http.requests.count == 1)
  fixture.session.stop()
  await http.release()
  await work.value
  #expect(fixture.published.isEmpty)
  #expect(fixture.session.notices.isEmpty)
  #expect(fixture.session.pending.isEmpty)
}

@Test @MainActor func socketReactionSupersedesDelayedWriteAcknowledgement() async throws {
  let http = ReactionHTTP(pauseWrites: true)
  let fixture = try ReactionFixture(http)
  let work = Task { await fixture.session.set("heart", on: reactionPost(), added: true) }
  try await waitForReactionRequest(http)
  fixture.session.observe(MattermostReaction(userID: "me", postID: "post", emojiName: "heart"))
  await http.release()
  await work.value
  #expect(fixture.published.isEmpty)
  #expect(fixture.session.pending.isEmpty)
}

@Test @MainActor func reactionAuthFailureExpiresAndForbiddenPreservesState() async throws {
  for status in [401, 403] {
    let fixture = try ReactionFixture(ReactionHTTP(status: status))
    await fixture.session.set("heart", on: reactionPost(), added: true)
    #expect(fixture.expired == (status == 401))
    #expect(fixture.published.isEmpty)
    #expect((fixture.session.notices["post"] != nil) == (status == 403))
  }
}

private actor ThreadReactionHTTP: HTTPTransport {
  private(set) var reactionRequested = false
  var values: [MattermostReaction]
  private var paused: Bool
  private var continuation: CheckedContinuation<Void, Never>?

  init(_ values: [MattermostReaction], paused: Bool = false) {
    self.values = values
    self.paused = paused
  }

  func replace(_ values: [MattermostReaction]) { self.values = values }
  func release() {
    paused = false
    continuation?.resume()
    continuation = nil
  }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    let data: Data
    if request.url!.path.hasSuffix("/thread") {
      data = try JSONSerialization.data(withJSONObject: [
        "order": ["post"],
        "posts": try JSONSerialization.jsonObject(
          with: JSONEncoder().encode(["post": reactionPost()])),
      ])
    } else {
      data = try JSONEncoder().encode(values)
      reactionRequested = true
      if paused { await withCheckedContinuation { continuation = $0 } }
    }
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }
}

@Test @MainActor func threadReactionRecoveryOverlaysLiveEventsAndClearsMissedRemoval() async throws
{
  let reaction = MattermostReaction(userID: "peer", postID: "post", emojiName: "heart")
  let http = ThreadReactionHTTP([reaction], paused: true)
  let server = try MattermostServer("https://example.com")
  let thread = ThreadSession(storage: nil)
  thread.start(
    client: try MattermostAPIClient(server: server, transport: http, log: { _ in }),
    credential: SessionCredential(server: server, userID: "me", token: try SessionToken("test")),
    publish: { _, _ in }, expire: {})
  defer { thread.stop() }
  thread.open(reactionPost())
  for _ in 0..<1_000 {
    if await http.reactionRequested { break }
    try await Task.sleep(for: .milliseconds(1))
  }
  #expect(await http.reactionRequested)
  try thread.observeReaction(reaction, added: false)
  await http.release()
  for _ in 0..<1_000 where thread.isLoading { try await Task.sleep(for: .milliseconds(1)) }
  #expect(thread.notice == nil)
  #expect(thread.reactions.isEmpty)
  thread.refresh()
  for _ in 0..<1_000 where thread.isLoading { try await Task.sleep(for: .milliseconds(1)) }
  #expect(thread.reactions == [reaction])
  await http.replace([])
  thread.refresh()
  for _ in 0..<1_000 where thread.isLoading { try await Task.sleep(for: .milliseconds(1)) }
  #expect(thread.reactions.isEmpty)
}

private actor EmojiListHTTP: HTTPTransport {
  private(set) var requests: [URLRequest] = []

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    let page =
      URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?
      .queryItems?.first { $0.name == "page" }?.value.flatMap(Int.init) ?? 0
    // Page 0 is full, page 1 is partial, so listing stops after two requests.
    let count = page == 0 ? 200 : 3
    let values = (0..<count).map {
      ["id": String(repeating: "a", count: 26), "name": "custom_\(page)_\($0)"]
    }
    return HTTPResponse(
      data: try JSONSerialization.data(withJSONObject: values),
      response: HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }
}

@Test @MainActor func customEmojiCatalogPagesOnceAndCachesUntilStop() async throws {
  let http = EmojiListHTTP()
  let session = ReactionSession()
  let server = try MattermostServer("https://example.com/subpath")
  session.start(
    client: try MattermostAPIClient(server: server, transport: http, log: { _ in }),
    credential: SessionCredential(server: server, userID: "me", token: try SessionToken("test")),
    publish: { _, _, _ in }, expire: {})
  #expect(try await session.allCustomEmoji().count == 203)
  #expect(try await session.allCustomEmoji().count == 203)
  let requests = await http.requests
  #expect(requests.count == 2)
  #expect(requests.allSatisfy { $0.httpMethod == "GET" && $0.url?.path == "/subpath/api/v4/emoji" })
  #expect(requests.first?.url?.query?.contains("per_page=200") == true)
  #expect(requests.first?.url?.query?.contains("sort=name") == true)
  session.stop()
  #expect(try await session.allCustomEmoji().isEmpty)
}
