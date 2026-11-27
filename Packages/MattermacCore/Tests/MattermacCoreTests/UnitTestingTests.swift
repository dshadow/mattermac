import CoreData
import Foundation
import Testing

@testable import MattermacCore

/// Test storage stays under the repository tmp/ directory.
private func unitTestingDirectory() -> URL {
  var root = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { root.deleteLastPathComponent() }
  return root.appendingPathComponent("tmp/unit-testing-tests/\(UUID().uuidString)")
}

@Suite struct UnitTestingTests {
  // MARK: - 1. API request generation

  @Test func apiRequestGenerationAndPayloadEncoding() throws {
    let post = CreatePost(
      channelID: "chan1", message: "Hello world", rootID: "root1",
      correlationID: UUID(uuidString: "11111111-2222-3333-4444-555555555555")!,
      fileIDs: ["file1", "file2"])
    let data = try JSONEncoder().encode(post)
    let json = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    #expect(json["channel_id"] as? String == "chan1")
    #expect(json["message"] as? String == "Hello world")
    #expect(json["root_id"] as? String == "root1")
    #expect(json["pending_post_id"] as? String == "11111111-2222-3333-4444-555555555555")
    #expect(json["file_ids"] as? [String] == ["file1", "file2"])
    let props = json["props"] as? [String: String]
    #expect(props?["mattermac_client_id"] == "11111111-2222-3333-4444-555555555555")

    let edit = EditPost(message: "Updated text")
    let editData = try JSONEncoder().encode(edit)
    let editJson = try #require(JSONSerialization.jsonObject(with: editData) as? [String: String])
    #expect(editJson == ["message": "Updated text"])

    let pref = ConversationPreference(
      userID: "user1", category: "direct_channel_show", name: "peer1", value: "true")
    let prefData = try JSONEncoder().encode(pref)
    let prefJson = try #require(JSONSerialization.jsonObject(with: prefData) as? [String: String])
    #expect(prefJson["user_id"] == "user1")
    #expect(prefJson["category"] == "direct_channel_show")
    #expect(prefJson["name"] == "peer1")
    #expect(prefJson["value"] == "true")
  }

  // MARK: - 2. API response parsing

  @Test func apiResponseParsingToleratesExtraAndOptionalFields() throws {
    let minimalUserJSON = #"{"id":"u1","username":"testuser","unknown_field":12345}"#
    let user = try JSONDecoder().decode(MattermostUser.self, from: Data(minimalUserJSON.utf8))
    #expect(user.id == "u1")
    #expect(user.username == "testuser")
    #expect(user.firstName == nil)
    #expect(user.lastName == nil)
    #expect(user.mfaActive == nil)
    #expect(user.notifyProps == nil)

    let postJSON = """
      {"id":"p1","user_id":"u1","channel_id":"c1","root_id":"","message":"msg",
       "create_at":1000,"update_at":1000,"delete_at":0,"has_reactions":false,
       "type":"custom_type","reply_count":5,"file_ids":["f1"]}
      """
    let post = try JSONDecoder().decode(MattermostPost.self, from: Data(postJSON.utf8))
    #expect(post.id == "p1")
    #expect(post.type == "custom_type")
    #expect(post.replyCount == 5)
    #expect(post.fileIDs == ["f1"])
    #expect(!post.isSystem)

    let systemPostJSON = """
      {"id":"p2","user_id":"u1","channel_id":"c1","root_id":"","message":"",
       "create_at":1000,"update_at":1000,"delete_at":0,"has_reactions":false,
       "type":"system_join_channel"}
      """
    let systemPost = try JSONDecoder().decode(MattermostPost.self, from: Data(systemPostJSON.utf8))
    #expect(systemPost.isSystem)

    let channelJSON =
      #"{"id":"c1","team_id":"t1","name":"gen","display_name":"General","type":"O"}"#
    let channel = try JSONDecoder().decode(MattermostChannel.self, from: Data(channelJSON.utf8))
    #expect(channel.totalMsgCount == nil)
    #expect(channel.lastPostAt == nil)

    let emptyPageJSON = #"{"order":[],"posts":{}}"#
    let emptyPage = try JSONDecoder().decode(ChannelPosts.self, from: Data(emptyPageJSON.utf8))
    #expect(emptyPage.order.isEmpty)
    #expect(emptyPage.posts.isEmpty)
    #expect(emptyPage.orderedPosts.isEmpty)
  }

