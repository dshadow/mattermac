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
  func cleanup() async {
    first.stop()
    second.stop()
    for post in createdPosts {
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
