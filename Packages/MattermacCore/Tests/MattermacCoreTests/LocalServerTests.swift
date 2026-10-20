import CryptoKit
import Foundation
import Testing

@testable import MattermacCore

@MainActor private final class LocalServerCredentialStore: SessionCredentialStore {
  var credential: SessionCredential?
  func load() throws -> SessionCredential? { credential }
  func save(_ credential: SessionCredential) throws { self.credential = credential }
  func delete() throws { credential = nil }
}

private enum LocalServerTestError: Error {
  case missingCredentials, invalidSecret, acceptanceFailed
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MATTERMAC_LOCAL_SEARCH"] == "1"))
@MainActor func localComposeSearch() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let login = env["MATTERMOST_TEST_USERNAME"] ?? env["MATTERMOST_TEST_EMAIL"],
    let password = env["MATTERMOST_TEST_PASSWORD"]
  else { throw LocalServerTestError.missingCredentials }
  let code =
    try env["MATTERMOST_TEST_TOTP_SECRET"].map(localTestCode)
    ?? env["MATTERMOST_TEST_MFA_CODE"] ?? ""
  let server = try MattermostServer("http://127.0.0.1:8065", allowInsecureLocalhost: true)
  let api = try MattermostAPIClient(server: server)
  let loginSession = try await api.login(
    LoginCredentials(loginID: login, password: password, mfaCode: code))
  let token = loginSession.token
  var channelID: String?
  var posts: [MattermostPost] = []
  let realtime = RealtimeSession(allowInsecureLocalhost: true)
  func cleanup() async {
    realtime.stop()
    for post in posts.reversed() { try? await api.deletePost(id: post.id, token: token) }
    if let channelID, let url = try? server.url(path: ["channels", channelID]) {
      var request = URLRequest(url: url)
      request.httpMethod = "DELETE"
      request.setValue("Bearer " + token.value, forHTTPHeaderField: "Authorization")
      _ = try? await URLSessionHTTPTransport().send(request)
    }
    try? await api.logout(token: token)
  }
  do {
    let team = try #require(try await api.teams(token: token).first)
    let suffix = UUID().uuidString.lowercased()
    let channelName = "mattermac-phase16-" + suffix
    var request = URLRequest(url: try server.url(path: ["channels"]))
    request.httpMethod = "POST"
    request.setValue("Bearer " + token.value, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "team_id": team.id, "name": channelName,
      "display_name": "Mattermac synthetic search acceptance", "type": "P",
    ])
    let response = try await URLSessionHTTPTransport().send(request)
    try #require(response.response.statusCode == 201)
    let channel = try JSONDecoder().decode(MattermostChannel.self, from: response.data)
    channelID = channel.id
    let term = "searchfixture" + suffix.replacingOccurrences(of: "-", with: "")
    for _ in 0..<3 {
      posts.append(
        try await api.createPost(
          CreatePost(channelID: channel.id, message: term + " synthetic context"), token: token))
    }
    let credential = SessionCredential(server: server, userID: loginSession.user.id, token: token)
    let initialSearch = try await api.searchPosts(terms: term, token: token)
    #expect(initialSearch.posts.count == 3)
    let filteredSearch = try await api.searchPosts(
      terms: "\(term) in:\(channelName)", teamID: team.id, token: token)
    #expect(filteredSearch.posts.count == 3)
    realtime.start(credential: credential, unauthorized: { Issue.record("Search session expired") })
    try await waitForLocalConnection(realtime)
    // Exercise unchanged server syntax and global search, with SQL indexing allowed to settle.
    for _ in 0..<30 {
      await realtime.search.search(term)
      if realtime.search.results.count == 3 { break }
      try await Task.sleep(for: .milliseconds(200))
    }
    try #require(
      Set(realtime.search.results.map(\.id)) == Set(posts.map(\.id)),
      "Search notice: \(realtime.search.message ?? "none")")
    #expect(!realtime.search.hasNext)
    let target = try #require(posts.first)
    try #require(await realtime.search.open(target))
    #expect(realtime.synchronization.selectedChannelID == channel.id)
    #expect(realtime.search.focusedPostID == target.id)
    #expect(Set(posts.map(\.id)).isSubset(of: Set(realtime.search.context.map(\.id))))
    #expect(realtime.readReceipt == nil)
    realtime.search.closeContext()
    await cleanup()
  } catch {
    await cleanup()
    throw error
  }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MATTERMAC_LOCAL_ATTACHMENTS"] == "1"))
