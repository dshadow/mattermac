import Foundation
import Observation

/// Account-owned composer. Writes are serialized; a send cannot overtake its draft save.
@MainActor @Observable public final class MessageComposition {
  public private(set) var channelID: String?
  public private(set) var rootID = ""
  public private(set) var text = ""
  public private(set) var pending: [OutgoingMessage] = []
  public private(set) var notice: String?
  public private(set) var isBusy = false
  public private(set) var isLoading = false
  public private(set) var isSaving = false
  public private(set) var maximumLength: Int?
  public private(set) var userID: String?
  public private(set) var editing: MattermostPost?
  /// Latest confirmed outgoing message, used to reveal a send in its conversation.
  public private(set) var lastSentPost: MattermostPost?
  private let storage: AccountPersistence?
  private var client: MattermostAPIClient?
  private var token: SessionToken?
  private var generation = UUID()
  private var selection = UUID()
  private var draft = OutgoingMessage(channelID: "", message: "")
  private var write: Task<Bool, Never>?
  private var drainingWrite: Task<Bool, Never>?
  private var publish: (@MainActor (MattermostPost, Bool) async throws -> Void)?
  private var expire: (@MainActor () -> Void)?

  public init(storage: AccountPersistence?) { self.storage = storage }

  func start(
    client: MattermostAPIClient, credential: SessionCredential,
    publish: @escaping @MainActor (MattermostPost, Bool) async throws -> Void,
    expire: @escaping @MainActor () -> Void
  ) {
    stop()
    self.client = client
    token = try? credential.token
    userID = credential.userID
    self.publish = publish
    self.expire = expire
  }

  func stop() {
    generation = UUID()
    selection = UUID()
    client = nil
    token = nil
    userID = nil
    publish = nil
    expire = nil
    channelID = nil
    rootID = ""
    text = ""
    pending = []
    editing = nil
    lastSentPost = nil
    notice = nil
    isBusy = false
    isSaving = false
    isLoading = false
    maximumLength = nil
    write = nil
  }

