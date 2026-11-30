import Foundation
import Observation

/// The signed-in user's availability and custom status. Writes are confirmed by the server;
/// socket `status_change` events update availability for changes made in other clients.
@MainActor @Observable public final class StatusSession {
  public private(set) var availability: UserAvailability?
  public private(set) var dndEnds: Date?
  public private(set) var customStatus: CustomStatus?
  public private(set) var isSaving = false
  public private(set) var notice: String?
  private var client: MattermostAPIClient?
  private var token: SessionToken?
  private var userID: String?
  private var generation = UUID()
  private var loader: Task<Void, Never>?
  private var expiry: Task<Void, Never>?
  private var expire: (@MainActor () -> Void)?
  private let now: @Sendable () -> Date

  public init(now: @escaping @Sendable () -> Date = { Date() }) {
    self.now = now
  }

  func start(
    client: MattermostAPIClient, credential: SessionCredential,
    expire: @escaping @MainActor () -> Void
  ) {
    stop()
    self.client = client
    token = try? credential.token
    userID = credential.userID
    self.expire = expire
  }

  func stop() {
    generation = UUID()
    loader?.cancel()
    loader = nil
    expiry?.cancel()
    expiry = nil
    client = nil
    token = nil
    userID = nil
    expire = nil
    availability = nil
    dndEnds = nil
    customStatus = nil
    isSaving = false
    notice = nil
  }

  /// Custom status that is still current; expired values are hidden even before the server
  /// clears them.
  public var visibleCustomStatus: CustomStatus? {
    customStatus.flatMap { $0.isExpired(now: now()) ? nil : $0 }
  }

  /// Reloads both values from the server. Called on connect and on own `user_updated`.
  func refresh() {
    guard let client, let token, let userID else { return }
    let current = generation
    loader?.cancel()
    loader = Task { [weak self] in
      do {
        async let record = client.userStatus(userID: userID, token: token)
        async let custom = client.customStatus(token: token)
        let (loadedRecord, loadedCustom) = try await (record, custom)
        guard let self, self.generation == current, !Task.isCancelled else { return }
        self.apply(loadedRecord)
        self.setCustom(loadedCustom)
      } catch {
        guard let self, self.generation == current else { return }
        if error as? APIError == .unauthorized { self.expire?() }
      }
    }
  }

  /// Socket presence for the signed-in user; other users are ignored.
  func observe(userID changed: String?, status: String?) {
    guard let changed, changed == userID, let status,
      let value = UserAvailability(rawValue: status)
    else { return }
    if value != availability {
      availability = value
      if value != .dnd { dndEnds = nil }
    }
  }

  func observeProfileChange(userID changed: String?) {
    guard changed == nil || changed == userID else { return }
    refresh()
  }

  public func setAvailability(_ value: UserAvailability, dndEnds ends: Date? = nil) async {
    guard !isSaving, let client, let token, let userID else { return }
    let current = generation
    isSaving = true
    notice = nil
    defer { if generation == current { isSaving = false } }
    do {
      let record = try await client.setStatus(
        value, userID: userID, dndEnds: value == .dnd ? ends : nil, token: token)
      guard generation == current else { return }
      apply(record)
      // Older servers ignore dnd_end_time; keep the requested end locally for display only.
      if value == .dnd, dndEnds == nil, let ends { dndEnds = ends }
    } catch {
      fail(error, current: current, message: "Your status could not be changed. Try again.")
    }
  }

  public func setCustomStatus(_ status: CustomStatus) async {
    guard !isSaving, !status.isEmpty, !status.isExpired(now: now()), let client, let token,
      let userID
    else { return }
    let current = generation
    isSaving = true
    notice = nil
    defer { if generation == current { isSaving = false } }
    do {
      try await client.setCustomStatus(status, userID: userID, token: token)
      guard generation == current else { return }
      setCustom(status)
    } catch {
      fail(error, current: current, message: "Your custom status could not be saved. Try again.")
    }
  }

  public func clearCustomStatus() async {
    guard !isSaving, let client, let token, let userID else { return }
    let current = generation
    isSaving = true
    notice = nil
    defer { if generation == current { isSaving = false } }
    do {
      try await client.clearCustomStatus(userID: userID, token: token)
      guard generation == current else { return }
      setCustom(nil)
    } catch {
      fail(error, current: current, message: "Your custom status could not be cleared. Try again.")
    }
  }

  private func apply(_ record: UserStatusRecord) {
    availability = UserAvailability(rawValue: record.status)
    dndEnds = record.dndEnds
  }

  /// Hides the status at its expiry time; the server clears its own copy independently.
  private func setCustom(_ status: CustomStatus?) {
    expiry?.cancel()
    expiry = nil
    customStatus = status.flatMap { $0.isExpired(now: now()) ? nil : $0 }
    guard let ends = customStatus?.expiresAt else { return }
    let current = generation
    let delay = max(0, ends.timeIntervalSince(now()))
    expiry = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(delay)) } catch { return }
      guard let self, self.generation == current, self.customStatus?.expiresAt == ends else {
        return
      }
      self.customStatus = nil
      self.expiry = nil
    }
  }

  private func fail(_ error: any Error, current: UUID, message: String) {
    guard generation == current else { return }
    if error as? APIError == .unauthorized {
      expire?()
    } else {
      notice = message
    }
  }
}