@MainActor func localComposeAttachments() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let login = env["MATTERMOST_TEST_USERNAME"] ?? env["MATTERMOST_TEST_EMAIL"],
    let password = env["MATTERMOST_TEST_PASSWORD"]
  else { throw LocalServerTestError.missingCredentials }
  let code =
    try env["MATTERMOST_TEST_TOTP_SECRET"].map(localTestCode)
    ?? env["MATTERMOST_TEST_MFA_CODE"] ?? ""
  let server = try MattermostServer("http://127.0.0.1:8065", allowInsecureLocalhost: true)
  let api = try MattermostAPIClient(server: server)
  let loginSession = try await api.login(
    LoginCredentials(loginID: login, password: password, mfaCode: code))
  let credential = SessionCredential(
    server: server, userID: loginSession.user.id, token: loginSession.token)
  var directory = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { directory.deleteLastPathComponent() }
  directory.appendPathComponent("tmp/attachment-local-tests/" + UUID().uuidString)
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let account = SessionAccount(serverAddress: credential.serverAddress, userID: credential.userID)
  let storage = AccountPersistence(root: directory)
  try await storage.reconcile(for: account)
  let first = RealtimeSession(storage: storage, allowInsecureLocalhost: true)
  let second = RealtimeSession(allowInsecureLocalhost: true)
  var channelID: String?
  var postIDs: [String] = []
  func request(_ method: String, _ path: [String], body: Data? = nil) async throws -> HTTPResponse {
    var request = URLRequest(url: try server.url(path: path))
    request.httpMethod = method
    request.httpBody = body
    request.setValue("Bearer " + loginSession.token.value, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    return try await URLSessionHTTPTransport().send(request)
  }
  func cleanup() async {
    first.stop()
    second.stop()
    for id in postIDs.reversed() { try? await api.deletePost(id: id, token: loginSession.token) }
    if let channelID { _ = try? await request("DELETE", ["channels", channelID]) }
    try? await storage.clear(for: account)
    try? await api.logout(token: loginSession.token)
    try? FileManager.default.removeItem(at: directory)
  }
  func wait(_ condition: () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw LocalServerTestError.acceptanceFailed
  }
  do {
    let team = try #require(try await api.teams(token: loginSession.token).first)
    let response = try await request(
      "POST", ["channels"],
      body: JSONSerialization.data(withJSONObject: [
        "team_id": team.id, "name": "mattermac-phase14-" + UUID().uuidString.lowercased(),
        "display_name": "Mattermac synthetic attachment acceptance", "type": "P",
      ]))
    try #require(response.response.statusCode == 201)
    let channel = try JSONDecoder().decode(MattermostChannel.self, from: response.data)
    channelID = channel.id
    for session in [first, second] {
      session.start(
        credential: credential, unauthorized: { Issue.record("Attachment session expired") })
      try await waitForLocalConnection(session)
      session.selectChannel(channel.id)
      try await waitForLocalConnection(session)
    }
    await first.composition.selectChannel(channel.id)
    let source = directory.appendingPathComponent("synthetic.txt")
    let bytes = Data("Synthetic Phase 14 attachment\n".utf8)
    try bytes.write(to: source)
    first.composition.upload([source])
    try await wait { !first.composition.isUploading }
    #expect(first.composition.uploadNotice == nil)
    try #require(first.composition.fileIDs.count == 1)
    let fileID = first.composition.fileIDs[0]
    await first.composition.send()
    let root = try #require(first.composition.lastSentPost)
    postIDs.append(root.id)
    #expect(root.message.isEmpty)
    try await wait {
      second.synchronization.posts.contains { $0.id == root.id && $0.fileIDs == [fileID] }
    }
    let files = first.composition.attachments
    let info = try await files.info(fileID)
    #expect(info.size == bytes.count && info.name == "synthetic.txt")
    #expect(AttachmentValidation.canOpen(info))
    let exported = directory.appendingPathComponent("exported.txt")
    try await files.export(info, to: exported)
    #expect(try Data(contentsOf: exported) == bytes)
    // A real server-generated thumbnail/preview from a native clipboard PNG.
    first.composition.pasteImage(try syntheticAttachmentPNG())
    try await wait {
      first.composition.fileIDs.count == 1 && !first.composition.isUploading
    }
    let imageID = first.composition.fileIDs[0]
    first.composition.updateText("Synthetic Phase 14 image")
    await first.composition.send()
    postIDs.append(try #require(first.composition.lastSentPost).id)
    let image = try await files.info(imageID)
    #expect(image.isImage)
    var thumbnail: Data?
    for _ in 0..<20 {
      thumbnail = try? await files.image(image)
      if thumbnail != nil { break }
      try await Task.sleep(for: .milliseconds(250))
    }
    #expect(thumbnail != nil)
    #expect(try await files.image(image, preview: true).isEmpty == false)
    first.thread.open(root)
    try await wait { !first.thread.isLoading }
    await first.thread.composition.selectChannel(channel.id, rootID: root.id)
    first.thread.composition.upload([source])
    try await wait { first.thread.composition.uploadProgress == nil }
    try #require(first.thread.composition.fileIDs.count == 1)
    await first.thread.composition.send()
    let reply = try #require(first.thread.composition.lastSentPost)
    postIDs.append(reply.id)
    #expect(reply.rootID == root.id && reply.fileIDs?.count == 1)
    let recovered = try await api.threadPosts(rootID: root.id, token: loginSession.token)
    #expect(recovered.posts[reply.id]?.fileIDs == reply.fileIDs)
  } catch {
    await cleanup()
    throw error
  }
  await cleanup()
}

/// Uses synthetic peers supplied by the loopback-only fixture script.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MATTERMAC_LOCAL_DIRECT_MESSAGES"] == "1"))
@MainActor func localComposeDirectMessages() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let login = env["MATTERMOST_TEST_USERNAME"] ?? env["MATTERMOST_TEST_EMAIL"],
    let password = env["MATTERMOST_TEST_PASSWORD"]
  else { throw LocalServerTestError.missingCredentials }
  let code =
    try env["MATTERMOST_TEST_TOTP_SECRET"].map(localTestCode)
    ?? env["MATTERMOST_TEST_MFA_CODE"] ?? ""
  let server = try MattermostServer("http://127.0.0.1:8065", allowInsecureLocalhost: true)
  let api = try MattermostAPIClient(server: server)
  let owner = try await api.login(
    LoginCredentials(loginID: login, password: password, mfaCode: code))
  let credential = SessionCredential(server: server, userID: owner.user.id, token: owner.token)
  var directory = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { directory.deleteLastPathComponent() }
  directory.appendPathComponent("tmp/direct-message-local-tests/\(UUID().uuidString)")
  let storage = AccountPersistence(root: directory)
  let account = SessionAccount(serverAddress: credential.serverAddress, userID: credential.userID)
  try await storage.reconcile(for: account)
  var peerSessions: [LoginSession] = []
  var createdPosts: [(id: String, token: SessionToken)] = []
  let first = RealtimeSession(storage: storage, allowInsecureLocalhost: true)
  let second = RealtimeSession(allowInsecureLocalhost: true)
  var ownerNotifications: [ConversationNotification] = []
  var peerNotifications: [ConversationNotification] = []
  first.notifications.deliver = { ownerNotifications.append($0) }
  second.notifications.deliver = { peerNotifications.append($0) }
  func cleanup() async {
    first.stop()
    second.stop()
    for post in createdPosts.reversed() {
      do { try await api.deletePost(id: post.id, token: post.token) } catch {
        Issue.record("Could not delete a synthetic acceptance post")
      }
    }
    for session in peerSessions { try? await api.logout(token: session.token) }
    try? await storage.clear(for: account)
    try? await api.logout(token: owner.token)
  }
  func wait(sourceLocation: SourceLocation = #_sourceLocation, _ condition: () -> Bool) async throws
  {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    Issue.record("Timed out waiting for DM acceptance state", sourceLocation: sourceLocation)
    throw LocalServerTestError.acceptanceFailed
  }
  do {
    for index in 1...2 {
      guard let username = env["MATTERMAC_DM_PEER\(index)"],
        let password = env["MATTERMAC_DM_PEER_PASSWORD"]
      else { throw LocalServerTestError.missingCredentials }
      peerSessions.append(
        try await api.login(LoginCredentials(loginID: username, password: password)))
    }
    let peers = peerSessions.map(\.user)
    let peer = peers[0]
    let peerSession = peerSessions[0]
    #expect(
      try await api.searchUsers(term: peer.username, token: owner.token).contains {
        $0.id == peer.id
      })
    let direct = try await api.openConversation(
      userIDs: [owner.user.id, peer.id], token: owner.token)
    let reopened = try await api.openConversation(
      userIDs: [peer.id, owner.user.id], token: owner.token)
    #expect(direct.id == reopened.id)
    #expect(try await api.allChannels(token: peerSession.token).contains { $0.id == direct.id })
    first.start(credential: credential, unauthorized: { Issue.record("Owner session expired") })
    second.start(
      credential: SessionCredential(server: server, userID: peer.id, token: peerSession.token),
      unauthorized: { Issue.record("Peer session expired") })
    try await wait { first.state == .connected && second.state == .connected }
    first.selectChannel(direct.id)
    second.selectChannel(direct.id)
    try await wait { first.state == .connected && second.state == .connected }
    await first.composition.selectChannel(direct.id)
    first.composition.updateText("Synthetic Phase 10 direct message")
    await first.composition.send()
    try await wait {
      second.synchronization.posts.contains { $0.message == "Synthetic Phase 10 direct message" }
    }
    let sent = try #require(
      second.synchronization.posts.first { $0.message == "Synthetic Phase 10 direct message" })
    createdPosts.append((sent.id, owner.token))
    try await wait { peerNotifications.contains { $0.id == sent.id } }
    #expect(!ownerNotifications.contains { $0.id == sent.id })
    let reply = try await api.createPost(
      CreatePost(channelID: direct.id, message: "Synthetic peer response"), token: peerSession.token
    )
    createdPosts.append((reply.id, peerSession.token))
    try await wait { first.synchronization.posts.contains { $0.id == reply.id } }
    #expect(
      try await api.channelPosts(channelID: direct.id, token: owner.token).posts[reply.id] != nil)
    try await wait { (first.navigation.badges[direct.id]?.messages ?? 0) > 0 }
    // Phase 11: fetching/displaying snapshots alone did not acknowledge the DM.
    let visible = try #require(first.readReceipt)
    await first.acknowledgeRead(visible)
    try await wait { first.navigation.badges[direct.id]?.messages == 0 }
    #expect(try await api.channelMember(channelID: direct.id, token: owner.token).mentionCount == 0)
    let mention = try await api.createPost(
      CreatePost(channelID: direct.id, message: "Synthetic Phase 11 @\(owner.user.username)"),
      token: peerSession.token)
    createdPosts.append((mention.id, peerSession.token))
    try await wait { (first.navigation.badges[direct.id]?.mentions ?? 0) > 0 }
    // A separate REST caller models reading in the web/official client; its event reconciles us.
    try await api.viewChannel(channelID: direct.id, token: owner.token)
    try await wait {
      first.navigation.badges[direct.id]?.messages == 0
        && first.navigation.badges[direct.id]?.mentions == 0
    }
    var mute = URLRequest(
      url: try server.url(path: ["channels", direct.id, "members", "me"])
        .appendingPathComponent("notify_props"))
    mute.httpMethod = "PUT"
    mute.httpShouldHandleCookies = false
    mute.setValue("Bearer " + owner.token.value, forHTTPHeaderField: "Authorization")
    mute.setValue("application/json", forHTTPHeaderField: "Content-Type")
    mute.httpBody = Data(#"{"mark_unread":"mention"}"#.utf8)
    let muted = try await URLSessionHTTPTransport().send(mute)
    #expect(muted.response.statusCode == 200)
    try await wait { first.navigation.badges[direct.id]?.muted == true }
    first.suspend()
    let mutedPost = try await api.createPost(
      CreatePost(channelID: direct.id, message: "Synthetic Phase 11 muted activity"),
      token: peerSession.token)
    createdPosts.append((mutedPost.id, peerSession.token))
    first.resume()
    try await wait {
      first.state == .connected && (first.navigation.badges[direct.id]?.messages ?? 0) > 0
    }
    // Mattermost may count every DM as a mention; muting must retain those server mentions.
    let recoveredBadge = try #require(first.navigation.badges[direct.id])
    #expect(recoveredBadge.unread == (recoveredBadge.mentions > 0))
    #expect(first.navigation.badges[direct.id]?.muted == true)
    #expect(try await api.userStatuses(ids: [peer.id], token: owner.token).count == 1)
    let group = try await api.openConversation(
      userIDs: [owner.user.id] + peers.map(\.id), token: owner.token)
    first.retry()
    second.retry()
    try await wait {
      first.state == .connected && second.state == .connected
        && first.synchronization.channels.contains { $0.id == group.id }
        && second.synchronization.channels.contains { $0.id == group.id }
    }
    first.selectChannel(group.id)
    second.selectChannel(group.id)
    try await wait { first.state == .connected && second.state == .connected }
    let groupPost = try await api.createPost(
      CreatePost(channelID: group.id, message: "Synthetic Phase 10 group message"),
      token: owner.token)
    createdPosts.append((groupPost.id, owner.token))
    try await wait { second.synchronization.posts.contains { $0.id == groupPost.id } }
    second.suspend()
    let missed = try await api.createPost(
      CreatePost(channelID: group.id, message: "Synthetic disconnected group message"),
      token: owner.token)
    createdPosts.append((missed.id, owner.token))
    second.resume()
    try await wait {
      second.state == .connected && second.synchronization.posts.contains { $0.id == missed.id }
    }
    #expect(!peerNotifications.contains { $0.id == missed.id })
    let afterReconnect = try await api.createPost(
      CreatePost(
        channelID: group.id, message: "Synthetic Phase 15 @\(peer.username)",
        rootID: groupPost.id), token: owner.token)
    createdPosts.append((afterReconnect.id, owner.token))
    try await wait { peerNotifications.contains { $0.id == afterReconnect.id } }
    #expect(peerNotifications.first { $0.id == afterReconnect.id }?.mentioned == true)
    #expect(peerNotifications.filter { $0.id == afterReconnect.id }.count == 1)
    try await wait {
      let conversations = NavigationSnapshot.recentConversations(
        first.synchronization.channels.filter {
          $0.id == direct.id || $0.id == group.id
        })
      return conversations.first?.id == group.id
        && (conversations.first?.lastPostAt ?? 0) >= groupPost.createAt
    }
    await cleanup()
  } catch {
    await cleanup()
    throw error
  }
}