  // MARK: - 3. Error handling

  @Test func errorHandlingAndRecoveryMessagesAreExhaustive() {
    let cases: [(APIError, String)] = [
      (.unauthorized, "session expired"),
      (.forbidden, "no longer available"),
      (.rateLimited(retryAfter: 30), "limiting requests"),
      (.http(status: 502, retryAfter: nil), "temporarily unavailable"),
      (.offline, "No network connection"),
      (.timedOut, "did not respond in time"),
      (
        .network(code: URLError.serverCertificateUntrusted.rawValue),
        "secure connection could not be verified"
      ),
      (.network(code: URLError.cannotFindHost.rawValue), "server name could not be resolved"),
      (.decodingFailed, "unreadable response"),
      (.invalidResponse, "unreadable response"),
      (.transportFailed, "Could not connect to the server"),
    ]
    for (error, substring) in cases {
      #expect(
        error.recoveryMessage.localizedCaseInsensitiveContains(substring),
        "Expected '\(substring)' in '\(error.recoveryMessage)'")
    }

    #expect(APIError.isCertificateFailure(URLError.serverCertificateUntrusted.rawValue))
    #expect(APIError.isCertificateFailure(URLError.secureConnectionFailed.rawValue))
    #expect(!APIError.isCertificateFailure(URLError.cannotFindHost.rawValue))

