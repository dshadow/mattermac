import Foundation
import Observation

/// App-wide account lifecycle. A paused or cleared account cannot accept new writes.
@MainActor @Observable public final class AccountPersistence: AccountSessionData {
  public private(set) var cache: CacheRepository?
  public private(set) var files: AppOwnedFileCache?
  public private(set) var notice: String?
  public private(set) var usage: StoreUsage?
  public private(set) var retentionDays: Int
  private let root: URL
  private let preferences: UserDefaults
  private var account: SessionAccount?
  private var outgoing: OutgoingRepository?
  private var unsent = true
  private var outgoingRevision: UInt64 = 0
  private var paused = true
  private var generation = UUID()
  private var pendingDrafts: [UUID: OutgoingMessage] = [:]
  private var draftWrite: Task<Bool, Never>?

  public init(root: URL? = nil, preferences: UserDefaults = .standard) {
    self.root =
      root
      ?? URL.applicationSupportDirectory.appendingPathComponent(
        "Mattermac/Accounts", isDirectory: true)
    self.preferences = preferences
    let days = preferences.integer(forKey: "cacheRetentionDays")
    retentionDays = days > 0 ? min(days, 365) : 30
  }

  public func hasUnsentContent(for account: SessionAccount) -> Bool {
    self.account == account ? unsent : true
  }

  public func pause(for account: SessionAccount) {
    guard self.account == account else { return }
    paused = true
    generation = UUID()
  }

  public func reconcile(for account: SessionAccount) async throws {
    generation = UUID()
    let current = generation
    paused = true
    unsent = true
    _ = await draftWrite?.value
    guard current == generation else { throw AuthenticationError.staleSession }
    // Switching accounts cannot discard edits that failed to reach disk.
    guard self.account == account || pendingDrafts.isEmpty else {
      throw PersistenceError.unavailable
    }
    if self.account != account || cache == nil || outgoing == nil {
      try await cache?.persistence.close()
      try await outgoing?.persistence.close()
      cache = nil
      outgoing = nil
      self.account = account
      let directory = PersistenceController.accountDirectory(root: root, account: account)
      files = AppOwnedFileCache(directory: directory.appendingPathComponent("Attachments"))
      let durable = PersistenceController(
        directory: directory.appendingPathComponent("Outgoing"), durable: true)
      // Never rebuild this store. Migration/write errors preserve the original files and block login.
      try await durable.open()
      outgoing = OutgoingRepository(durable)
      let disposable = PersistenceController(directory: directory.appendingPathComponent("Cache"))
      do {
        try await disposable.open()
        cache = CacheRepository(disposable)
      } catch {
        try await disposable.close(removeFiles: true)
        let rebuilt = PersistenceController(directory: directory.appendingPathComponent("Cache"))
        try await rebuilt.open()
        cache = CacheRepository(rebuilt)
        notice = "Local message cache was rebuilt. Drafts and pending messages were preserved."
      }
    }
    guard current == generation else { throw AuthenticationError.staleSession }
    if let outgoing {
      for record in Array(pendingDrafts.values) {
        try await Self.persistDraft(record, writer: outgoing)
        guard current == generation else { throw AuthenticationError.staleSession }
        if pendingDrafts[record.id] == record { pendingDrafts[record.id] = nil }
      }
    }
    guard pendingDrafts.isEmpty else { throw PersistenceError.unavailable }
    unsent = try await outgoing?.hasUnsentContent() ?? true
    // Only draft saves replay here. Network submissions never replay during activation.
    try await cache?.evict(retentionDays: retentionDays)
    guard current == generation else { throw AuthenticationError.staleSession }
    paused = false
  }

  public func saveOutgoing(_ message: OutgoingMessage) async throws {
    guard !paused, let outgoing else { throw PersistenceError.closed }
    // Conservative while saving: logout must never skip confirmation during an in-flight write.
    unsent = true
    outgoingRevision &+= 1
    try await outgoing.save(message)
  }

  /// Capture the original account handle before yielding. Session expiry may pause new work,
  /// but a draft edit already accepted by the UI must finish saving to its original store.
  func enqueueDraft(_ record: OutgoingMessage) -> Task<Bool, Never> {
    unsent = true
    outgoingRevision &+= 1
    pendingDrafts[record.id] = record
    let writer = paused ? nil : outgoing
    let previous = draftWrite
    let current = generation
    let task = Task { [self] in
      _ = await previous?.value
      do {
        guard let writer else { throw PersistenceError.closed }
        try await Self.persistDraft(record, writer: writer)
        if pendingDrafts[record.id] == record { pendingDrafts[record.id] = nil }
        if current == generation, record.message.isEmpty, (record.fileIDs ?? []).isEmpty {
          await refreshOutgoingStatus()
        }
        return true
      } catch { return false }
    }
    draftWrite = task
    return task
  }