/// Opt-in acceptance against the repository's Compose server. No credentials go into test output.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MATTERMAC_LOCAL_INTEGRATION"] == "1"))
@MainActor func localComposeAuthenticationAndRealtime() async throws {
  let environment = ProcessInfo.processInfo.environment
  guard let login = environment["MATTERMOST_TEST_USERNAME"] ?? environment["MATTERMOST_TEST_EMAIL"],
    let password = environment["MATTERMOST_TEST_PASSWORD"], !login.isEmpty, !password.isEmpty
  else { throw LocalServerTestError.missingCredentials }
  let code: String
  if let secret = environment["MATTERMOST_TEST_TOTP_SECRET"], !secret.isEmpty {
    code = try localTestCode(secret)
  } else {
    code = environment["MATTERMOST_TEST_MFA_CODE"] ?? ""
  }
  let store = LocalServerCredentialStore()
  let realtime = RealtimeSession(allowInsecureLocalhost: true)
  let session = AuthenticationSession(
    store: store, realtime: realtime, allowInsecureLocalhost: true)
  await session.start()
  await session.login(
    address: "http://127.0.0.1:8065", loginID: login, password: password, mfaCode: code)
  do {
    guard session.phase == .authenticated else { throw LocalServerTestError.acceptanceFailed }
    try await waitForLocalConnection(realtime)
    guard !realtime.synchronization.channels.isEmpty else {
      throw LocalServerTestError.acceptanceFailed
    }
    // A channel change restarts the socket and loads the selected channel's REST snapshot.
    if let channel = realtime.synchronization.channels.first {
      realtime.selectChannel(channel.id)
      try await waitForLocalConnection(realtime)
    }
    realtime.suspend()
    #expect(realtime.state == .suspended)
    realtime.resume()
    try await waitForLocalConnection(realtime)
    await session.verify()
    guard session.phase == .authenticated, session.message == nil else {
      throw LocalServerTestError.acceptanceFailed
    }
    realtime.stop()
    let restored = AuthenticationSession(store: store, allowInsecureLocalhost: true)
    await restored.start()
    guard restored.phase == .authenticated else { throw LocalServerTestError.acceptanceFailed }
  } catch {
    await session.logout()
    throw error
  }
  await session.logout()
  #expect(session.phase == .signedOut)
  #expect(session.message == nil)
  #expect(store.credential == nil)
  #expect(realtime.state == .stopped)
}

