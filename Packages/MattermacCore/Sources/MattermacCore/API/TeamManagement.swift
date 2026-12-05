import Foundation

/// This account's membership in one team.
public struct TeamMemberRecord: Decodable, Sendable, Equatable {
  public let teamID: String
  public let userID: String
  public var roles: String = ""
  public var schemeAdmin: Bool? = nil
  public var deleteAt: Int64? = nil

  enum CodingKeys: String, CodingKey {
    case teamID = "team_id"
    case userID = "user_id"
    case roles
    case schemeAdmin = "scheme_admin"
    case deleteAt = "delete_at"
  }

  public init(teamID: String, userID: String, roles: String = "", schemeAdmin: Bool? = nil) {
    self.teamID = teamID
    self.userID = userID
    self.roles = roles
    self.schemeAdmin = schemeAdmin
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    teamID = try container.decode(String.self, forKey: .teamID)
    userID = try container.decode(String.self, forKey: .userID)
    roles = try container.decodeIfPresent(String.self, forKey: .roles) ?? ""
    schemeAdmin = try container.decodeIfPresent(Bool.self, forKey: .schemeAdmin)
    deleteAt = try container.decodeIfPresent(Int64.self, forKey: .deleteAt)
  }

  /// Either the scheme flag or an explicit `team_admin` role grants team admin.
  public var isAdmin: Bool {
    schemeAdmin == true || roles.split(separator: " ").contains("team_admin")
  }
}

/// Team URL names follow the server's rules; display names and descriptions are free text.
public enum TeamName {
  public static let nameLength = 2...64
  public static let displayNameLimit = 64
  public static let descriptionLimit = 255
  /// Names the server reserves for its own routes.
  static let reserved: Set<String> = [
    "admin", "api", "channel", "claim", "error", "files", "help", "landing", "login", "mfa",
    "oauth", "plug", "plugins", "post", "signup", "boards", "playbooks",
  ]

  public static func isValid(_ name: String) -> Bool {
    nameLength.contains(name.count) && !reserved.contains(name)
      && name.range(of: #"^[a-z0-9]+(-[a-z0-9]+)*$"#, options: .regularExpression) != nil
  }

  /// A URL name suggested from a display name: lowercase ASCII letters, digits and single
  /// hyphens. Returns an empty string when nothing usable remains.
  public static func suggestion(from displayName: String) -> String {
    let folded = displayName.folding(
      options: [.diacriticInsensitive, .caseInsensitive], locale: nil
    )
    .lowercased()
    var result = ""
    for scalar in folded.unicodeScalars {
      if ("a"..."z").contains(scalar) || ("0"..."9").contains(scalar) {
        result.unicodeScalars.append(scalar)
      } else if !result.isEmpty, !result.hasSuffix("-") {
        result.append("-")
      }
    }
    while result.hasSuffix("-") { result.removeLast() }
    return String(result.prefix(nameLength.upperBound))
      .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
  }
}

struct TeamMemberAddition: Encodable {
  let teamID: String
  let userID: String
  enum CodingKeys: String, CodingKey {
    case teamID = "team_id"
    case userID = "user_id"
  }
}

struct TeamPatch: Encodable {
  let displayName: String
  let description: String
  let allowOpenInvite: Bool
  enum CodingKeys: String, CodingKey {
    case displayName = "display_name"
    case description
    case allowOpenInvite = "allow_open_invite"
  }
}

struct TeamCreation: Encodable {
  let name: String
  let displayName: String
  let type: String
  enum CodingKeys: String, CodingKey {
    case name
    case displayName = "display_name"
    case type
  }
}

extension MattermostAPIClient {
  public static let teamsPageSize = 200

  /// Memberships across all of this account's teams, including roles.
  public func ownTeamMembers(token: SessionToken) async throws -> [TeamMemberRecord] {
    let members: [TeamMemberRecord] = try decode(
      await send(.teamMembers, path: ["users", "me", "teams", "members"], token: token))
    guard members.count <= 10_000 else { throw APIError.decodingFailed }
    return members.filter { ($0.deleteAt ?? 0) == 0 }
  }

  /// One page of teams this account may see. For most users that is open teams only.
  public func listTeams(page: Int, token: SessionToken) async throws -> [MattermostTeam] {
    guard page >= 0 else { throw APIError.invalidConfiguration }
    let teams: [MattermostTeam]? = try decode(
      await send(
        .listTeams, path: ["teams"],
        query: [
          URLQueryItem(name: "page", value: String(page)),
          URLQueryItem(name: "per_page", value: String(Self.teamsPageSize)),
        ], token: token))
    guard (teams?.count ?? 0) <= Self.teamsPageSize else { throw APIError.decodingFailed }
    return teams ?? []
  }

  public func joinTeam(teamID: String, userID: String, token: SessionToken) async throws {
    guard !teamID.isEmpty, !userID.isEmpty else { throw APIError.invalidConfiguration }
    _ = try await send(
      .joinTeam, path: ["teams", teamID, "members"], token: token,
      body: encode(TeamMemberAddition(teamID: teamID, userID: userID)))
  }

  public func leaveTeam(teamID: String, userID: String, token: SessionToken) async throws {
    guard !teamID.isEmpty, !userID.isEmpty else { throw APIError.invalidConfiguration }
    _ = try await send(.leaveTeam, path: ["teams", teamID, "members", userID], token: token)
  }

  public func patchTeam(
    teamID: String, displayName: String, description: String, allowOpenInvite: Bool,
    token: SessionToken
  ) async throws -> MattermostTeam {
    let displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !teamID.isEmpty, !displayName.isEmpty,
      displayName.count <= TeamName.displayNameLimit,
      description.count <= TeamName.descriptionLimit
    else { throw APIError.invalidConfiguration }
    let team: MattermostTeam = try decode(
      await send(
        .patchTeam, path: ["teams", teamID, "patch"], token: token,
        body: encode(
          TeamPatch(
            displayName: displayName, description: description,
            allowOpenInvite: allowOpenInvite))))
    guard team.id == teamID else { throw APIError.decodingFailed }
    return team
  }

  /// `isOpen` creates an open team anyone on the server may join; otherwise invite-only.
  public func createTeam(
    name: String, displayName: String, isOpen: Bool, token: SessionToken
  ) async throws -> MattermostTeam {
    let displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard TeamName.isValid(name), !displayName.isEmpty,
      displayName.count <= TeamName.displayNameLimit
    else { throw APIError.invalidConfiguration }
    let team: MattermostTeam = try decode(
      await send(
        .createTeam, path: ["teams"], token: token,
        body: encode(
          TeamCreation(name: name, displayName: displayName, type: isOpen ? "O" : "I"))))
    guard !team.id.isEmpty, team.name == name else { throw APIError.decodingFailed }
    return team
  }
}
