import Foundation
import Testing

@testable import MattermacCore

private func threadPost(
  _ id: String, root: String = "root", time: Int64 = 10,
  message: String = "Synthetic reply", revision: Int64 = 10
) -> MattermostPost {
  MattermostPost(
    id: id, userID: "peer", channelID: "channel", rootID: root,
    message: message, createAt: time, updateAt: revision, deleteAt: 0, hasReactions: false)
}

private actor ThreadTransport: HTTPTransport {
  var posts: [MattermostPost]
  var requests: [URLRequest] = []
  var paused = false
  init(_ posts: [MattermostPost]) { self.posts = posts }
  func pause(_ value: Bool) { paused = value }
  func replace(_ values: [MattermostPost]) { posts = values }
  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems ?? []
    let before = query.first { $0.name == "fromPost" }?.value
    let time = Int64(query.first { $0.name == "fromCreateAt" }?.value ?? "0")!
    let rootID = request.url!.deletingLastPathComponent().lastPathComponent
    let replies = posts.filter {
      $0.rootID == rootID && (before == nil || ($0.createAt, $0.id) < (time, before!))
    }.sorted { ($0.createAt, $0.id) > ($1.createAt, $1.id) }.prefix(100)
    let values = Array(replies) + posts.filter { $0.id == rootID }
    let indexed = Dictionary(uniqueKeysWithValues: values.map { ($0.id, $0) })
    let data = try JSONSerialization.data(withJSONObject: [
      "order": values.map(\.id),
      "posts": try JSONSerialization.jsonObject(with: JSONEncoder().encode(indexed)),
    ])
    while paused { try await Task.sleep(for: .milliseconds(1)) }
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }
}

@MainActor private func threadFixture(_ transport: ThreadTransport) throws -> ThreadSession {
  let server = try MattermostServer("https://example.com/subpath")
  let credential = SessionCredential(server: server, userID: "me", token: try SessionToken("test"))
  let client = try MattermostAPIClient(server: server, transport: transport, log: { _ in })
  let session = ThreadSession(storage: nil)
  session.start(client: client, credential: credential, publish: { _, _ in }, expire: {})
  return session
}

@MainActor private func waitForThread(_ thread: ThreadSession) async throws {
  for _ in 0..<2_000 {
    if !thread.isLoading { return }
    try await Task.sleep(for: .milliseconds(1))
  }
  Issue.record("Thread request did not finish")
}

@Test @MainActor func threadPagesTraverseThousandSameTimestampRepliesWithBoundedMemory()
  async throws
{
  let root = threadPost("root", root: "", time: 1)
  let replies = (0..<1_000).map { threadPost(String(format: "reply%04d", $0)) }
  let transport = ThreadTransport([root] + replies)
  let thread = try threadFixture(transport)
  thread.open(replies[0])
  await thread.composition.selectChannel("channel", rootID: "root")
  try await waitForThread(thread)
  var seen = Set(thread.replies.map(\.id))
  for _ in 0..<11 where thread.hasOlder {
    thread.loadOlder()
    try await waitForThread(thread)
    #expect(thread.replies.count <= 200)
    seen.formUnion(thread.replies.map(\.id))
    #expect(thread.root?.id == "root")
  }
  #expect(seen.count == 1_000)
  #expect(!thread.hasOlder)
  let request = try #require(await transport.requests.last)
  #expect(request.url?.path == "/subpath/api/v4/posts/root/thread")
  #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer test")
  let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems
  #expect(query?.contains(URLQueryItem(name: "perPage", value: "100")) == true)
  #expect(query?.contains(URLQueryItem(name: "direction", value: "up")) == true)
  thread.stop()
}

@Test @MainActor func threadRefreshPreservesConcurrentEditsAndDeletesAndFencesClosedViews()
  async throws
{
  let root = threadPost("root", root: "")
  let reply = threadPost("reply")
  let removed = threadPost("removed")
  let transport = ThreadTransport([root, reply, removed])
  let thread = try threadFixture(transport)
  await transport.pause(true)
  thread.open(root)
  for _ in 0..<1_000 {
    if await transport.requests.count == 1 { break }
    try await Task.sleep(for: .milliseconds(1))
  }
  let updated = threadPost("reply", message: "edited", revision: 20)
  thread.observe(updated, deleted: false, live: false)
  thread.observe(removed, deleted: true, live: false)
  await transport.pause(false)
  try await waitForThread(thread)
  #expect(thread.replies == [updated])
  // A fresh authoritative page removes missed deletes and recovers missed edits.
  await transport.replace([root])
  thread.refresh()
  try await waitForThread(thread)
  #expect(thread.replies.isEmpty)
  await transport.pause(true)
  thread.refresh()
  thread.close()
  await transport.pause(false)
  try await Task.sleep(for: .milliseconds(10))
  #expect(thread.rootID == nil)
  #expect(thread.replies.isEmpty)
  thread.stop()
}

@Test @MainActor func threadActivityTracksReadersAndClearsAccountState() async throws {
  let root = threadPost("root", root: "")
  let transport = ThreadTransport([root])
  let thread = try threadFixture(transport)
  let reader = UUID()
  thread.observe(threadPost("new"), deleted: false, live: true)
  #expect(thread.unread.contains("root"))
  thread.open(root)
  thread.setReading(true, reader: reader)
  try await waitForThread(thread)
  #expect(thread.unread.isEmpty)
  thread.observe(threadPost("visible"), deleted: false, live: true)
  #expect(thread.unread.isEmpty)
  thread.setReading(false, reader: reader)
  thread.observe(threadPost("background"), deleted: false, live: true)
  #expect(thread.unread.contains("root"))
  thread.observe(threadPost("recovered", root: "other"), deleted: false, live: false)
  #expect(!thread.unread.contains("other"))
  thread.stop()
  #expect(thread.unread.isEmpty)
  #expect(thread.rootID == nil)
}