@MainActor private func waitForLocalConnection(_ session: RealtimeSession) async throws {
  for _ in 0..<200 {
    if session.state == .connected { return }
    try await Task.sleep(for: .milliseconds(100))
  }
  throw LocalServerTestError.acceptanceFailed
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["MATTERMAC_LOCAL_THREADS"] == "1"))
@MainActor func localComposeThreadSynchronization() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let login = env["MATTERMOST_TEST_USERNAME"] ?? env["MATTERMOST_TEST_EMAIL"],
    let password = env["MATTERMOST_TEST_PASSWORD"]
  else { throw LocalServerTestError.missingCredentials }
  let code =
    try env["MATTERMOST_TEST_TOTP_SECRET"].map(localTestCode)
    ?? env["MATTERMOST_TEST_MFA_CODE"] ?? ""
  let server = try MattermostServer("http://127.0.0.1:8065", allowInsecureLocalhost: true)
  let api = try MattermostAPIClient(server: server)
  let loginSession = try await api.login(
    LoginCredentials(loginID: login, password: password, mfaCode: code))
  let token = loginSession.token
  let credential = SessionCredential(server: server, userID: loginSession.user.id, token: token)
  var channelID: String?
  var rootID: String?
  var directory = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { directory.deleteLastPathComponent() }
  directory.appendPathComponent("tmp/thread-local-tests/\(UUID().uuidString)")
  let storage = AccountPersistence(root: directory)
  let account = SessionAccount(serverAddress: credential.serverAddress, userID: credential.userID)
  try await storage.reconcile(for: account)
  let first = RealtimeSession(storage: storage, allowInsecureLocalhost: true)
  let second = RealtimeSession(allowInsecureLocalhost: true)
  func cleanup() async {
    first.stop()
    second.stop()
    if let rootID { try? await api.deletePost(id: rootID, token: token) }
    if let channelID {
      var request = URLRequest(url: try! server.url(path: ["channels", channelID], query: []))
      request.httpMethod = "DELETE"
      request.setValue("Bearer " + token.value, forHTTPHeaderField: "Authorization")
      _ = try? await URLSessionHTTPTransport().send(request)
    }
    try? await storage.clear(for: account)
    try? await api.logout(token: token)
  }
  func wait(_ condition: () -> Bool) async throws {
    for _ in 0..<200 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw LocalServerTestError.acceptanceFailed
  }
  do {
    let team = try #require(try await api.teams(token: token).first)
    var request = URLRequest(url: try server.url(path: ["channels"], query: []))
    request.httpMethod = "POST"
    request.setValue("Bearer " + token.value, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "team_id": team.id, "name": "mattermac-phase9-" + UUID().uuidString.lowercased(),
      "display_name": "Mattermac synthetic thread acceptance", "type": "P",
    ])
    let response = try await URLSessionHTTPTransport().send(request)
    guard response.response.statusCode == 201 else { throw LocalServerTestError.acceptanceFailed }
    let channel = try JSONDecoder().decode(MattermostChannel.self, from: response.data)
    channelID = channel.id
    let root = try await api.createPost(
      CreatePost(channelID: channel.id, message: "Synthetic Phase 9 thread"), token: token)
    rootID = root.id
    for index in 0..<105 {
      _ = try await api.createPost(
        CreatePost(channelID: channel.id, message: "Synthetic reply \(index)", rootID: root.id),
        token: token)
    }
    let page = try await api.threadPosts(rootID: root.id, token: token)
    #expect(page.posts[root.id]?.replyCount == 105)
    let replies = page.posts.values.filter { $0.rootID == root.id }
    #expect(replies.count >= 99 && replies.count <= 100)
    let oldest = try #require(replies.min { ($0.createAt, $0.id) < ($1.createAt, $1.id) })
    let older = try await api.threadPosts(
      rootID: root.id,
      before: PostCursor(createdAt: oldest.createAt, id: oldest.id), token: token)
    #expect(Set(page.posts.keys).union(older.posts.keys).count == 106)
    for client in [first, second] {
      client.start(credential: credential, unauthorized: {})
      try await waitForLocalConnection(client)
      client.selectChannel(channel.id)
      try await waitForLocalConnection(client)
      client.thread.open(root)
    }
    try await wait { !first.thread.isLoading && !second.thread.isLoading }
    #expect(first.thread.notice == nil && second.thread.notice == nil)
    await first.thread.composition.selectChannel(channel.id, rootID: root.id)
    first.thread.composition.updateText("Synthetic composer reply")
    await first.thread.composition.send()
    try await wait { second.thread.replies.contains { $0.message == "Synthetic composer reply" } }
    let reply = try #require(
      second.thread.replies.first { $0.message == "Synthetic composer reply" })
    #expect(reply.rootID == root.id)
    #expect(await first.thread.composition.edit(reply, message: "Synthetic edited reply"))
    try await wait {
      second.thread.replies.contains { $0.id == reply.id && $0.message == "Synthetic edited reply" }
    }
    await first.thread.composition.delete(reply)
    try await wait { !second.thread.replies.contains { $0.id == reply.id } }
    second.suspend()
    let missed = try await api.createPost(
      CreatePost(channelID: channel.id, message: "Synthetic reconnect reply", rootID: root.id),
      token: token)
    second.resume()
    try await waitForLocalConnection(second)
    try await wait {
      !second.thread.isLoading && second.thread.replies.contains { $0.id == missed.id }
    }
    #expect(second.thread.rootID == root.id)
    second.thread.loadOlder()
    try await wait { !second.thread.isLoading }
    #expect(second.thread.replies.count == 106)
    #expect(second.thread.replies.count <= 200)
  } catch {
    await cleanup()
    throw error
  }
  await cleanup()
}

