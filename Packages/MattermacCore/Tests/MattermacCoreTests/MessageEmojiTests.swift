import Foundation
import Testing

@testable import MattermacCore

private actor EmojiTransport: HTTPTransport {
  private(set) var requests: [URLRequest] = []
  private(set) var imageStarted = false
  private let size: Int
  private let suspend: Bool
  private var continuation: CheckedContinuation<Void, Never>?

  init(size: Int = 32, suspend: Bool = false) {
    self.size = size
    self.suspend = suspend
  }

  func release() {
    continuation?.resume()
    continuation = nil
  }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    let data: Data
    let type: String
    if request.url!.path.hasSuffix("/names") {
      let names = try JSONDecoder().decode([String].self, from: request.httpBody!)
      data = try JSONSerialization.data(
        withJSONObject: names.filter { $0 != "missing" }.map {
          ["id": String(repeating: "a", count: 26), "name": $0]
        })
      type = "application/json"
    } else {
      imageStarted = true
      if suspend { await withCheckedContinuation { continuation = $0 } }
      data = Data(repeating: 0, count: size)
      type = "image/png"
    }
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(
        url: request.url!, statusCode: 200,
        httpVersion: nil, headerFields: ["Content-Type": type])!)
  }
}

private func emojiClient(_ transport: EmojiTransport) throws -> MattermostAPIClient {
  try MattermostAPIClient(
    server: MattermostServer("https://example.com/subpath"),
    transport: transport, log: { _ in })
}

@Test @MainActor func customEmojiUsesAuthenticatedBoundedRequestsAndNegativeCache() async throws {
  let http = EmojiTransport()
  let store = MessageEmojiStore()
  let token = try SessionToken("synthetic")
  store.start(client: try emojiClient(http), token: token)
  await store.load(["mark", "missing", "mark"])
  await store.load(["mark", "missing"])
  #expect(store.images.keys.sorted() == ["mark"])
  let requests = await http.requests
  #expect(requests.count == 2)
  #expect(requests[0].httpMethod == "POST")
  #expect(requests[0].url?.path == "/subpath/api/v4/emoji/names")
  #expect(
    try JSONDecoder().decode([String].self, from: requests[0].httpBody!) == ["mark", "missing"])
  #expect(requests[1].httpMethod == "GET")
  #expect(
    requests[1].url?.path == "/subpath/api/v4/emoji/\(String(repeating: "a", count: 26))/image")
  #expect(
    requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic" })
  store.stop()
  #expect(store.images.isEmpty)
}

@Test @MainActor func customEmojiIgnoresOldAccountImageAfterStop() async throws {
  let http = EmojiTransport(suspend: true)
  let store = MessageEmojiStore()
  store.start(client: try emojiClient(http), token: try SessionToken("synthetic"))
  let work = Task { await store.load(["mark"]) }
  for _ in 0..<500 {
    if await http.imageStarted { break }
    try await Task.sleep(for: .milliseconds(2))
  }
  #expect(await http.imageStarted)
  store.stop()
  store.start(client: try emojiClient(EmojiTransport()), token: try SessionToken("different"))
  await http.release()
  await work.value
  #expect(store.images.isEmpty)
  await store.load(["new_mark"])
  #expect(store.images.keys.sorted() == ["new_mark"])
}

@Test @MainActor func canceledRowDoesNotCancelSharedEmojiFill() async throws {
  let http = EmojiTransport(suspend: true)
  let store = MessageEmojiStore()
  store.start(client: try emojiClient(http), token: try SessionToken("synthetic"))
  let row = Task { await store.load(["shared"]) }
  for _ in 0..<500 {
    if await http.imageStarted { break }
    try await Task.sleep(for: .milliseconds(2))
  }
  #expect(await http.imageStarted)
  row.cancel()
  await store.load(["shared"])
  await http.release()
  await row.value
  #expect(store.images["shared"] != nil)
  #expect(await http.requests.count == 2)
  store.stop()
}

@Test @MainActor func customEmojiEvictsWithinMemoryBudgetAndRejectsOversizeData() async throws {
  let store = MessageEmojiStore()
  let http = EmojiTransport(size: 100_000)
  store.start(client: try emojiClient(http), token: try SessionToken("synthetic"))
  for batch in 0..<5 {
    await store.load((0..<16).map { "custom_\(batch)_\($0)" })
  }
  #expect(!store.images.isEmpty)
  #expect(store.images.count <= 256)
  #expect(store.images.values.reduce(0) { $0 + $1.count } <= 4_194_304)
  let oversized = try emojiClient(EmojiTransport(size: 1_048_577))
  await #expect(throws: APIError.decodingFailed) {
    try await oversized.emojiImage(id: String(repeating: "a", count: 26), token: SessionToken("x"))
  }
  await #expect(throws: APIError.invalidConfiguration) {
    try await oversized.emojis(names: ["../bad"], token: SessionToken("x"))
  }
}