  public static func validation(_ text: String, maximum: Int?) -> String? {
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
      return "Enter a message."
    }
    // Server counts Unicode code points, not Swift grapheme clusters or UTF-16 units.
    if let maximum, text.unicodeScalars.count > maximum {
      return "Message exceeds the server limit of \(maximum) characters."
    }
    return nil
  }

  public func selectChannel(_ id: String, rootID: String = "") async {
    if channelID == id, self.rootID == rootID, !isLoading { return }
    let ticket = UUID()
    selection = ticket
    let current = generation
    isLoading = true
    while isBusy {
      do { try await Task.sleep(for: .milliseconds(20)) } catch { return }
      guard current == generation, ticket == selection else { return }
    }
    let saved = await write?.value ?? true
    guard current == generation, ticket == selection else { return }
    guard saved else {
      isLoading = false
      notice = "Draft could not be saved. Return to its conversation and retry saving."
      return
    }
    do {
      guard let storage else { throw PersistenceError.closed }
      var records = try await storage.outgoingMessages(channelID: id, rootID: rootID)
      for index in records.indices {
        guard current == generation, ticket == selection else { return }
        if [.sending, .submitting, .uncertain].contains(records[index].state) {
          records[index].state = .outcomeUnknown
          try await storage.saveOutgoing(records[index])
        } else if records[index].state == .queued {
          records[index].state = .failed
          try await storage.saveOutgoing(records[index])
        }
        guard current == generation, ticket == selection else { return }
        if records[index].state == .sent { try await storage.removeOutgoing(id: records[index].id) }
      }
      guard current == generation, ticket == selection else { return }
      channelID = id
      self.rootID = rootID
      draft =
        records.first { $0.state == .draft }
        ?? OutgoingMessage(channelID: id, rootID: rootID, message: "")
      text = draft.message
      editing = nil
      pending = records.filter { $0.state != .draft && $0.state != .sent }
      notice = nil
      isLoading = false
      if let client, let token {
        let maximum = try? await client.maximumPostSize(token: token)
        guard current == generation, ticket == selection else { return }
        maximumLength = maximum
        await reconcile()
      }
    } catch {
      guard current == generation, ticket == selection else { return }
      isLoading = false
      notice = "Could not restore drafts and pending messages. Reopen this conversation to retry."
    }
  }

  public func updateText(_ value: String) {
    guard !isLoading, !isBusy, let channelID else { return }
    text = value
    let record = OutgoingMessage(
      id: draft.id, channelID: channelID, rootID: draft.rootID,
      message: value, createdAt: draft.createdAt)
    draft = record
    let previous = write
    let current = generation
    isSaving = true
    let writer: OutgoingRepository
    do {
      guard let storage else { throw PersistenceError.closed }
      writer = try storage.draftWriter()
    } catch {
      isSaving = false
      notice = "Draft is not saved. Keep this window open and retry saving."
      write = Task { false }
      drainingWrite = write
      return
    }
    write = Task { [weak self] in
      _ = await previous?.value
      do {
        if value.isEmpty {
          try await writer.remove(id: record.id)
        } else {
          try await writer.save(record)
        }
        guard let self else { return true }
        guard current == generation else { return true }
        if value.isEmpty { await storage?.refreshOutgoingStatus() }
        guard current == generation else { return true }
        if draft == record {
          isSaving = false
          notice = nil
        }
        return true
      } catch {
        guard let self else { return false }
        guard current == generation else { return false }
        isSaving = false
        notice = "Draft is not saved. Keep this window open and retry saving."
        return false
      }
    }
    drainingWrite = write
  }

  public func flushDraft() async -> Bool { await drainingWrite?.value ?? true }

  public func send() async {
    if pending.count >= 190 {
      notice = "Resolve pending messages in this conversation before sending more."
      return
    }
    guard !isBusy, !isLoading, editing == nil,
      Self.validation(text, maximum: maximumLength) == nil,
      pending.count < 190, let client, let token, let storage, channelID != nil
    else { return }
    isBusy = true
    let current = generation
    defer { if current == generation { isBusy = false } }
    guard await write?.value ?? true, current == generation else { return }
    var record = draft
    record.state = .sending
    do {
      try await storage.saveOutgoing(record)
      guard current == generation else { return }
      pending.append(record)
      draft = OutgoingMessage(channelID: record.channelID, rootID: record.rootID, message: "")
      text = ""
      write = nil
      await transmit(record, client: client, token: token, current: current)
    } catch {
      if current == generation { notice = "Could not save message. Nothing was submitted." }
    }
  }

  public func retry(_ id: UUID, acknowledgeDuplicateRisk: Bool = false) async {
    guard !isBusy, let record = pending.first(where: { $0.id == id }),
      let client, let token, let storage
    else { return }
    isBusy = true
    let current = generation
    defer { if current == generation { isBusy = false } }
    await reconcileRecord(record, current: current)
    guard current == generation,
      var latest = pending.first(where: { $0.id == id }),
      latest.state == .failed || acknowledgeDuplicateRisk,
      Self.validation(latest.message, maximum: maximumLength) == nil
    else { return }
    latest.state = .sending
    do {
      try await storage.saveOutgoing(latest)
      guard current == generation else { return }
      replace(latest)
      await transmit(latest, client: client, token: token, current: current)
    } catch {
      if current == generation { notice = "Could not save retry. Nothing was submitted." }
    }
  }

  private func transmit(
    _ record: OutgoingMessage, client: MattermostAPIClient, token: SessionToken, current: UUID
  ) async {
    let post: MattermostPost
    do {
      post = try await client.createPost(
        CreatePost(
          channelID: record.channelID, message: record.message,
          rootID: record.rootID.isEmpty ? nil : record.rootID, correlationID: record.id),
        token: token)
      guard current == generation else { return }
      guard post.userID == userID, post.channelID == record.channelID,
        post.rootID == record.rootID
      else {
        throw APIError.decodingFailed
      }
    } catch {
      guard current == generation else { return }
      var failed = record
      // 5xx, malformed successes and transport failures may occur after acceptance.
      switch error as? APIError {
      case .unauthorized?, .forbidden?, .rateLimited?: failed.state = .failed
      case .http(let status, _)? where (400..<500).contains(status) && status != 408:
        failed.state = .failed
      default: failed.state = .outcomeUnknown
      }
      do { try await storage?.saveOutgoing(failed) } catch {
        notice = "Could not save send result. Content remains in the outgoing store."
      }
      guard current == generation else { return }
      replace(failed)
      if failed.state == .outcomeUnknown { await reconcileRecord(failed, current: current) }
      if error as? APIError == .unauthorized { expire?() }
      return
    }
    do { try await acknowledge(record, post: post, current: current) } catch {
      guard current == generation else { return }
      notice =
        "Server accepted the message, but local confirmation failed. Check delivery before retrying."
      var unknown = record
      unknown.state = .outcomeUnknown
      replace(unknown)
    }
  }

  public func reconcile() async {
    guard !isBusy else { return }
    isBusy = true
    let current = generation
    defer { if current == generation { isBusy = false } }
    for record in pending where record.state == .outcomeUnknown {
      await reconcileRecord(record, current: current)
      guard current == generation else { return }
    }
  }

  private func reconcileRecord(_ record: OutgoingMessage, current: UUID) async {
    guard record.state != .draft, record.state != .sent, let client, let token else { return }
    do {
      let page: ChannelPosts
      if record.rootID.isEmpty {
        page = try await client.channelPosts(
          channelID: record.channelID, page: PostPage(size: 200), token: token)
      } else {
        page = try await client.threadPosts(rootID: record.rootID, token: token)
      }
      guard current == generation else { return }
      if let post = page.posts.values.first(where: {
        $0.userID == userID && $0.channelID == record.channelID
          && $0.rootID == record.rootID
          && $0.props?.clientID == record.id.uuidString
      }) {
        try await acknowledge(record, post: post, current: current)
      }
    } catch {
      guard current == generation else { return }
      notice = "Could not check recent messages. Unconfirmed sends will not retry automatically."
      if error as? APIError == .unauthorized { expire?() }
    }
  }

  func observe(_ post: MattermostPost) async {
    guard !isBusy, post.userID == userID,
      let record = pending.first(where: { $0.id.uuidString == post.props?.clientID })
    else { return }
    let current = generation
    do { try await acknowledge(record, post: post, current: current) } catch {
      if current == generation {
        notice = "Message received, but local confirmation could not be saved."
      }
    }
  }

  private func acknowledge(_ record: OutgoingMessage, post: MattermostPost, current: UUID)
    async throws
  {
    guard current == generation, let storage else { return }
    var sent = record
    sent.state = .sent
    sent.serverID = post.id
    try await storage.saveOutgoing(sent)
    guard current == generation else { return }
    try await publish?(post, post.deleteAt > 0)
    guard current == generation else { return }
    try await storage.removeOutgoing(id: record.id)
    guard current == generation else { return }
    pending.removeAll { $0.id == record.id }
    lastSentPost = post
  }

  private func replace(_ record: OutgoingMessage) {
    if let index = pending.firstIndex(where: { $0.id == record.id }) { pending[index] = record }
  }

  public func beginEditing(_ post: MattermostPost) {
    guard !isBusy, post.userID == userID, !post.isSystem else { return }
    editing = post
  }

  public func cancelEditing() { editing = nil }

  public func edit(_ post: MattermostPost, message: String) async -> Bool {
    guard !isBusy, post.userID == userID, !post.isSystem,
      Self.validation(message, maximum: maximumLength) == nil,
      let client, let token
    else { return false }
    isBusy = true
    let current = generation
    defer { if current == generation { isBusy = false } }
    do {
      let updated = try await client.editPost(id: post.id, message: message, token: token)
      guard current == generation else { return false }
      try await publish?(updated, false)
      editing = nil
      return true
    } catch {
      guard current == generation else { return false }
      notice = "Edit not confirmed. Check the message before trying again. Your edit remains open."
      if error as? APIError == .unauthorized { expire?() }
      return false
    }
  }

  public func delete(_ post: MattermostPost) async {
    guard !isBusy, post.userID == userID, !post.isSystem, let client, let token else { return }
    isBusy = true
    let current = generation
    defer { if current == generation { isBusy = false } }
    do {
      try await client.deletePost(id: post.id, token: token)
      guard current == generation else { return }
      try await publish?(post, true)
    } catch {
      guard current == generation else { return }
      notice = "Deletion not confirmed. Reconnect and check the message before trying again."
      if error as? APIError == .unauthorized { expire?() }
    }
  }
}