/// Two native sessions plus a separate REST caller; synthetic writes remain loopback-only.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MATTERMAC_LOCAL_REACTIONS"] == "1"))
@MainActor func localComposeReactions() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let login = env["MATTERMOST_TEST_USERNAME"] ?? env["MATTERMOST_TEST_EMAIL"],
    let password = env["MATTERMOST_TEST_PASSWORD"]
  else { throw LocalServerTestError.missingCredentials }
  let code =
    try env["MATTERMOST_TEST_TOTP_SECRET"].map(localTestCode)
    ?? env["MATTERMOST_TEST_MFA_CODE"] ?? ""
  let server = try MattermostServer("http://127.0.0.1:8065", allowInsecureLocalhost: true)
  let api = try MattermostAPIClient(server: server)
  let owner = try await api.login(
    LoginCredentials(loginID: login, password: password, mfaCode: code))
  let credential = SessionCredential(server: server, userID: owner.user.id, token: owner.token)
  let first = RealtimeSession(allowInsecureLocalhost: true)
  let second = RealtimeSession(allowInsecureLocalhost: true)
  var channelID: String?
  var rootID: String?
  var emojiID: String?
  func request(
    _ method: String, _ path: [String], body: Data? = nil,
    type: String = "application/json"
  ) async throws -> HTTPResponse {
    var value = URLRequest(url: try server.url(path: path))
    value.httpMethod = method
    value.httpBody = body
    value.setValue("Bearer " + owner.token.value, forHTTPHeaderField: "Authorization")
    value.setValue(type, forHTTPHeaderField: "Content-Type")
    return try await URLSessionHTTPTransport().send(value)
  }
  func cleanup() async {
    first.stop()
    second.stop()
    if let rootID { try? await api.deletePost(id: rootID, token: owner.token) }
    if let channelID { _ = try? await request("DELETE", ["channels", channelID]) }
    if let emojiID { _ = try? await request("DELETE", ["emoji", emojiID]) }
    // Retire only this account's strictly named synthetic fixtures from interrupted runs.
    if let response = try? await request(
      "POST", ["emoji", "search"],
      body: JSONSerialization.data(withJSONObject: ["term": "phase13_"])),
      response.response.statusCode == 200,
      let values = try? JSONSerialization.jsonObject(with: response.data) as? [[String: Any]]
    {
      for value in values {
        guard value["creator_id"] as? String == owner.user.id,
          let name = value["name"] as? String,
          name.range(of: #"^phase13_[a-f0-9]{32}$"#, options: .regularExpression) != nil,
          let id = value["id"] as? String
        else { continue }
        _ = try? await request("DELETE", ["emoji", id])
      }
    }
    try? await api.logout(token: owner.token)
  }
  func wait(_ condition: () -> Bool) async throws {
    for _ in 0..<300 {
      if condition() { return }
      try await Task.sleep(for: .milliseconds(50))
    }
    throw LocalServerTestError.acceptanceFailed
  }
  do {
    let team = try #require(try await api.teams(token: owner.token).first)
    let response = try await request(
      "POST", ["channels"],
      body: JSONSerialization.data(withJSONObject: [
        "team_id": team.id, "name": "mattermac-phase13-" + UUID().uuidString.lowercased(),
        "display_name": "Mattermac synthetic reaction acceptance", "type": "P",
      ]))
    try #require(response.response.statusCode == 201)
    let channel = try JSONDecoder().decode(MattermostChannel.self, from: response.data)
    channelID = channel.id
    let root = try await api.createPost(
      CreatePost(channelID: channel.id, message: "Synthetic Phase 13 root"), token: owner.token)
    rootID = root.id
    let reply = try await api.createPost(
      CreatePost(channelID: channel.id, message: "Synthetic Phase 13 reply", rootID: root.id),
      token: owner.token)
    for session in [first, second] {
      session.start(
        credential: credential, unauthorized: { Issue.record("Local reaction token expired") })
      try await waitForLocalConnection(session)
      session.selectChannel(channel.id)
      try await waitForLocalConnection(session)
      session.thread.open(root)
    }
    try await wait { !first.thread.isLoading && !second.thread.isLoading }
    try #require(first.thread.notice == nil && second.thread.notice == nil)
    let reaction = MattermostReaction(userID: owner.user.id, postID: reply.id, emojiName: "+1")
    await first.reactions.set("+1", on: reply, added: true)
    try await wait { second.thread.reactions.contains(reaction) }
    #expect(first.thread.reactions.contains(reaction))
    #expect(try await api.postReactions(postID: reply.id, token: owner.token).contains(reaction))
    #expect(first.reactions.notices.isEmpty)
    try await api.removeReaction(reaction, token: owner.token)
    try await wait {
      !first.thread.reactions.contains(reaction) && !second.thread.reactions.contains(reaction)
    }
    let rootReaction = MattermostReaction(
      userID: owner.user.id, postID: root.id, emojiName: "heart")
    try await api.addReaction(rootReaction, token: owner.token)
    try await wait { second.synchronization.reactions.contains(rootReaction) }
    second.suspend()
    try await api.removeReaction(rootReaction, token: owner.token)
    try await api.addReaction(reaction, token: owner.token)
    second.resume()
    try await waitForLocalConnection(second)
    try await wait { !second.thread.isLoading }
    #expect(!second.synchronization.reactions.contains(rootReaction))
    #expect(second.thread.reactions.contains(reaction))
    await second.reactions.set("+1", on: reply, added: false)
    try await wait { !first.thread.reactions.contains(reaction) }
    #expect(try await api.postReactions(postID: reply.id, token: owner.token).isEmpty)

    // Upload a tiny synthetic image to validate custom selection and authenticated image fetch.
    let name = "phase13_" + UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    let boundary = "Mattermac" + UUID().uuidString
    let metadata = try JSONSerialization.data(withJSONObject: [
      "name": name, "creator_id": owner.user.id,
    ])
    var multipart = Data(
      "--\(boundary)\r\nContent-Disposition: form-data; name=\"emoji\"\r\n\r\n".utf8)
    multipart.append(metadata)
    multipart.append(
      Data(
        "\r\n--\(boundary)\r\nContent-Disposition: form-data; name=\"image\"; filename=\"fixture.png\"\r\nContent-Type: image/png\r\n\r\n"
          .utf8))
    multipart.append(
      try #require(
        Data(
          base64Encoded:
            "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="
        )))
    multipart.append(Data("\r\n--\(boundary)--\r\n".utf8))
    let uploaded = try await request(
      "POST", ["emoji"], body: multipart,
      type: "multipart/form-data; boundary=\(boundary)")
    try #require((200...299).contains(uploaded.response.statusCode))
    let custom = try JSONDecoder().decode(MattermostEmoji.self, from: uploaded.data)
    emojiID = custom.id
    #expect(try await second.reactions.customEmoji(matching: name).contains(custom))
    await second.messageEmoji.load([name])
    #expect(second.messageEmoji.images[name] != nil)
    await second.reactions.set(name, on: root, added: true)
    let customReaction = MattermostReaction(userID: owner.user.id, postID: root.id, emojiName: name)
    try await wait { first.thread.reactions.contains(customReaction) }
    await first.reactions.set(name, on: root, added: false)
    try await wait { !second.thread.reactions.contains(customReaction) }
  } catch {
    await cleanup()
    throw error
  }
  await cleanup()
}

