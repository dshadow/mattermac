import Foundation
import Testing

@testable import MattermacCore

private func pinnedPost(
  _ id: String, channelID: String = "channel", createAt: Int64 = 1, updateAt: Int64 = 1,
  pinned: Bool? = true, deleteAt: Int64 = 0
) -> MattermostPost {
  var post = MattermostPost(
    id: id, userID: "peer", channelID: channelID, rootID: "",
    message: "Synthetic pinned fixture", createAt: createAt, updateAt: updateAt,
    deleteAt: deleteAt, hasReactions: false)
  post.isPinned = pinned
  return post
}

private actor PinnedHTTP: HTTPTransport {
  private(set) var requests: [URLRequest] = []
  let status: Int
  let posts: [MattermostPost]

  init(status: Int = 200, posts: [MattermostPost]) {
    self.status = status
    self.posts = posts
  }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    let data = try JSONSerialization.data(withJSONObject: [
      "order": posts.map(\.id),
      "posts": Dictionary(
        uniqueKeysWithValues: try posts.map {
          ($0.id, try JSONSerialization.jsonObject(with: JSONEncoder().encode($0)))
        }),
    ])
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }
}

@MainActor private final class PinnedFixture {
  let session = PinnedMessagesSession()
  var expired = false

  init(_ http: PinnedHTTP) throws {
    let server = try MattermostServer("https://example.com")
    let client = try MattermostAPIClient(
      server: server, transport: http, retryPolicy: APIRetryPolicy(maximumAttempts: 1),
      log: { _ in })
    let credential = SessionCredential(
      server: server, userID: "me", token: try SessionToken("test"))
    session.start(
      client: client, credential: credential, expire: { [weak self] in self?.expired = true })
  }
}

@Test func postDecodesPinnedFlag() throws {
  let json = #"""
    {"id":"p","user_id":"u","channel_id":"c","root_id":"","message":"m",
    "create_at":1,"update_at":1,"delete_at":0,"is_pinned":true}
    """#
  let post = try JSONDecoder().decode(MattermostPost.self, from: Data(json.utf8))
  #expect(post.isPinned == true)
}

@Test @MainActor func pinnedMessagesLoadNewestFirstWithCount() async throws {
  let http = PinnedHTTP(posts: [
    pinnedPost("old", createAt: 1), pinnedPost("new", createAt: 5),
    pinnedPost("other", channelID: "elsewhere"),
  ])
  let f = try PinnedFixture(http)
  #expect(f.session.count(for: "channel") == nil)
  await f.session.load(channelID: "channel")
  #expect(f.session.posts.map(\.id) == ["new", "old"])
  #expect(f.session.count(for: "channel") == 2)
  #expect(f.session.count(for: "elsewhere") == nil)
  let requests = await http.requests
  #expect(requests.first?.url?.path == "/api/v4/channels/channel/pinned")
}

@Test @MainActor func pinnedMessagesFollowLivePinUnpinAndDelete() async throws {
  let f = try PinnedFixture(PinnedHTTP(posts: [pinnedPost("a", createAt: 1)]))
  await f.session.load(channelID: "channel")
  f.session.observe(pinnedPost("b", createAt: 2, updateAt: 2), deleted: false)
  #expect(f.session.posts.map(\.id) == ["b", "a"])
  f.session.observe(pinnedPost("a", updateAt: 3, pinned: false), deleted: false)
  #expect(f.session.posts.map(\.id) == ["b"])
  f.session.observe(pinnedPost("b", createAt: 2, updateAt: 4), deleted: true)
  #expect(f.session.count(for: "channel") == 0)
  f.session.observe(pinnedPost("c", channelID: "elsewhere"), deleted: false)
  #expect(f.session.posts.isEmpty)
}

@Test @MainActor func switchingChannelsHidesPanelAndDropsList() async throws {
  let f = try PinnedFixture(PinnedHTTP(posts: [pinnedPost("a")]))
  await f.session.load(channelID: "channel")
  f.session.show()
  #expect(f.session.isPresented)
  await f.session.load(channelID: "elsewhere")
  #expect(!f.session.isPresented)
  #expect(f.session.channelID == "elsewhere")
  #expect(f.session.posts.isEmpty)
}

@Test @MainActor func pinnedMessagesUnauthorizedExpiresSession() async throws {
  let f = try PinnedFixture(PinnedHTTP(status: 401, posts: []))
  await f.session.load(channelID: "channel")
  #expect(f.expired)
  #expect(f.session.count(for: "channel") == nil)
}
