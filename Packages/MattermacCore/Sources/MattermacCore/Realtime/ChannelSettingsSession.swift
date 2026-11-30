import Foundation
import Observation

/// Channel settings exist only while the settings sheet is open. Saves publish the server's
/// returned channel; session fences reject late responses for a previous channel or account.
@MainActor @Observable public final class ChannelSettingsSession {
  public private(set) var channelID: String?
  /// Channel or system admin. The server stays authoritative and may still refuse a change.
  public private(set) var canManage = false
  public private(set) var isLoading = false
  public private(set) var isSaving = false
  public private(set) var message: String?
  private var client: MattermostAPIClient?
  private var credential: SessionCredential?
  private var generation = UUID()
  private var publish: (@MainActor (MattermostChannel) async -> Void)?
  private var expire: (@MainActor () -> Void)?

  public init() {}

  func start(
    client: MattermostAPIClient, credential: SessionCredential,
    publish: @escaping @MainActor (MattermostChannel) async -> Void,
    expire: @escaping @MainActor () -> Void
  ) {
    stop()
    self.client = client
    self.credential = credential
    self.publish = publish
    self.expire = expire
  }

  func stop() {
    close()
    client = nil
    credential = nil
    publish = nil
    expire = nil
  }

  public func close() {
    generation = UUID()
    channelID = nil
    canManage = false
    isLoading = false
    isSaving = false
    message = nil
  }

  public func load(channelID id: String) async {
    close()
    guard !id.isEmpty, let client, let credential else { return }
    channelID = id
    let current = generation
    isLoading = true
    defer { if current == generation { isLoading = false } }
    do {
      let member = try await client.ownChannelMember(channelID: id, token: credential.token)
      guard current == generation, !Task.isCancelled else { return }
      if member.isAdmin {
        canManage = true
        return
      }
      let user = try await client.currentUser(token: credential.token)
      guard current == generation, !Task.isCancelled else { return }
      canManage = Self.isSystemAdmin(user)
    } catch {
      guard current == generation, !Task.isCancelled else { return }
      handle(error, fallback: "Could not check your channel permissions.")
    }
  }

  static func isSystemAdmin(_ user: MattermostUser) -> Bool {
    (user.roles ?? "").split(separator: " ").contains("system_admin")
  }

  /// Sends only what changed. Returns true when every requested change was accepted.
  public func save(
    _ channel: MattermostChannel, displayName: String, header: String, isPrivate: Bool
  ) async -> Bool {
    guard !isSaving, channel.id == channelID, let client, let credential, let publish else {
      return false
    }
    let current = generation
    isSaving = true
    message = nil
    defer { if current == generation { isSaving = false } }
    let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else {
      message = "Channel name cannot be empty."
      return false
    }
    guard name.count <= MattermostAPIClient.channelDisplayNameLimit else {
      message =
        "Channel name must be at most \(MattermostAPIClient.channelDisplayNameLimit) characters."
      return false
    }
    guard header.count <= MattermostAPIClient.channelHeaderLimit else {
      message = "Header must be at most \(MattermostAPIClient.channelHeaderLimit) characters."
      return false
    }
    do {
      if name != channel.displayName || header != (channel.header ?? "") {
        let updated = try await client.patchChannel(
          channelID: channel.id, displayName: name, header: header, token: credential.token)
        guard current == generation else { return false }
        await publish(updated)
      }
      if isPrivate != (channel.type == "P") {
        guard canManage else {
          message = "Only channel admins can change channel privacy."
          return false
        }
        let updated = try await client.setChannelPrivate(
          isPrivate, channelID: channel.id, token: credential.token)
        guard current == generation else { return false }
        await publish(updated)
      }
      return true
    } catch {
      guard current == generation else { return false }
      handle(error, fallback: "Could not save channel settings. Try again.")
      return false
    }
  }

  private func handle(_ error: any Error, fallback: String) {
    if error as? APIError == .unauthorized {
      expire?()
    } else if error as? APIError == .forbidden {
      message = "Your server does not permit this change."
    } else {
      message = fallback
    }
  }
}
