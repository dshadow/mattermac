import AppKit
import Darwin
import SwiftUI
import Synchronization
import Testing

@testable import Mattermac
@testable import MattermacCore

private final class TimelineBenchmarkSocket: WebSocketConnection {
  private let hello = Mutex(false)
  func receive() async throws -> Data {
    let first = hello.withLock { sent in
      defer { sent = true }
      return !sent
    }
    if first { return Data(#"{"event":"hello","seq":0}"#.utf8) }
    try await Task.sleep(for: .seconds(3_600))
    throw CancellationError()
  }
  func send(_ data: Data) async throws {}
  func ping() async throws {}
  func cancel() {}
}

private struct TimelineBenchmarkTransport: WebSocketTransport {
  func connect(_ request: URLRequest) -> any WebSocketConnection { TimelineBenchmarkSocket() }
}

/// Synthetic pages are generated on demand; the fixture never retains a full 10,000-post channel.
private struct TimelineBenchmarkHTTP: HTTPTransport {
  var postDelay: Duration = .zero

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    let url = request.url!
    let data: Data
    if url.path.hasSuffix("/users/me") {
      data = Data(#"{"id":"synthetic","username":"synthetic"}"#.utf8)
    } else if url.path.hasSuffix("/teams") {
      data = Data(#"[{"id":"team","name":"team","display_name":"Synthetic"}]"#.utf8)
    } else if url.path.hasSuffix("/channels") {
      data = Data(
        #"[{"id":"timeline","team_id":"team","name":"timeline","display_name":"Synthetic","type":"O"}]"#
          .utf8)
    } else if url.path.hasSuffix("/posts") {
      try await Task.sleep(for: postDelay)
      let before = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
        .first { $0.name == "before" }?.value
      let end = before.flatMap { Int($0.dropFirst()) } ?? 10_000
      let size = before == nil ? 200 : 100
      let objects = (max(0, end - size)..<end).map { index in
        MattermostPost(
          id: "p\(index)", userID: "synthetic", channelID: "timeline", rootID: "",
          message:
            "Synthetic \(index) **message** @someone [link](https://example.com) `inline`\n```swift\nlet value = \(index)\n```",
          createAt: Int64(index * 1_000), updateAt: 1, deleteAt: 0, hasReactions: false)
      }
      let posts = Dictionary(uniqueKeysWithValues: objects.map { ($0.id, $0) })
      data = try JSONSerialization.data(withJSONObject: [
        "order": objects.map(\.id),
        "posts": JSONSerialization.jsonObject(with: JSONEncoder().encode(posts)),
      ])
    } else if url.path.hasSuffix("/users/ids") {
      data = Data(#"[{"id":"synthetic","username":"synthetic"}]"#.utf8)
    } else {
      data = Data("[]".utf8)
    }
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }
}

private func timelineFootprint() -> UInt64 {
  var info = task_vm_info_data_t()
  var count = mach_msg_type_number_t(
    MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
  let capacity = Int(count)
  let result = withUnsafeMutablePointer(to: &info) { pointer in
    pointer.withMemoryRebound(to: integer_t.self, capacity: capacity) {
      task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
    }
  }
  return result == KERN_SUCCESS ? info.phys_footprint : 0
}

@MainActor private func timelineWait(_ condition: () -> Bool) async throws {
  for _ in 0..<500 {
    if condition() { return }
    try await Task.sleep(for: .milliseconds(10))
  }
  throw WebSocketFailure.timedOut
}

@MainActor private func scrollView(in view: NSView) -> NSScrollView? {
  if let scroll = view as? NSScrollView { return scroll }
  // The full workspace also contains sidebar and composer scroll views.
  return view.subviews.compactMap { scrollView(in: $0) }.max {
    ($0.documentView?.bounds.height ?? 0) < ($1.documentView?.bounds.height ?? 0)
  }
}

@Test(arguments: [0, 250])
@MainActor func startupTimelineScrollsAfterMessagesArrive(postDelayMilliseconds: Int) async throws {
  let session = RealtimeSession(
    transport: TimelineBenchmarkTransport(),
    makeClient: {
      try MattermostAPIClient(
        server: $0,
        transport: TimelineBenchmarkHTTP(postDelay: .milliseconds(postDelayMilliseconds)),
        log: { _ in })
    })
  let credential = SessionCredential(
    server: try MattermostServer("https://example.com"), userID: "synthetic",
    token: try SessionToken("synthetic"))
  try await assertStartupTimeline(session, credential: credential)
}

@Test @MainActor func startupTimelineScrollsAfterStaleCacheExpands() async throws {
  let session = RealtimeSession(
    transport: TimelineBenchmarkTransport(),
    makeClient: {
      try MattermostAPIClient(
        server: $0, transport: TimelineBenchmarkHTTP(postDelay: .milliseconds(250)), log: { _ in })
    })
  let credential = SessionCredential(
    server: try MattermostServer("https://example.com"), userID: "synthetic",
    token: try SessionToken("synthetic"))
  let snapshot = CacheSnapshot(
    channels: [
      MattermostChannel(
        id: "timeline", teamID: "team", name: "timeline", displayName: "Synthetic", type: "O")
    ], selectedChannelID: "timeline",
    posts: [
      MattermostPost(
        id: "p9800", userID: "synthetic", channelID: "timeline", rootID: "",
        message: "Cached message", createAt: 9_800_000, updateAt: 1,
        deleteAt: 0, hasReactions: false)
    ], reactions: [])
  try await assertStartupTimeline(session, credential: credential, cachedSnapshot: snapshot)
}

@MainActor private func assertStartupTimeline(
  _ session: RealtimeSession, credential: SessionCredential, cachedSnapshot: CacheSnapshot? = nil
) async throws {
  if let cachedSnapshot {
    session.start(credential: credential, unauthorized: {})
    session.synchronization.restore(cachedSnapshot)
  }
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  let host = NSHostingView(
    rootView: Group {
      if cachedSnapshot != nil {
        RealtimeView(realtime: session)
      } else {
        WorkspaceView(realtime: session, user: nil, serverAddress: credential.serverAddress)
      }
    })
  window.contentView = host
  window.makeKeyAndOrderFront(nil)
  defer {
    session.stop()
    window.close()
  }
  // Exercise the real startup split view, including team and channel selection/layout.
  window.contentView?.layoutSubtreeIfNeeded()
  session.start(credential: credential, unauthorized: {})
  try await timelineWait { session.state == .connected }
  try await Task.sleep(for: .milliseconds(300))
  try? await timelineWait {
    host.layoutSubtreeIfNeeded()
    guard let scroll = scrollView(in: host), let document = scroll.documentView else {
      return false
    }
    return document.bounds.height > scroll.contentView.bounds.height
      && document.bounds.maxY - scroll.documentVisibleRect.maxY < 5
  }
  let scroll = try #require(scrollView(in: host))
  let document = try #require(scroll.documentView)
  #expect(document.bounds.height > scroll.contentView.bounds.height)
  #expect(
    document.bounds.maxY - scroll.documentVisibleRect.maxY < 5,
    "document=\(document.bounds), visible=\(scroll.documentVisibleRect)")
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MATTERMAC_LOCAL_TIMELINE"] == "1"))
@MainActor func localComposeCachedStartupTimeline() async throws {
  let environment = ProcessInfo.processInfo.environment
  let login = try #require(environment["MATTERMOST_TEST_USERNAME"])
  let password = try #require(environment["MATTERMOST_TEST_PASSWORD"])
  let server = try MattermostServer("http://127.0.0.1:8065", allowInsecureLocalhost: true)
  let api = try MattermostAPIClient(server: server, log: { _ in })
  let loginSession = try await api.login(
    LoginCredentials(
      loginID: login, password: password,
      mfaCode: environment["MATTERMOST_TEST_MFA_CODE"] ?? ""))
  let credential = SessionCredential(
    server: server, userID: loginSession.user.id, token: loginSession.token)
  let directory = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().appendingPathComponent("tmp/timeline-local-tests/\(UUID())")
  let storage = AccountPersistence(root: directory)
  let account = SessionAccount(serverAddress: credential.serverAddress, userID: credential.userID)
  let seed = RealtimeSession(allowInsecureLocalhost: true)
  func cleanup() async {
    seed.stop()
    try? await storage.clear(for: account)
    try? await api.logout(token: loginSession.token)
  }
  do {
    try await storage.reconcile(for: account)
    seed.start(credential: credential, unauthorized: {})
    try await timelineWait { seed.state == .connected }
    var selected = seed.synchronization.selectedChannelID
    var largest = 0
    for channel in seed.synchronization.channels {
      let page = try await api.channelPosts(channelID: channel.id, token: loginSession.token)
      let size = page.posts.values.reduce(0) { $0 + $1.message.count }
      if size > largest {
        selected = channel.id
        largest = size
      }
    }
    if let selected {
      seed.selectChannel(selected)
      try await timelineWait { seed.state == .connected }
    }
    print("LOCAL_TIMELINE posts=\(seed.synchronization.posts.count) characters=\(largest)")
    let channelID = try #require(seed.synchronization.selectedChannelID)
    let cache = try #require(storage.cache)
    try await cache.replaceChannels(seed.synchronization.channels)
    try await cache.saveIdentity(loginSession.user, teams: api.teams(token: loginSession.token))
    try await cache.selectChannel(channelID)
    // Startup first shows stale cached content, then replaces it with the current server window.
    try await cache.importPosts(Array(seed.synchronization.posts.prefix(1)), channelID: channelID)
    seed.stop()
    let restored = RealtimeSession(storage: storage, allowInsecureLocalhost: true)
    try await assertStartupTimeline(restored, credential: credential)
  } catch {
    await cleanup()
    throw error
  }
  await cleanup()
}

/// Opt-in real SwiftUI layout/scroll probe in the hosted app; not a 60 FPS or Instruments claim.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MATTERMAC_TIMELINE_BENCHMARK"] == "1"))
@MainActor func hostedTimelineBenchmark() async throws {
  let session = RealtimeSession(
    transport: TimelineBenchmarkTransport(),
    makeClient: {
      try MattermostAPIClient(server: $0, transport: TimelineBenchmarkHTTP(), log: { _ in })
    })
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 900, height: 600),
    styleMask: [.titled, .resizable], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  let host = NSHostingView(rootView: RealtimeView(realtime: session))
  window.contentView = host
  window.orderFront(nil)
  defer {
    session.stop()
    window.close()
  }
  let credential = SessionCredential(
    server: try MattermostServer("https://example.com"), userID: "synthetic",
    token: try SessionToken("synthetic"))
  let initial = timelineFootprint()
  var footprints: [UInt64] = []
  var timings: [Double] = []
  for _ in 0..<3 {
    session.start(credential: credential, unauthorized: {})
    try await timelineWait { session.state == .connected }
    try await Task.sleep(for: .milliseconds(100))
    let scroll = try #require(scrollView(in: host))
    for _ in 0..<98 {
      let started = ContinuousClock.now
      session.loadOlderMessages()
      try await timelineWait { !session.isLoadingHistory }
      #expect(session.historyMessage == nil)
      #expect(session.synchronization.posts.count <= 400)
      host.layoutSubtreeIfNeeded()
      scroll.contentView.scroll(to: NSPoint(x: 0, y: 0))
      scroll.reflectScrolledClipView(scroll.contentView)
      host.layoutSubtreeIfNeeded()
      let duration = started.duration(to: .now).components
      timings.append(Double(duration.seconds) * 1_000 + Double(duration.attoseconds) / 1e15)
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(session.synchronization.posts.first?.id == "p0")
    footprints.append(timelineFootprint())
    session.stop()
  }
  let sorted = timings.sorted()
  print(
    "TIMELINE_BENCHMARK posts=10000 cycles=3 page_layout_ms median=\(sorted[sorted.count / 2]) worst=\(sorted.last ?? 0)"
  )
  print("TIMELINE_BENCHMARK footprint_bytes initial=\(initial) cycles=\(footprints)")
}
