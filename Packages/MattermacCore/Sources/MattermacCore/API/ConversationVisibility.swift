import Foundation

struct ConversationPreference: Codable, Sendable {
  let userID: String
  let category: String
  let name: String
  let value: String

  enum CodingKeys: String, CodingKey {
    case userID = "user_id"
    case category, name, value
  }

  static func key(for channel: MattermostChannel, userID: String) throws -> (String, String) {
    switch channel.type {
    case "D":
      guard
        let peer = channel.name.components(separatedBy: "__")
          .first(where: { !$0.isEmpty && $0 != userID })
      else { throw APIError.invalidConfiguration }
      return ("direct_channel_show", peer)
    case "G": return ("group_channel_show", channel.id)
    default: throw APIError.invalidConfiguration
    }
  }
}

extension MattermostAPIClient {
  public func leaveChannel(channelID: String, userID: String, token: SessionToken) async throws {
    _ = try await send(
      .leaveChannel, path: ["channels", channelID, "members", userID], token: token)
  }

  /// Muted channels count only mentions as unread, matching the official clients.
  /// The server merges these props into the member's existing notify_props.
  public func setChannelMuted(
    _ muted: Bool, channelID: String, userID: String, token: SessionToken
  ) async throws {
    guard !channelID.isEmpty, !userID.isEmpty else { throw APIError.invalidConfiguration }
    _ = try await send(
      .updateChannelNotifyProps, path: ["channels", channelID, "members", userID, "notify_props"],
      token: token, body: encode(["mark_unread": muted ? "mention" : "all"]))
  }

  public func setConversationVisible(
    _ visible: Bool, channel: MattermostChannel, userID: String, token: SessionToken
  ) async throws {
    let (category, name) = try ConversationPreference.key(for: channel, userID: userID)
    let preference = ConversationPreference(
      userID: userID, category: category, name: name, value: visible ? "true" : "false")
    _ = try await send(
      .savePreferences, path: ["users", userID, "preferences"], token: token,
      body: encode([preference]))
  }

  public func sidebarChannels(userID: String, token: SessionToken) async throws
    -> [MattermostChannel]
  {
    let channels = try await allChannels(token: token)
    let preferences: [ConversationPreference] = try decode(
      await send(.preferences, path: ["users", userID, "preferences"], token: token))
    let hidden = Set(
      preferences.filter {
        $0.userID == userID && $0.value == "false"
          && ["direct_channel_show", "group_channel_show"].contains($0.category)
      }.map { $0.category + ":" + $0.name })
    return channels.filter { channel in
      guard let (category, name) = try? ConversationPreference.key(for: channel, userID: userID)
      else { return true }
      return !hidden.contains(category + ":" + name)
    }
  }
}
