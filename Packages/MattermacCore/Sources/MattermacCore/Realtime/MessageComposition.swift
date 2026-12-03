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
  public let attachments: AttachmentSession
  public private(set) var fileIDs: [String] = []
  public private(set) var uploadProgress: Double?
  public private(set) var uploadNotice: String?
  /// Result of the last slash command; channel posts it creates arrive over the socket.
  public private(set) var commandResponse: CommandResponse?
  public let commands = CommandSuggestionSession()
  public let mentions = MentionSuggestionSession()
  /// Resolves the team that runs commands for a channel; set by the owning realtime session.
  var commandTeam: (@MainActor (String) -> String?)?
  private var uploadTask: Task<Void, Never>?
  private var uploadTicket = UUID()
  private var clipboardTask: Task<Void, Never>?
  private var clipboardTicket = UUID()
  public var isUploading: Bool { uploadTask != nil || clipboardTask != nil }
  private let storage: AccountPersistence?
  private var client: MattermostAPIClient?
  private var token: SessionToken?
  private var generation = UUID()
  private var selection = UUID()
  private var draft = OutgoingMessage(channelID: "", message: "")
  private var write: Task<Bool, Never>?
  private var drainingWrite: Task<Bool, Never>?
  private var submission: Task<MattermostPost, any Error>?
  private var publish: (@MainActor (MattermostPost, Bool) async throws -> Void)?
  private var expire: (@MainActor () -> Void)?

  public init(
    storage: AccountPersistence?, transfer: any AttachmentTransfer = URLSessionAttachmentTransfer()
  ) {
    self.storage = storage
    attachments = AttachmentSession(storage: storage, transfer: transfer)
  }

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
    if let token {
      attachments.start(client: client, token: token, expire: expire)
      commands.start { context, input in
        try await client.commandSuggestions(
          teamID: context.teamID, channelID: context.channelID, rootID: context.rootID,
          input: input, token: token)
      }
      mentions.start { [weak self] term, channelID in
        try await client.mentionSuggestions(
          term: term, teamID: self?.commandTeam?(channelID), channelID: channelID, token: token)
      }
    }
  }

  func stop() {
    submission?.cancel()
    submission = nil
    cancelUpload()
    attachments.stop()
    commands.stop()
    mentions.stop()
    commandResponse = nil
    fileIDs = []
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

  public static func validation(_ text: String, maximum: Int?, fileIDs: [String] = []) -> String? {
    if text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && fileIDs.isEmpty {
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
    cancelUpload()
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
      fileIDs = draft.fileIDs ?? []
      editing = nil
      commandResponse = nil
      commands.update("", context: nil)
      mentions.update("", caret: 0, channelID: nil)
      pending = records.filter { $0.state != .draft && $0.state != .sent }
      notice = nil
      isLoading = false
      if let client, let token {
        let maximum: Int?
        do { maximum = try await client.maximumPostSize(token: token) } catch {
          guard current == generation, ticket == selection else { return }
          if error as? APIError == .unauthorized {
            expire?()
            return
          }
          // Optional server configuration must not hide a readable local draft.
          maximum = nil
        }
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
    commands.update(value, context: commandContext(channelID))
    var record = OutgoingMessage(
      id: draft.id, channelID: channelID, rootID: draft.rootID,
      message: value, createdAt: draft.createdAt)
    record.fileIDs = fileIDs.isEmpty ? nil : fileIDs
    draft = record
    let current = generation
    isSaving = true
    guard let storage else {
      isSaving = false
      notice = "Draft is not saved. Keep this window open and retry saving."
      write = Task { false }
      drainingWrite = write
      return
    }
    let saving = storage.enqueueDraft(record)
    write = Task { [weak self] in
      let saved = await saving.value
      if saved {
        guard let self else { return true }
        guard current == generation else { return true }
        if draft == record {
          isSaving = false
          notice = nil
        }
        return true
      } else {
        guard let self else { return false }
        guard current == generation else { return false }
        if draft == record {
          isSaving = false
          notice = "Draft is not saved. Keep this window open and retry saving."
        }
        return false
      }
    }
    drainingWrite = write
  }

  public func flushDraft() async -> Bool {
    _ = await drainingWrite?.value
    if let storage { return await storage.flushDrafts() }
    return await drainingWrite?.value ?? true
  }

  public func cancelUpload() {
    uploadTicket = UUID()
    uploadTask?.cancel()
    uploadTask = nil
    clipboardTask?.cancel()
    clipboardTask = nil
    clipboardTicket = UUID()
    uploadProgress = nil
    uploadNotice = nil
  }

  public func pasteImage(_ data: Data) {
    guard !isBusy, !isLoading, uploadTask == nil, clipboardTask == nil else { return }
    let selected = selection
    let ticket = UUID()
    clipboardTicket = ticket
    clipboardTask = Task { [weak self] in
      guard let self else { return }
      defer { if ticket == clipboardTicket { clipboardTask = nil } }
      do {
        let url = try await attachments.clipboardImage(data)
        if selected == selection, ticket == clipboardTicket, !Task.isCancelled {
          upload([url], clipboard: true)
          await uploadTask?.value
        }
        await attachments.removeClipboardImage(url)
      } catch {
        if selected == selection, !Task.isCancelled {
          uploadNotice = "Clipboard image could not be prepared."
        }
      }
    }
  }

  public func removeAttachment(_ id: String) {
    guard !isBusy, !isLoading else { return }
    fileIDs.removeAll { $0 == id }
    updateText(text)
  }

  /// Uploads are sequential and explicitly started by the user. Failed sources remain theirs.
  public func upload(_ sources: [URL]) { upload(sources, clipboard: false) }

  private func upload(_ sources: [URL], clipboard: Bool) {
    guard clipboard || clipboardTask == nil else { return }
    guard !isBusy, !isLoading, uploadTask == nil, let channelID else { return }
    guard sources.count + fileIDs.count <= 10 else {
      uploadNotice = "Attach at most 10 files per message."
      return
    }
    let current = generation
    let selected = selection
    let ticket = UUID()
    uploadTicket = ticket
    uploadProgress = 0
    uploadNotice = nil
    uploadTask = Task { [weak self] in
      guard let self else { return }
      defer {
        if ticket == uploadTicket {
          uploadProgress = nil
          uploadTask = nil
        }
      }
      do {
        for source in sources {
          let scoped = source.startAccessingSecurityScopedResource()
          defer { if scoped { source.stopAccessingSecurityScopedResource() } }
          let file = try await attachments.upload(
            source, channelID: channelID,
            name: clipboard ? "Clipboard image.png" : nil
          ) {
            [weak self] value in
            Task { @MainActor [weak self] in
              guard let self, ticket == self.uploadTicket else { return }
              self.uploadProgress = value
            }
          }
          guard current == generation, selected == selection, ticket == uploadTicket else { return }
          fileIDs.append(file.id)
          updateText(text)
          guard await write?.value ?? false else { return }
        }
      } catch {
        guard current == generation, ticket == uploadTicket else { return }
        if !(error is CancellationError) {
          uploadNotice =
            error as? AttachmentFailure == .tooLarge
            ? "File exceeds the server or local 128 MiB limit."
            : "Upload failed. Choose or drop the file again to retry."
        }
      }
    }
  }

  public func send() async {
    if SlashCommand.isCommand(text) {
      await runCommand()
      return
    }
    if pending.count >= 190 {
      notice = "Resolve pending messages in this conversation before sending more."
      return
    }
    guard !isBusy, !isLoading, !isUploading, editing == nil,
      Self.validation(text, maximum: maximumLength, fileIDs: fileIDs) == nil,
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
      fileIDs = []
      write = nil
      await transmit(record, client: client, token: token, current: current)
    } catch {
      if current == generation { notice = "Could not save message. Nothing was submitted." }
    }
  }

  public func dismissCommandResponse() { commandResponse = nil }

  /// Follows the editor caret; `text` is the editor's own string, which can lead `self.text`.
  public func updateMentions(_ text: String, caret: Int) {
    mentions.update(
      text, caret: caret, channelID: isLoading || isBusy || editing != nil ? nil : channelID)
  }

  /// Replaces the typed `@term` and returns the caret after the mention, or nil when stale.
  @discardableResult
  public func acceptMention(_ suggestion: MentionSuggestion) -> Int? {
    guard mentions.input == text, let query = mentions.query,
      let result = query.replacing(in: text, with: suggestion.username)
    else { return nil }
    mentions.dismiss()
    updateText(result.text)
    return result.caret
  }

  private func commandContext(_ channelID: String) -> CommandSuggestionSession.Context? {
    guard let teamID = commandTeam?(channelID), !teamID.isEmpty else { return nil }
    return CommandSuggestionSession.Context(teamID: teamID, channelID: channelID, rootID: rootID)
  }

  /// Commands bypass the outgoing queue and are never retried: running twice can repeat effects.
  private func runCommand() async {
    guard !isBusy, !isLoading, !isUploading, editing == nil,
      Self.validation(text, maximum: maximumLength) == nil,
      let client, let token, let channelID
    else { return }
    guard fileIDs.isEmpty else {
      notice = "Remove attachments to run a slash command."
      return
    }
    let teamID = commandTeam?(channelID) ?? ""
    guard !teamID.isEmpty else {
      notice = "Slash commands need a team. Join a team to run them."
      return
    }
    let command = ExecuteCommand(
      command: text.trimmingCharacters(in: .whitespacesAndNewlines), channelID: channelID,
      teamID: teamID, rootID: rootID)
    isBusy = true
    commands.dismiss()
    commandResponse = nil
    let current = generation
    let selected = selection
    defer { if current == generation { isBusy = false } }
    guard await write?.value ?? true, current == generation else { return }
    do {
      let response = try await client.executeCommand(command, token: token)
      guard current == generation else { return }
      notice = nil
      commandResponse = response
      guard selected == selection else { return }
      isBusy = false
      updateText("")
    } catch {
      guard current == generation, !(error is CancellationError) else { return }
      switch error as? APIError {
      case .unauthorized?: expire?()
      case .http?, .forbidden?, .rateLimited?, .invalidConfiguration?:
        notice = "The server rejected the command. Check its name and arguments."
      default:
        notice = "No response from the server. The command may have run; check before retrying."
      }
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
      Self.validation(latest.message, maximum: maximumLength, fileIDs: latest.fileIDs ?? []) == nil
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
      let task = Task {
        try await client.createPost(
          CreatePost(
            channelID: record.channelID, message: record.message,
            rootID: record.rootID.isEmpty ? nil : record.rootID, correlationID: record.id,
            fileIDs: record.fileIDs),
          token: token)
      }
      submission = task
      defer { if current == generation { submission = nil } }
      post = try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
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
      if let failure = error as? APIError { notice = failure.recoveryMessage }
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

  /// Opens the newest own message in this conversation, as Up arrow does in an empty composer.
  /// Returns false when nothing editable exists, so the key keeps its normal behavior.
  @discardableResult
  public func beginEditingLatest(in posts: [MattermostPost]) -> Bool {
    guard !isBusy, editing == nil, let userID, let channelID else { return false }
    let post = posts.filter {
      $0.userID == userID && $0.channelID == channelID && !$0.isSystem && $0.deleteAt == 0
    }
    .max { $0.createAt < $1.createAt }
    guard let post else { return false }
    editing = post
    return true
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