    #expect(APIError.rateLimited(retryAfter: 15).retryMinimum == 15)
    #expect(APIError.http(status: 429, retryAfter: 20).retryMinimum == 20)
    #expect(APIError.http(status: 429, retryAfter: -5).retryMinimum == nil)
    #expect(APIError.http(status: 429, retryAfter: .infinity).retryMinimum == nil)
    #expect(APIError.offline.retryMinimum == nil)
  }

  // MARK: - 4. Authentication state transitions

  @Test func authenticationPhasesAndCredentialRedaction() throws {
    let phases: [AuthenticationPhase] = [
      .starting, .signedOut, .authenticated, .verificationRequired,
      .reauthenticationRequired, .cleanupRequired,
    ]
    #expect(Set(phases).count == 6)

    let token = try SessionToken("secretBearerToken123")
    #expect(token.description == "SessionToken(<redacted>)")
    #expect(token.debugDescription == "SessionToken(<redacted>)")
    #expect(token.customMirror.children.isEmpty)

    let creds = try LoginCredentials(loginID: "alice", password: "password456", mfaCode: "123789")
    #expect(creds.description == "LoginCredentials(<redacted>)")
    #expect(creds.debugDescription == "LoginCredentials(<redacted>)")
    #expect(creds.customMirror.children.isEmpty)
  }

  // MARK: - 5. WebSocket message parsing

  @Test func webSocketMessageParsingAndPayloadDecoding() throws {
    let validEvents = [
      "posted", "post_edited", "post_deleted", "status_change", "typing", "reaction_added",
      "reaction_removed",
    ]
    for name in validEvents {
      let json = """
        {"event":"\(name)","seq":1,"data":{"post":"{\\"id\\":\\"p1\\"}","user_id":"u1","channel_id":"c1"},
         "broadcast":{"channel_id":"c1"}}
        """
      let event = try WebSocketEvent.decode(Data(json.utf8))
      #expect(event.event == name)
      #expect(event.sequence == 1)
      #expect(event.broadcast?.channelID == "c1")
      #expect(event.data?.userID == "u1")
      #expect(event.data?.channelID == "c1")
    }

    let unknownEventJSON = #"{"event":"custom_plugin_event","seq":2,"data":{"complex":123}}"#
    let unknownEvent = try WebSocketEvent.decode(Data(unknownEventJSON.utf8))
    #expect(unknownEvent.event == "custom_plugin_event")
    #expect(unknownEvent.data == nil)

    let oversize = Data(repeating: 0x20, count: 1_048_577)
    #expect(throws: WebSocketFailure.capacityExceeded) { try WebSocketEvent.decode(oversize) }

    let invalidJSON = Data("not json".utf8)
    #expect(throws: WebSocketFailure.malformedMessage) { try WebSocketEvent.decode(invalidJSON) }
  }

  // MARK: - 6. Duplicate event handling

  @Test func duplicateEventHandlingDeduplicatesSequences() throws {
    var sequence = WebSocketSequence()
    let event0 = try WebSocketEvent.decode(Data(#"{"event":"hello","seq":0}"#.utf8))
    let event1 = try WebSocketEvent.decode(Data(#"{"event":"posted","seq":1}"#.utf8))
    let event2 = try WebSocketEvent.decode(Data(#"{"event":"posted","seq":2}"#.utf8))

    #expect(try sequence.accept(event0))
    #expect(try sequence.accept(event1))
    // Duplicate of sequence 1 is rejected.
    #expect(try !sequence.accept(event1))
    #expect(try sequence.accept(event2))

    // Sequence gap throws sequenceGap.
    let event4 = try WebSocketEvent.decode(Data(#"{"event":"posted","seq":4}"#.utf8))
    #expect(throws: WebSocketFailure.sequenceGap) { try sequence.accept(event4) }

    // Action replies with nil event do not advance sequence.
    let reply = try WebSocketEvent.decode(Data(#"{"status":"OK","seq_reply":1}"#.utf8))
    #expect(try !sequence.accept(reply))
  }

  // MARK: - 7. Message reconciliation

  @Test @MainActor func messageReconciliationEnforcesUpdateTimestampPrecedence() throws {
    let coordinator = SynchronizationCoordinator()
    coordinator.setChannels([
      MattermostChannel(id: "c1", teamID: "t1", name: "c1", displayName: "Channel 1", type: "O")
    ])
    coordinator.selectChannel("c1")

    let post = MattermostPost(
      id: "p1", userID: "u1", channelID: "c1", rootID: "", message: "Original", createAt: 100,
      updateAt: 100, deleteAt: 0, hasReactions: false)
    let ticket = try #require(coordinator.beginImport())
    coordinator.commit(ChannelPosts(order: ["p1"], posts: ["p1": post]), ticket: ticket)
    #expect(coordinator.posts.first?.updateAt == 100)

    // Stale edit with updateAt < 100 is ignored.
    let staleEdit = MattermostPost(
      id: "p1", userID: "u1", channelID: "c1", rootID: "", message: "Stale", createAt: 100,
      updateAt: 90, deleteAt: 0, hasReactions: false)
    let staleData = String(decoding: try JSONEncoder().encode(staleEdit), as: UTF8.self)
    let staleEvent = try WebSocketEvent.decode(
      JSONSerialization.data(withJSONObject: [
        "event": "post_edited", "data": ["post": staleData], "broadcast": ["channel_id": "c1"],
      ]))
    #expect(try !coordinator.apply(staleEvent, origin: .live, userID: "u2"))
    #expect(coordinator.posts.first?.message == "Original")

    // Newer edit with updateAt = 120 is accepted.
    let newerEdit = MattermostPost(
      id: "p1", userID: "u1", channelID: "c1", rootID: "", message: "Newer", createAt: 100,
      updateAt: 120, deleteAt: 0, hasReactions: false)
    let newerData = String(decoding: try JSONEncoder().encode(newerEdit), as: UTF8.self)
    let newerEvent = try WebSocketEvent.decode(
      JSONSerialization.data(withJSONObject: [
        "event": "post_edited", "data": ["post": newerData], "broadcast": ["channel_id": "c1"],
      ]))
    #expect(try !coordinator.apply(newerEvent, origin: .live, userID: "u2"))
    #expect(coordinator.posts.first?.message == "Newer")
    #expect(coordinator.posts.first?.updateAt == 120)

    // Deletion creates tombstone.
    let deleteEvent = try WebSocketEvent.decode(
      JSONSerialization.data(withJSONObject: [
        "event": "post_deleted", "data": ["post": newerData], "broadcast": ["channel_id": "c1"],
      ]))
    #expect(try !coordinator.apply(deleteEvent, origin: .live, userID: "u2"))
    #expect(coordinator.posts.isEmpty)

    // Later edit cannot resurrect tombstoned post.
    let lateEdit = MattermostPost(
      id: "p1", userID: "u1", channelID: "c1", rootID: "", message: "Resurrect", createAt: 100,
      updateAt: 200, deleteAt: 0, hasReactions: false)
    let lateData = String(decoding: try JSONEncoder().encode(lateEdit), as: UTF8.self)
    let lateEvent = try WebSocketEvent.decode(
      JSONSerialization.data(withJSONObject: [
        "event": "post_edited", "data": ["post": lateData], "broadcast": ["channel_id": "c1"],
      ]))
    #expect(try !coordinator.apply(lateEvent, origin: .live, userID: "u2"))
    #expect(coordinator.posts.isEmpty)
  }

  // MARK: - 8. Channel unread calculations

  @Test func channelUnreadCalculationsHandleClampingAndMuting() throws {
    let channel = MattermostChannel(
      id: "c1", teamID: "t1", name: "test", displayName: "Test", type: "O", totalMsgCount: 10)

    // Normal unread: totalMsgCount (10) > msgCount (6) -> 4 unread messages.
    let memberNormal = NavigationMembership(
      channelID: "c1", msgCount: 6, mentionCount: 0, notifyProps: nil)
    let badgeNormal = NavigationSnapshot.badge(channel: channel, member: memberNormal)
    #expect(badgeNormal.unread)
    #expect(badgeNormal.messages == 4)
    #expect(badgeNormal.mentions == 0)
    #expect(!badgeNormal.muted)

    // Server count skew where totalMsgCount < msgCount clamps messages to 0.
    let memberSkewed = NavigationMembership(
      channelID: "c1", msgCount: 15, mentionCount: 0, notifyProps: nil)
    let badgeSkewed = NavigationSnapshot.badge(channel: channel, member: memberSkewed)
    #expect(!badgeSkewed.unread)
    #expect(badgeSkewed.messages == 0)

    // Muted channel suppresses unread status for normal messages.
    let memberMuted = NavigationMembership(
      channelID: "c1", msgCount: 6, mentionCount: 0, notifyProps: ["mark_unread": "mention"])
    let badgeMuted = NavigationSnapshot.badge(channel: channel, member: memberMuted)
    #expect(badgeMuted.muted)
    #expect(!badgeMuted.unread)
    #expect(badgeMuted.messages == 4)
    #expect(badgeMuted.mentions == 0)

    // Muted channel with mentions still indicates unread.
    let memberMutedMention = NavigationMembership(
      channelID: "c1", msgCount: 6, mentionCount: 2, notifyProps: ["mark_unread": "mention"])
    let badgeMutedMention = NavigationSnapshot.badge(channel: channel, member: memberMutedMention)
    #expect(badgeMutedMention.muted)
    #expect(badgeMutedMention.unread)
    #expect(badgeMutedMention.mentions == 2)

    // Negative mention count is clamped to 0.
    let memberNegMentions = NavigationMembership(
      channelID: "c1", msgCount: 10, mentionCount: -1, notifyProps: nil)
    let badgeNeg = NavigationSnapshot.badge(channel: channel, member: memberNegMentions)
    #expect(badgeNeg.mentions == 0)
    #expect(!badgeNeg.unread)
  }

  // MARK: - 9. Core Data model migrations and migration-failure recovery

  @Test func coreDataModelSchemaEntitiesAndIndexes() throws {
    let v1 = PersistenceModel.make(version: 1, durable: false)
    #expect(v1.versionIdentifiers == ["Mattermac-Cache-1"])
    let recordV1 = try #require(v1.entitiesByName["Record"])
    #expect(recordV1.propertiesByName["createdAt"] == nil)
    let constraints = recordV1.uniquenessConstraints as? [[String]]
    #expect(constraints == [["kind", "id"]])
    #expect(recordV1.indexes.count == 3)
    let indexNames = Set(recordV1.indexes.map(\.name))
    #expect(indexNames == ["timeline", "thread", "retention"])

    let v2 = PersistenceModel.make(version: 2, durable: true)
    #expect(v2.versionIdentifiers == ["Mattermac-Outgoing-2"])
    let recordV2 = try #require(v2.entitiesByName["Record"])
    #expect(recordV2.propertiesByName["createdAt"] != nil)
    #expect(recordV2.propertiesByName["createdAt"]?.isOptional == true)
  }

  // MARK: - 10. Repository fetches, uniqueness constraints, and conflict handling

  @Test func repositoryFetchesReturnNilForMissingRecords() async throws {
    let directory = unitTestingDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let controller = PersistenceController(directory: directory)
    try await controller.open()

    let cache = CacheRepository(controller)
    #expect(try await cache.user(id: "nonexistent") == nil)
    #expect(try await cache.teams().isEmpty)
    #expect(try await cache.recentPosts(channelID: "c_missing").isEmpty)

    let page = try await cache.posts(channelID: "c_missing")
    #expect(page.posts.isEmpty)
    #expect(page.next == nil)

    try await controller.close(removeFiles: true)
  }

  // MARK: - 11. Background save reconciliation and live contexts

  @Test func backgroundSaveReconciliationRollsBackFailedTransactions() async throws {
    let directory = unitTestingDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let controller = PersistenceController(directory: directory)
    try await controller.open()

    let cache = CacheRepository(controller)
    let user = MattermostUser(
      id: "u1", username: "alice", firstName: nil, lastName: nil, mfaActive: nil)
    try await cache.saveIdentity(user, teams: [])
    #expect(try await cache.user(id: "u1")?.username == "alice")

    // Failed transaction rolls back and preserves existing committed state.
    enum TestError: Error { case intentional }
    await #expect(throws: PersistenceError.unavailable) {
      try await controller.transaction { context, _ in
        let object = try #require(try Records.find(context, "user", "u1"))
        context.delete(object)
        throw TestError.intentional
      }
    }

    #expect(try await cache.user(id: "u1")?.username == "alice")
    try await controller.close(removeFiles: true)
  }

  // MARK: - 12. Cache eviction, account isolation, and logout cleanup

  @Test func accountDirectoryIsolationIsDeterministicAndDistinct() {
    let root = URL(fileURLWithPath: "/tmp/mattermac-accounts")
    let accountA1 = SessionAccount(
      serverAddress: "https://chat.example.com", userID: "alice")
    let accountA2 = SessionAccount(
      serverAddress: "https://chat.example.com", userID: "bob")
    let accountB1 = SessionAccount(
      serverAddress: "https://other.example.com", userID: "alice")

    let dirA1 = PersistenceController.accountDirectory(root: root, account: accountA1)
    let dirA2 = PersistenceController.accountDirectory(root: root, account: accountA2)
    let dirB1 = PersistenceController.accountDirectory(root: root, account: accountB1)

    #expect(dirA1 != dirA2)
    #expect(dirA1 != dirB1)
    #expect(dirA2 != dirB1)

    // Recomputing directory for the same account yields the exact same path.
    let dirA1Repeat = PersistenceController.accountDirectory(root: root, account: accountA1)
    #expect(dirA1 == dirA1Repeat)
  }

  // MARK: - 13. Preservation of unsent messages and drafts during store recovery

  @Test func outgoingRepositoryPreservesChannelAndThreadDrafts() async throws {
    let directory = unitTestingDirectory()
    defer { try? FileManager.default.removeItem(at: directory) }
    let controller = PersistenceController(directory: directory, durable: true)
    try await controller.open()

    let outgoing = OutgoingRepository(controller)
    #expect(try await !outgoing.hasUnsentContent())

    let channelDraft = OutgoingMessage(
      channelID: "c1", rootID: "", message: "Channel text", state: .draft)
    let threadDraft = OutgoingMessage(
      channelID: "c1", rootID: "root1", message: "Thread reply text", state: .draft)

    try await outgoing.save(channelDraft)
    try await outgoing.save(threadDraft)

    #expect(try await outgoing.hasUnsentContent())
    let channelMessages = try await outgoing.channelMessages("c1", rootID: "")
    #expect(channelMessages.count == 1)
    #expect(channelMessages.first?.message == "Channel text")

    let threadMessages = try await outgoing.channelMessages("c1", rootID: "root1")
    #expect(threadMessages.count == 1)
    #expect(threadMessages.first?.message == "Thread reply text")

    try await outgoing.remove(id: channelDraft.id)
    #expect(try await outgoing.channelMessages("c1", rootID: "").isEmpty)
    #expect(try await outgoing.hasUnsentContent())

    try await outgoing.remove(id: threadDraft.id)
    #expect(try await !outgoing.hasUnsentContent())

    try await controller.close(removeFiles: true)
  }

  // MARK: - 14. Outgoing-message transitions and restart reconciliation

  @Test func outgoingMessageStateTransitionsAndLegacyDecoding() throws {
    let activeStates: [OutgoingState] = [.draft, .sending, .outcomeUnknown, .sent, .failed]
    for state in activeStates {
      let message = OutgoingMessage(channelID: "c1", message: "test", state: state)
      let data = try JSONEncoder().encode(message)
      let decoded = try JSONDecoder().decode(OutgoingMessage.self, from: data)
      #expect(decoded.state == state)
    }

    // Legacy states decode without data loss.
    for legacy in ["queued", "submitting", "uncertain"] {
      let json = """
        {"id":"11111111-2222-3333-4444-555555555555","channelID":"c1","rootID":"",
         "message":"test","state":"\(legacy)","createdAt":1700000000}
        """
      let decoded = try JSONDecoder().decode(OutgoingMessage.self, from: Data(json.utf8))
      #expect(decoded.state.rawValue == legacy)
    }
  }

  // MARK: - 15. Stale history responses after edits/deletions

  @Test @MainActor func staleHistoryResponsesDoNotOverwriteNewerEditsOrDeletions() throws {
    let coordinator = SynchronizationCoordinator()
    coordinator.setChannels([
      MattermostChannel(id: "c1", teamID: "t1", name: "c1", displayName: "Channel 1", type: "O")
    ])
    coordinator.selectChannel("c1")

    let post = MattermostPost(
      id: "p1", userID: "u1", channelID: "c1", rootID: "", message: "Initial", createAt: 100,
      updateAt: 100, deleteAt: 0, hasReactions: false)
    let ticket = try #require(coordinator.beginImport())
    coordinator.commit(ChannelPosts(order: ["p1"], posts: ["p1": post]), ticket: ticket)

    // Live edit arrives.
    let liveEdit = MattermostPost(
      id: "p1", userID: "u1", channelID: "c1", rootID: "", message: "Live edited", createAt: 100,
      updateAt: 200, deleteAt: 0, hasReactions: false)
    let editData = String(decoding: try JSONEncoder().encode(liveEdit), as: UTF8.self)
    let event = try WebSocketEvent.decode(
      JSONSerialization.data(withJSONObject: [
        "event": "post_edited", "data": ["post": editData], "broadcast": ["channel_id": "c1"],
      ]))
    try coordinator.apply(event, origin: .live, userID: "u2")
    #expect(coordinator.posts.first?.message == "Live edited")

    // Prepending history that contains older revision does not overwrite live edit.
    let staleHistoricalPost = MattermostPost(
      id: "p1", userID: "u1", channelID: "c1", rootID: "", message: "Old historical",
      createAt: 100, updateAt: 150, deleteAt: 0, hasReactions: false)
    let prependTicket = try #require(coordinator.beginImport())
    coordinator.prepend(
      ChannelPosts(order: ["p1"], posts: ["p1": staleHistoricalPost]), ticket: prependTicket)
    #expect(coordinator.posts.first?.message == "Live edited")
    #expect(coordinator.posts.first?.updateAt == 200)
  }

  // MARK: - 16. Session expiry and callbacks after logout/switch

  @Test @MainActor func sessionExpiryFencesLateResponsesAndDisablesWork() async throws {
    let root = unitTestingDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let persistence = AccountPersistence(root: root)
    let account = SessionAccount(serverAddress: "https://chat.example.com", userID: "u1")
    // Unknown accounts conservatively report unsent content.
    #expect(persistence.hasUnsentContent(for: account))

    // An active account accepts writes; pausing it fences later writes.
    try await persistence.reconcile(for: account)
    let message = OutgoingMessage(channelID: "c1", message: "Draft", state: .draft)
    try await persistence.saveOutgoing(message)
    persistence.pause(for: account)
    await #expect(throws: PersistenceError.closed) {
      try await persistence.saveOutgoing(message)
    }
    try await persistence.clear(for: account)

    // Import ticket with older generation is rejected.
    let coordinator = SynchronizationCoordinator()
    coordinator.setChannels([
      MattermostChannel(id: "c1", teamID: "t1", name: "c1", displayName: "Channel 1", type: "O")
    ])
    coordinator.selectChannel("c1")
    let ticket = try #require(coordinator.beginImport())
    coordinator.reset()  // resets generation
    let post = MattermostPost(
      id: "p1", userID: "u1", channelID: "c1", rootID: "", message: "Test", createAt: 1,
      updateAt: 1, deleteAt: 0, hasReactions: false)
    let accepted = coordinator.commit(
      ChannelPosts(order: ["p1"], posts: ["p1": post]), ticket: ticket)
    #expect(!accepted)
    #expect(coordinator.posts.isEmpty)
  }

  // MARK: - 17. Pagination boundaries and ordering

  @Test func paginationBoundariesAndConversationOrdering() throws {
    #expect(throws: APIError.invalidPagination) { try PostPage(number: -1, size: 50) }
    #expect(throws: APIError.invalidPagination) { try PostPage(number: 0, size: 0) }
    #expect(throws: APIError.invalidPagination) { try PostPage(number: 0, size: 201) }
    let validPage = try PostPage(number: 1, size: 100)
    #expect(validPage.number == 1)
    #expect(validPage.size == 100)

    let ch1 = MattermostChannel(
      id: "c1", teamID: "t1", name: "c1", displayName: "C1", type: "O", lastPostAt: 100)
    let ch2 = MattermostChannel(
      id: "c2", teamID: "t1", name: "c2", displayName: "C2", type: "O", lastPostAt: 300)
    let ch3 = MattermostChannel(
      id: "c3", teamID: "t1", name: "c3", displayName: "C3", type: "O", lastPostAt: 300)
    let ch4 = MattermostChannel(
      id: "c4", teamID: "t1", name: "c4", displayName: "C4", type: "O", lastPostAt: nil)

    let sorted = NavigationSnapshot.recentConversations([ch1, ch2, ch3, ch4])
    #expect(sorted.map(\.id) == ["c2", "c3", "c1", "c4"])
  }

  // MARK: - 18. Formatting and Markdown parsing

  @Test func markdownFormattingAndSecurityAllowlists() {
    let source = """
      # Heading 1
      > Blockquote with `code`
      - List item 1
      - List item 2
      | Header 1 | Header 2 |
      | :--- | :--- |
      | Cell 1 | Cell 2 |
      ```swift
      let answer = 42
      ```
      """
    let blocks = MessageBlock.parse(source)
    #expect(blocks.contains { if case .heading(1) = $0.kind { true } else { false } })
    #expect(blocks.contains { if case .quote = $0.kind { true } else { false } })
    #expect(blocks.contains { if case .list = $0.kind { true } else { false } })
    #expect(blocks.contains { if case .table = $0.kind { true } else { false } })
    #expect(blocks.contains { if case .code = $0.kind { true } else { false } })

    let inline = MessageInline.parse("**bold** *italic* ~~strike~~ `@code` @user ~channel :smile:")
    let text = String(inline.characters)
    #expect(text.contains("bold"))
    #expect(text.contains("italic"))
    #expect(text.contains("strike"))
    #expect(text.contains("@code"))
    #expect(text.contains("@user"))
    #expect(text.contains("~channel"))
    #expect(text.contains("😄"))

    for valid in ["https://example.com", "http://example.com/page", "mailto:user@example.com"] {
      #expect(MessagePresentation.allowsLink(URL(string: valid)!))
    }
    for invalid in [
      "javascript:alert(1)", "file:///private/etc/hosts", "data:text/html,<h1>hi</h1>",
      "vbscript:msgbox", "https:", "customscheme://run",
    ] {
      #expect(!MessagePresentation.allowsLink(URL(string: invalid)!))
    }
  }
}
