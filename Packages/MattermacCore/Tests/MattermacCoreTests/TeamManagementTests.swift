import Foundation
import Testing

@testable import MattermacCore

private actor TeamHTTP: HTTPTransport {
  private var responses: [(Int, String)]
  private(set) var requests: [URLRequest] = []

  init(_ responses: [(Int, String)]) { self.responses = responses }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    guard !responses.isEmpty else { throw APIError.transportFailed }
    let (status, json) = responses.removeFirst()
    return HTTPResponse(
      data: Data(json.utf8),
      response: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: [:])!)
  }
}

private func teamClient(_ transport: TeamHTTP) throws -> MattermostAPIClient {
  try MattermostAPIClient(
    server: MattermostServer("https://example.com/mattermost/"), transport: transport,
    sleep: { _ in }, log: { _ in })
}

private func body(_ request: URLRequest) throws -> [String: String] {
  try JSONDecoder().decode([String: String].self, from: #require(request.httpBody))
}

@Test func teamNamesFollowServerRules() {
  #expect(TeamName.isValid("ab"))
  #expect(TeamName.isValid("my-team-2"))
  #expect(!TeamName.isValid("a"))
  #expect(!TeamName.isValid("My-Team"))
  #expect(!TeamName.isValid("-team"))
  #expect(!TeamName.isValid("team-"))
  #expect(!TeamName.isValid("te--am"))
  #expect(!TeamName.isValid("admin"))
  #expect(!TeamName.isValid(String(repeating: "a", count: 65)))
}

@Test func teamNameSuggestionSlugsDisplayName() {
  #expect(TeamName.suggestion(from: "  Café Crew!! 2026 ") == "cafe-crew-2026")
  #expect(TeamName.suggestion(from: "Ünïcode — Team") == "unicode-team")
  #expect(TeamName.suggestion(from: "日本") == "")
  #expect(TeamName.suggestion(from: String(repeating: "ab ", count: 40)).count <= 64)
  #expect(!TeamName.suggestion(from: String(repeating: "a ", count: 40)).hasSuffix("-"))
}

@Test func teamMemberAdminComesFromSchemeOrRole() throws {
  let decoder = JSONDecoder()
  let scheme = try decoder.decode(
    TeamMemberRecord.self,
    from: Data(#"{"team_id":"t","user_id":"u","roles":"team_user","scheme_admin":true}"#.utf8))
  let role = try decoder.decode(
    TeamMemberRecord.self,
    from: Data(#"{"team_id":"t","user_id":"u","roles":"team_user team_admin"}"#.utf8))
  let plain = try decoder.decode(
    TeamMemberRecord.self, from: Data(#"{"team_id":"t","user_id":"u"}"#.utf8))
  #expect(scheme.isAdmin && role.isAdmin && !plain.isAdmin)
}

@Test func teamDecodesOptionalDetailsAndOpenState() throws {
  let decoder = JSONDecoder()
  let open = try decoder.decode(
    MattermostTeam.self,
    from: Data(
      #"{"id":"t","name":"n","display_name":"N","description":"About","type":"I","allow_open_invite":true}"#
        .utf8))
  #expect(open.teamDescription == "About" && open.isOpen)
  let legacy = try decoder.decode(
    MattermostTeam.self, from: Data(#"{"id":"t","name":"n","display_name":"N","type":"O"}"#.utf8))
  #expect(legacy.isOpen && legacy.teamDescription == nil)
  let minimal = MattermostTeam(id: "t", name: "n", displayName: "N")
  #expect(!minimal.isOpen)
}

@Test func teamRequestsUseExpectedMethodsPathsAndBodies() async throws {
  let team = #"{"id":"t1","name":"crew","display_name":"Crew","type":"O"}"#
  let transport = TeamHTTP([
    (
      200,
      #"[{"team_id":"t1","user_id":"me","roles":"team_admin"},{"team_id":"t2","user_id":"me","delete_at":5}]"#
    ),
    (200, "[\(team)]"),
    (201, #"{"team_id":"t1","user_id":"me"}"#),
    (200, #"{"status":"OK"}"#),
    (200, #"{"id":"t1","name":"crew","display_name":"Renamed","description":"D"}"#),
    (201, team),
  ])
  let api = try teamClient(transport)
  let token = try SessionToken("syntheticToken")
  let members = try await api.ownTeamMembers(token: token)
  #expect(members.map(\.teamID) == ["t1"])
  #expect(try await api.listTeams(page: 1, token: token).map(\.id) == ["t1"])
  try await api.joinTeam(teamID: "t1", userID: "me", token: token)
  try await api.leaveTeam(teamID: "t1", userID: "me", token: token)
  let patched = try await api.patchTeam(
    teamID: "t1", displayName: " Renamed ", description: "D", allowOpenInvite: false,
    token: token)
  #expect(patched.displayName == "Renamed")
  let created = try await api.createTeam(
    name: "crew", displayName: "Crew", isOpen: true, token: token)
  #expect(created.id == "t1")

  let requests = await transport.requests
  #expect(requests.map(\.httpMethod) == ["GET", "GET", "POST", "DELETE", "PUT", "POST"])
  #expect(
    requests.map { $0.url?.path }
      == [
        "/mattermost/api/v4/users/me/teams/members", "/mattermost/api/v4/teams",
        "/mattermost/api/v4/teams/t1/members", "/mattermost/api/v4/teams/t1/members/me",
        "/mattermost/api/v4/teams/t1/patch", "/mattermost/api/v4/teams",
      ])
  #expect(requests[1].url?.query == "page=1&per_page=200")
  #expect(try body(requests[2]) == ["team_id": "t1", "user_id": "me"])
  let patch =
    try JSONSerialization.jsonObject(with: #require(requests[4].httpBody))
    as? [String: Any]
  #expect(patch?["display_name"] as? String == "Renamed")
  #expect(patch?["description"] as? String == "D")
  #expect(patch?["allow_open_invite"] as? Bool == false)
  #expect(try body(requests[5]) == ["name": "crew", "display_name": "Crew", "type": "O"])
}

@Test func teamRequestsRejectInvalidInputBeforeSending() async throws {
  let transport = TeamHTTP([])
  let api = try teamClient(transport)
  let token = try SessionToken("syntheticToken")
  await #expect(throws: APIError.invalidConfiguration) {
    try await api.createTeam(name: "Bad Name", displayName: "X", isOpen: true, token: token)
  }
  await #expect(throws: APIError.invalidConfiguration) {
    try await api.patchTeam(
      teamID: "t", displayName: "  ", description: "", allowOpenInvite: true, token: token)
  }
  await #expect(throws: APIError.invalidConfiguration) {
    try await api.patchTeam(
      teamID: "t", displayName: "ok", description: String(repeating: "d", count: 256),
      allowOpenInvite: true, token: token)
  }
  await #expect(throws: APIError.invalidConfiguration) {
    try await api.leaveTeam(teamID: "", userID: "me", token: token)
  }
  #expect(await transport.requests.isEmpty)
}

@Test func createdTeamMustMatchRequestedName() async throws {
  let transport = TeamHTTP([(201, #"{"id":"t","name":"other","display_name":"X"}"#)])
  let api = try teamClient(transport)
  await #expect(throws: APIError.decodingFailed) {
    try await api.createTeam(
      name: "crew", displayName: "Crew", isOpen: false, token: SessionToken("syntheticToken"))
  }
}

@Test func joinableTeamsExcludeJoinedInviteOnlyAndDuplicates() {
  let joined = [MattermostTeam(id: "a", name: "a", displayName: "A", type: "O")]
  let visible = [
    MattermostTeam(id: "a", name: "a", displayName: "A", type: "O"),
    MattermostTeam(id: "c", name: "c", displayName: "charlie", type: "O"),
    MattermostTeam(id: "b", name: "b", displayName: "Bravo", type: "O"),
    MattermostTeam(id: "b", name: "b", displayName: "Bravo", type: "O"),
    MattermostTeam(id: "i", name: "i", displayName: "Invite", type: "I", allowOpenInvite: false),
  ]
  #expect(TeamSettingsSession.joinable(visible, joined: joined).map(\.id) == ["b", "c"])
}