  private static func persistDraft(_ record: OutgoingMessage, writer: OutgoingRepository)
    async throws
  {
    if record.message.isEmpty && (record.fileIDs ?? []).isEmpty {
      try await writer.remove(id: record.id)
    } else {
      try await writer.save(record)
    }
  }

  func flushDrafts() async -> Bool {
    _ = await draftWrite?.value
    return pendingDrafts.isEmpty
  }

  func refreshOutgoingStatus() async {
    guard !paused, let outgoing else { return }
    let current = generation
    let revision = outgoingRevision
    let remaining = (try? await outgoing.hasUnsentContent()) ?? true
    guard current == generation, revision == outgoingRevision else { return }
    unsent = remaining || !pendingDrafts.isEmpty
  }

  public func outgoingMessages() async throws -> [OutgoingMessage] {
    guard !paused, let outgoing else { throw PersistenceError.closed }
    return try await outgoing.messages()
  }

  public func outgoingMessages(channelID: String, rootID: String = "") async throws
    -> [OutgoingMessage]
  {
    guard !paused, let outgoing else { throw PersistenceError.closed }
    return try await outgoing.channelMessages(channelID, rootID: rootID)
  }

  public func removeOutgoing(id: UUID) async throws {
    guard !paused, let outgoing else { throw PersistenceError.closed }
    let current = generation
    outgoingRevision &+= 1
    let revision = outgoingRevision
    try await outgoing.remove(id: id)
    let remaining = try await outgoing.hasUnsentContent()
    guard current == generation else { throw AuthenticationError.staleSession }
    if revision == outgoingRevision { unsent = remaining || !pendingDrafts.isEmpty }
  }

  public func clear(for account: SessionAccount) async throws {
    pause(for: account)
    if self.account == account {
      _ = await draftWrite?.value
      try await files?.close()
      try await cache?.persistence.close(removeFiles: true)
      try await outgoing?.persistence.close(removeFiles: true)
      cache = nil
      files = nil
      outgoing = nil
      self.account = nil
      unsent = false
      pendingDrafts = [:]
      draftWrite = nil
    }
    let directory = PersistenceController.accountDirectory(root: root, account: account)
    try await Task.detached {
      if FileManager.default.fileExists(atPath: directory.path) {
        try FileManager.default.removeItem(at: directory)
      }
    }.value
    usage = nil
    notice = nil
  }

  /// Only disposable cache is rebuilt. The outgoing store is neither copied nor modified.
  public func rebuildCache() async throws {
    guard !paused, let account else { throw PersistenceError.closed }
    let current = generation
    try await cache?.persistence.close(removeFiles: true)
    let directory = PersistenceController.accountDirectory(root: root, account: account)
    let rebuilt = PersistenceController(directory: directory.appendingPathComponent("Cache"))
    try await rebuilt.open()
    guard current == generation, !paused else {
      try await rebuilt.close()
      throw AuthenticationError.staleSession
    }
    cache = CacheRepository(rebuilt)
    // A far-future clock expires every attachment except protected uploads and live transfers.
    try await files?.evict(retentionDays: 1, now: .distantFuture)
    usage = try await rebuilt.usage()
    notice = "Local message cache was rebuilt. Drafts and pending messages were preserved."
  }

  public func updateRetention(days: Int, activeChannelID: String?) async {
    retentionDays = max(1, min(days, 365))
    preferences.set(retentionDays, forKey: "cacheRetentionDays")
    await maintain(activeChannelID: activeChannelID)
  }

  public func invalidatePermissions() async throws {
    guard !paused, let account else { throw PersistenceError.closed }
    try await cache?.invalidateMemberships()
    try await files?.close()
    let directory = PersistenceController.accountDirectory(root: root, account: account)
    files = AppOwnedFileCache(directory: directory.appendingPathComponent("Attachments"))
  }

  public func maintain(activeChannelID: String?) async {
    guard !paused, let cache else { return }
    do {
      try await cache.evict(retentionDays: retentionDays, activeChannelID: activeChannelID)
      try await files?.evict(retentionDays: retentionDays)
      usage = try await cache.persistence.usage()
    } catch {
      notice = "Local cache maintenance failed. Your drafts are preserved."
    }
  }
}
