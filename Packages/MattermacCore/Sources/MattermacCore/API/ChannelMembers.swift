import Foundation

public struct ChannelMemberRecord: Decodable, Sendable, Equatable {
  public let channelID: String
  public let userID: String
  public var roles: String = ""
  public var schemeAdmin: Bool? = nil

  enum CodingKeys: String, CodingKey {
    case channelID = "channel_id"
    case userID = "user_id"
    case roles
    case schemeAdmin = "scheme_admin"
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    channelID = try container.decode(String.self, forKey: .channelID)
    userID = try container.decode(String.self, forKey: .userID)
    roles = try container.decodeIfPresent(String.self, forKey: .roles) ?? ""
    schemeAdmin = try container.decodeIfPresent(Bool.self, forKey: .schemeAdmin)
  }

  /// The server grants channel admin through either the scheme flag or an explicit role,
  /// so a false scheme flag must not hide an explicit `channel_admin` role.
  public var isAdmin: Bool {
    schemeAdmin == true || roles.split(separator: " ").contains("channel_admin")
  }
}

struct ChannelMemberAddition: Encodable {
  let userID: String
  enum CodingKeys: String, CodingKey { case userID = "user_id" }
}

struct ChannelSchemeRoles: Encodable {
  let schemeAdmin: Bool
  let schemeUser = true
  enum CodingKeys: String, CodingKey {
    case schemeAdmin = "scheme_admin"
    case schemeUser = "scheme_user"
  }
}

extension MattermostAPIClient {
  public static let channelMembersPageSize = 200

  public func channelMembers(channelID: String, page: Int, token: SessionToken) async throws
    -> [ChannelMemberRecord]
  {
    guard !channelID.isEmpty, page >= 0 else { throw APIError.invalidConfiguration }
    let perPage = Self.channelMembersPageSize
    let members: [ChannelMemberRecord] = try decode(
      await send(
        .channelMembers, path: ["channels", channelID, "members"],
        query: [
          URLQueryItem(name: "page", value: String(page)),
          URLQueryItem(name: "per_page", value: String(perPage)),
        ], token: token))
    guard members.count <= perPage else { throw APIError.decodingFailed }
    return members
  }

  public func addChannelMember(channelID: String, userID: String, token: SessionToken)
    async throws
  {
    guard !channelID.isEmpty, !userID.isEmpty else { throw APIError.invalidConfiguration }
    _ = try await send(
      .addChannelMember, path: ["channels", channelID, "members"], token: token,
      body: encode(ChannelMemberAddition(userID: userID)))
  }

  public func removeChannelMember(channelID: String, userID: String, token: SessionToken)
    async throws
  {
    guard !channelID.isEmpty, !userID.isEmpty else { throw APIError.invalidConfiguration }
    _ = try await send(
      .removeChannelMember, path: ["channels", channelID, "members", userID], token: token)
  }

  public func setChannelAdmin(
    _ admin: Bool, channelID: String, userID: String, token: SessionToken
  ) async throws {
    guard !channelID.isEmpty, !userID.isEmpty else { throw APIError.invalidConfiguration }
    _ = try await send(
      .updateChannelMemberRoles,
      path: ["channels", channelID, "members", userID, "schemeRoles"], token: token,
      body: encode(ChannelSchemeRoles(schemeAdmin: admin)))
  }
}

struct ChannelPatch: Encodable {
  let displayName: String
  let header: String
  enum CodingKeys: String, CodingKey {
    case displayName = "display_name"
    case header
  }
}

struct ChannelPrivacy: Encodable {
  let privacy: String
}

extension MattermostAPIClient {
  /// Mattermost limits display names to 64 characters and headers to 1024.
  public static let channelDisplayNameLimit = 64
  public static let channelHeaderLimit = 1024

  public func ownChannelMember(channelID: String, token: SessionToken) async throws
    -> ChannelMemberRecord
  {
    guard !channelID.isEmpty else { throw APIError.invalidConfiguration }
    return try decode(
      await send(
        .channelMember, path: ["channels", channelID, "members", "me"], token: token))
  }

  public func patchChannel(
    channelID: String, displayName: String, header: String, token: SessionToken
  ) async throws -> MattermostChannel {
    let displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !channelID.isEmpty, !displayName.isEmpty,
      displayName.count <= Self.channelDisplayNameLimit, header.count <= Self.channelHeaderLimit
    else { throw APIError.invalidConfiguration }
    let channel: MattermostChannel = try decode(
      await send(
        .patchChannel, path: ["channels", channelID, "patch"], token: token,
        body: encode(ChannelPatch(displayName: displayName, header: header))))
    guard channel.id == channelID else { throw APIError.decodingFailed }
    return channel
  }

  public func setChannelPrivate(_ isPrivate: Bool, channelID: String, token: SessionToken)
    async throws -> MattermostChannel
  {
    guard !channelID.isEmpty else { throw APIError.invalidConfiguration }
    let channel: MattermostChannel = try decode(
      await send(
        .updateChannelPrivacy, path: ["channels", channelID, "privacy"], token: token,
        body: encode(ChannelPrivacy(privacy: isPrivate ? "P" : "O"))))
    guard channel.id == channelID else { throw APIError.decodingFailed }
    return channel
  }
}
