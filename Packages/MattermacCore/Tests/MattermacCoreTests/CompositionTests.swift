import Foundation
import Testing

@testable import MattermacCore

private actor CompositionTransport: HTTPTransport {
  enum Mode { case success, timeoutBefore, timeoutAfter, reject, expired, suspend }
  var mode: Mode = .success
  var posts: [String: MattermostPost] = [:]
  var requests: [URLRequest] = []
  var configurationFailure: APIError?
  func failConfiguration(_ error: APIError) { configurationFailure = error }
  func setMode(_ value: Mode) { mode = value }
  func seed(_ post: MattermostPost) { posts[post.id] = post }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    let path = request.url!.path
    var status = 200
    let data: Data
    if path.hasSuffix("/config/client") {
      if let configurationFailure { throw configurationFailure }
      data = Data(#"{"MaxPostSize":"20"}"#.utf8)
    } else if request.httpMethod == "POST", path.hasSuffix("/posts") {
      if mode == .timeoutBefore { throw URLError(.timedOut) }
      if mode == .suspend { try await Task.sleep(for: .seconds(60)) }
      if mode == .expired || mode == .reject {
        status = mode == .expired ? 401 : 400
        data = Data()
      } else {
        let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
        var post = MattermostPost(
          id: "post\(posts.count)", userID: "user", channelID: body["channel_id"] as! String,
          rootID: body["root_id"] as? String ?? "", message: body["message"] as! String,
          createAt: 100, updateAt: 100,
          deleteAt: 0, hasReactions: false)
        let props = body["props"] as? [String: String]
        post.props = PostCorrelation(clientID: props?["mattermac_client_id"])
        posts[post.id] = post
        if mode == .timeoutAfter { throw URLError(.timedOut) }
        data = try JSONEncoder().encode(post)
        status = 201
      }
    } else if request.httpMethod == "PUT" {
      let id = request.url!.deletingLastPathComponent().lastPathComponent
      let body = try JSONDecoder().decode([String: String].self, from: request.httpBody!)
      let old = posts[id]!
      let updated = MattermostPost(
        id: id, userID: old.userID, channelID: old.channelID, rootID: old.rootID,
        message: body["message"]!, createAt: 100, updateAt: 200, deleteAt: 0,
        hasReactions: false, editAt: 200)
      posts[id] = updated
      data = try JSONEncoder().encode(updated)
    } else if request.httpMethod == "DELETE" {
      posts[request.url!.lastPathComponent] = nil
      data = Data(#"{"status":"OK"}"#.utf8)
    } else {
      let channel = request.url!.deletingLastPathComponent().lastPathComponent
      let values = posts.filter {
        path.hasSuffix("/thread") ? $0.value.rootID == channel : $0.value.channelID == channel
      }
      data = try JSONSerialization.data(withJSONObject: [
        "order": Array(values.keys),
        "posts": try JSONSerialization.jsonObject(with: JSONEncoder().encode(values)),
      ])
    }
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }
}

@MainActor private struct CompositionFixture {
  let root: URL
  let account: SessionAccount
  let credential: SessionCredential
  let storage: AccountPersistence
  let transport = CompositionTransport()
  let composer: MessageComposition
  let api: MattermostAPIClient

  init() async throws {
    var base = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { base.deleteLastPathComponent() }
    root = base.appendingPathComponent("tmp/composition-tests/\(UUID().uuidString)")
    let server = try MattermostServer("https://example.com/subpath")
    credential = SessionCredential(server: server, userID: "user", token: try SessionToken("test"))
    account = SessionAccount(serverAddress: credential.serverAddress, userID: "user")
    storage = AccountPersistence(root: root)
    try await storage.reconcile(for: account)
    api = try MattermostAPIClient(
      server: server, transport: transport, sleep: { _ in }, log: { _ in })
    composer = MessageComposition(storage: storage)
    composer.start(client: api, credential: credential, publish: { _, _ in }, expire: {})
    await composer.selectChannel("channel")
  }
}

@Test @MainActor func draftsSwitchAndRestartWithoutCacheDependency() async throws {
  let f = try await CompositionFixture()
  f.composer.updateText("first\nsecond")
  await f.composer.selectChannel("other")
  f.composer.updateText("other draft")
  await f.composer.selectChannel("channel")
  #expect(f.composer.text == "first\nsecond")
  try await f.storage.rebuildCache()
  f.composer.stop()
  let restored = AccountPersistence(root: f.root)
  try await restored.reconcile(for: f.account)
  let composer = MessageComposition(storage: restored)
  composer.start(client: f.api, credential: f.credential, publish: { _, _ in }, expire: {})
  await composer.selectChannel("other")
  #expect(composer.text == "other draft")
  #expect(await f.transport.requests.filter { $0.httpMethod == "POST" }.isEmpty)
  composer.stop()
  try await restored.clear(for: f.account)
}

@Test @MainActor func whitespaceAndUnicodeServerLengthPreventSubmission() async throws {
  let f = try await CompositionFixture()
  #expect(MessageComposition.validation(" \n\t", maximum: 20) != nil)
  #expect(
    MessageComposition.validation(String(repeating: "e\u{301}", count: 11), maximum: 20) != nil)
  f.composer.updateText(String(repeating: "x", count: 21))
  await f.composer.send()
  #expect(await f.transport.posts.isEmpty)
  f.composer.updateText("valid\nmessage")
  await f.composer.send()
  #expect(await f.transport.posts.count == 1)
  #expect(f.composer.pending.isEmpty)
  #expect(try await f.storage.outgoingMessages().isEmpty)
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func acceptedDraftSaveSurvivesImmediateSessionExpiry() async throws {
  let f = try await CompositionFixture()
  f.composer.updateText("last edit")
  f.storage.pause(for: f.account)
  f.composer.stop()
  #expect(await f.composer.flushDraft())
  try await f.storage.reconcile(for: f.account)
  #expect(try await f.storage.outgoingMessages().first?.message == "last edit")
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func optionalConfigurationCannotSwallowSessionExpiration() async throws {
  let f = try await CompositionFixture()
  f.composer.updateText("saved draft")
  #expect(await f.composer.flushDraft())
  f.composer.stop()
  var expired = false
  f.composer.start(
    client: f.api, credential: f.credential, publish: { _, _ in }, expire: { expired = true })
  await f.transport.failConfiguration(.unauthorized)
  await f.composer.selectChannel("channel")
  #expect(expired)
  #expect(try await f.storage.outgoingMessages().first?.message == "saved draft")
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func failedDraftSurvivesSessionResetAndRetriesBeforeActivation() async throws {
  let f = try await CompositionFixture()
  f.composer.updateText("older saved draft")
  #expect(await f.composer.flushDraft())
  f.storage.pause(for: f.account)
  f.composer.updateText("latest unsaved edit")
  #expect(!(await f.composer.flushDraft()))
  #expect(f.composer.notice?.contains("not saved") == true)
  f.composer.stop()
  #expect(!(await f.composer.flushDraft()))
  let other = SessionAccount(serverAddress: f.account.serverAddress, userID: "other")
  await #expect(throws: PersistenceError.self) { try await f.storage.reconcile(for: other) }
  try await f.storage.reconcile(for: f.account)
  #expect(await f.composer.flushDraft())
  f.composer.start(client: f.api, credential: f.credential, publish: { _, _ in }, expire: {})
  await f.composer.selectChannel("channel")
  #expect(f.composer.text == "latest unsaved edit")
  #expect(await f.transport.requests.filter { $0.httpMethod == "POST" }.isEmpty)
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func failedDraftDeletionDoesNotResurrectOldTextAfterRecovery() async throws {
  let f = try await CompositionFixture()
  f.composer.updateText("remove me")
  #expect(await f.composer.flushDraft())
  f.storage.pause(for: f.account)
  f.composer.updateText("intermediate edit")
  f.composer.updateText("")
  #expect(!(await f.composer.flushDraft()))
  f.composer.stop()
  try await f.storage.reconcile(for: f.account)
  #expect(try await f.storage.outgoingMessages().isEmpty)
  #expect(!f.storage.hasUnsentContent(for: f.account))
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func confirmedSendsRevealTheirConversationAndFailuresDoNot() async throws {
  let f = try await CompositionFixture()
  #expect(f.composer.lastSentPost == nil)
  f.composer.updateText("first")
  await f.composer.send()
  let first = try #require(f.composer.lastSentPost)
  #expect(first.channelID == "channel")
  #expect(first.message == "first")

  await f.transport.setMode(.reject)
  f.composer.updateText("rejected")
  await f.composer.send()
  #expect(f.composer.lastSentPost?.id == first.id)
  let failed = try #require(f.composer.pending.first)
  await f.transport.setMode(.success)
  await f.composer.retry(failed.id)
  #expect(f.composer.lastSentPost?.id != first.id)
  #expect(f.composer.lastSentPost?.message == "rejected")

  await f.composer.selectChannel("other", rootID: "thread")
  f.composer.updateText("reply")
  await f.composer.send()
  #expect(f.composer.lastSentPost?.channelID == "other")
  #expect(f.composer.lastSentPost?.rootID == "thread")
  f.composer.stop()
  #expect(f.composer.lastSentPost == nil)
  try await f.storage.clear(for: f.account)
}

@Test(arguments: [false, true]) @MainActor
func timeoutRecoveryNeverAutomaticallyResubmits(accepted: Bool) async throws {
  let f = try await CompositionFixture()
  await f.transport.setMode(accepted ? .timeoutAfter : .timeoutBefore)
  f.composer.updateText("uncertain")
  await f.composer.send()
  #expect(await f.transport.requests.filter { $0.httpMethod == "POST" }.count == 1)
  if accepted {
    #expect(f.composer.pending.isEmpty)
    #expect(await f.transport.posts.count == 1)
  } else {
    let record = try #require(f.composer.pending.first)
    #expect(record.state == .outcomeUnknown)
    await f.transport.setMode(.success)
    await f.composer.retry(record.id)
    #expect(await f.transport.posts.isEmpty)
    await f.composer.retry(record.id, acknowledgeDuplicateRisk: true)
    #expect(await f.transport.posts.count == 1)
  }
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func terminatedSendReconcilesByPersistedCorrelationAfterCacheReset() async throws {
  let f = try await CompositionFixture()
  let record = OutgoingMessage(channelID: "channel", message: "accepted", state: .sending)
  try await f.storage.saveOutgoing(record)
  var post = MattermostPost(
    id: "accepted", userID: "user", channelID: "channel", rootID: "", message: "accepted",
    createAt: 1, updateAt: 1, deleteAt: 0, hasReactions: false)
  post.props = PostCorrelation(clientID: record.id.uuidString)
  await f.transport.seed(post)
  try await f.storage.rebuildCache()
  f.composer.stop()
  f.composer.start(client: f.api, credential: f.credential, publish: { _, _ in }, expire: {})
  await f.composer.selectChannel("channel")
  #expect(f.composer.pending.isEmpty)
  #expect(try await f.storage.outgoingMessages().isEmpty)
  #expect(await f.transport.requests.filter { $0.httpMethod == "POST" }.isEmpty)
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func rejectedSendCanRetryAndExpiryPreservesContent() async throws {
  let f = try await CompositionFixture()
  await f.transport.setMode(.expired)
  f.composer.updateText("preserved")
  await f.composer.send()
  let record = try #require(f.composer.pending.first)
  #expect(record.state == .failed)
  #expect(try await f.storage.outgoingMessages().first?.message == "preserved")
  await f.transport.setMode(.success)
  await f.composer.retry(record.id)
  #expect(f.composer.pending.isEmpty)
  #expect(await f.transport.posts.count == 1)
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func stopDuringSubmissionRetainsSendingAndFencesLateResult() async throws {
  let f = try await CompositionFixture()
  await f.transport.setMode(.suspend)
  f.composer.updateText("pending")
  let task = Task { await f.composer.send() }
  for _ in 0..<1000 {
    if await f.transport.requests.contains(where: { $0.httpMethod == "POST" }) { break }
    try await Task.sleep(for: .milliseconds(1))
  }
  await f.composer.send()
  #expect(await f.transport.requests.filter { $0.httpMethod == "POST" }.count == 1)
  f.composer.stop()
  // Stop itself owns cancellation; the detached UI caller need not cancel its task.
  await task.value
  #expect(f.composer.text.isEmpty)
  let records = try await f.storage.outgoingMessages()
  #expect(records.count == 1)
  #expect(records.first?.state == .sending)
  f.composer.start(client: f.api, credential: f.credential, publish: { _, _ in }, expire: {})
  await f.composer.selectChannel("channel")
  #expect(f.composer.pending.first?.state == .outcomeUnknown)
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func outgoingWriteFailurePreventsNetworkAndKeepsDraft() async throws {
  let f = try await CompositionFixture()
  f.composer.updateText("keep me")
  #expect(await f.composer.flushDraft())
  f.storage.pause(for: f.account)
  await f.composer.send()
  #expect(f.composer.text == "keep me")
  #expect(f.composer.notice == "Could not save message. Nothing was submitted.")
  #expect(await f.transport.requests.filter { $0.httpMethod == "POST" }.isEmpty)
  try await f.storage.reconcile(for: f.account)
  #expect(try await f.storage.outgoingMessages().first?.message == "keep me")
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func emptyDraftDoesNotTriggerLogoutDiscardConfirmation() async throws {
  let f = try await CompositionFixture()
  f.composer.updateText("temporary")
  f.composer.updateText("")
  #expect(await f.composer.flushDraft())
  #expect(!f.storage.hasUnsentContent(for: f.account))
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func threadDraftsStaySeparateAndUncertainReplyReconcilesInThread() async throws {
  let f = try await CompositionFixture()
  f.composer.updateText("channel draft")
  await f.composer.selectChannel("channel", rootID: "root")
  f.composer.updateText("reply draft")
  await f.composer.selectChannel("channel", rootID: "other-root")
  #expect(f.composer.text.isEmpty)
  await f.composer.selectChannel("channel", rootID: "root")
  #expect(f.composer.text == "reply draft")
  await f.transport.setMode(.timeoutAfter)
  await f.composer.send()
  #expect(f.composer.pending.isEmpty)
  #expect(await f.transport.posts.values.first?.rootID == "root")
  #expect(
    await f.transport.requests.contains { $0.url?.path.hasSuffix("/posts/root/thread") == true })
  f.composer.updateText("next reply")
  #expect(await f.composer.flushDraft())
  f.composer.stop()
  f.composer.start(client: f.api, credential: f.credential, publish: { _, _ in }, expire: {})
  await f.composer.selectChannel("channel", rootID: "root")
  #expect(f.composer.text == "next reply")
  await f.composer.selectChannel("channel")
  #expect(f.composer.text == "channel draft")
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func editAndDeleteUseAuthenticatedMutationsAndKeepDraft() async throws {
  let f = try await CompositionFixture()
  f.composer.updateText("original")
  await f.composer.send()
  let post = try #require(await f.transport.posts.values.first)
  f.composer.updateText("new draft")
  #expect(await f.composer.edit(post, message: "changed"))
  #expect(f.composer.text == "new draft")
  #expect(await f.transport.posts[post.id]?.message == "changed")
  await f.composer.delete(post)
  #expect(await f.transport.posts.isEmpty)
  let requests = await f.transport.requests
  let put = try #require(requests.first { $0.httpMethod == "PUT" })
  #expect(put.url?.path == "/subpath/api/v4/posts/\(post.id)/patch")
  #expect(put.value(forHTTPHeaderField: "Authorization") == "Bearer test")
  #expect(
    try JSONDecoder().decode([String: String].self, from: #require(put.httpBody)) == [
      "message": "changed"
    ])
  #expect(requests.last?.httpMethod == "DELETE")
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func upArrowEditingPicksNewestOwnMessageOnlyWhenOneExists() async throws {
  let f = try await CompositionFixture()
  func post(
    _ id: String, user: String = "user", channel: String = "channel", at time: Int64,
    deleted: Int64 = 0, type: String? = nil
  ) -> MattermostPost {
    MattermostPost(
      id: id, userID: user, channelID: channel, rootID: "", message: id, createAt: time,
      updateAt: time, deleteAt: deleted, hasReactions: false, type: type)
  }
  #expect(!f.composer.beginEditingLatest(in: [post("other", user: "someone", at: 9)]))
  #expect(f.composer.editing == nil)
  let posts = [
    post("old", at: 1), post("mine", at: 2), post("theirs", user: "someone", at: 3),
    post("gone", at: 4, deleted: 4), post("system", at: 5, type: "system_join_channel"),
    post("elsewhere", channel: "other", at: 6),
  ]
  #expect(f.composer.beginEditingLatest(in: posts))
  #expect(f.composer.editing?.id == "mine")
  #expect(!f.composer.beginEditingLatest(in: [post("newer", at: 7)]))
  #expect(f.composer.editing?.id == "mine")
  try await f.storage.clear(for: f.account)
}