private func localTestCode(_ secret: String) throws -> String {
  let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZ234567")
  var bits = 0
  var buffer: UInt32 = 0
  var key = Data()
  for character in secret.uppercased().filter({ !$0.isWhitespace && $0 != "=" }) {
    guard let value = alphabet.firstIndex(of: character) else {
      throw LocalServerTestError.invalidSecret
    }
    buffer = (buffer << 5) | UInt32(value)
    bits += 5
    if bits >= 8 {
      bits -= 8
      key.append(UInt8((buffer >> bits) & 255))
    }
    buffer &= (1 << bits) - 1
  }
  guard !key.isEmpty, buffer == 0 else { throw LocalServerTestError.invalidSecret }
  var counter = (UInt64(Date().timeIntervalSince1970) / 30).bigEndian
  let message = withUnsafeBytes(of: &counter) { Data($0) }
  let digest = Array(
    HMAC<Insecure.SHA1>.authenticationCode(for: message, using: SymmetricKey(data: key)))
  let offset = Int(digest[digest.count - 1] & 15)
  let number = digest[offset..<offset + 4].reduce(UInt32(0)) { ($0 << 8) | UInt32($1) }
  return String(format: "%06u", (number & 0x7fff_ffff) % 1_000_000)
}

/// Creates a private, synthetic channel on loopback only, then deletes its post and archives it.
@Test(.enabled(if: ProcessInfo.processInfo.environment["MATTERMAC_LOCAL_COMPOSITION"] == "1"))
@MainActor func localComposeMessageCompositionContracts() async throws {
  let env = ProcessInfo.processInfo.environment
  guard let login = env["MATTERMOST_TEST_USERNAME"] ?? env["MATTERMOST_TEST_EMAIL"],
    let password = env["MATTERMOST_TEST_PASSWORD"]
  else {
    throw LocalServerTestError.missingCredentials
  }
  let code =
    try env["MATTERMOST_TEST_TOTP_SECRET"].map(localTestCode)
    ?? env["MATTERMOST_TEST_MFA_CODE"] ?? ""
  let server = try MattermostServer("http://127.0.0.1:8065", allowInsecureLocalhost: true)
  let api = try MattermostAPIClient(server: server)
  let session = try await api.login(
    LoginCredentials(loginID: login, password: password, mfaCode: code))
  var channelID: String?
  var postID: String?
  func archive() async {
    if let postID { try? await api.deletePost(id: postID, token: session.token) }
    if let channelID {
      var request = URLRequest(url: try! server.url(path: ["channels", channelID], query: []))
      request.httpMethod = "DELETE"
      request.setValue("Bearer " + session.token.value, forHTTPHeaderField: "Authorization")
      _ = try? await URLSessionHTTPTransport().send(request)
    }
    try? await api.logout(token: session.token)
  }
  do {
    let team = try #require(try await api.teams(token: session.token).first)
    var request = URLRequest(url: try server.url(path: ["channels"], query: []))
    request.httpMethod = "POST"
    request.setValue("Bearer " + session.token.value, forHTTPHeaderField: "Authorization")
    request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    request.httpBody = try JSONSerialization.data(withJSONObject: [
      "team_id": team.id, "name": "mattermac-phase8-" + UUID().uuidString.lowercased(),
      "display_name": "Mattermac synthetic composition acceptance", "type": "P",
    ])
    let response = try await URLSessionHTTPTransport().send(request)
    guard response.response.statusCode == 201 else { throw LocalServerTestError.acceptanceFailed }
    let channel = try JSONDecoder().decode(MattermostChannel.self, from: response.data)
    channelID = channel.id
    let marker = UUID()
    let payload = CreatePost(
      channelID: channel.id, message: "Synthetic multiline\nPhase 8", correlationID: marker)
    let post = try await api.createPost(payload, token: session.token)
    postID = post.id
    #expect(post.props?.clientID == marker.uuidString)
    let duplicate = try await api.createPost(payload, token: session.token)
    #expect(duplicate.id == post.id)
    let recent = try await api.channelPosts(channelID: channel.id, token: session.token)
    #expect(recent.posts.values.filter { $0.props?.clientID == marker.uuidString }.count == 1)
    #expect(try await api.maximumPostSize(token: session.token) != nil)
    let edited = try await api.editPost(
      id: post.id, message: "Synthetic edited Phase 8", token: session.token)
    #expect(edited.message == "Synthetic edited Phase 8")
    try await api.deletePost(id: post.id, token: session.token)
    postID = nil
    let after = try await api.channelPosts(channelID: channel.id, token: session.token)
    #expect(after.posts[post.id] == nil || (after.posts[post.id]?.deleteAt ?? 0) > 0)
  } catch {
    await archive()
    throw error
  }
  await archive()
}
