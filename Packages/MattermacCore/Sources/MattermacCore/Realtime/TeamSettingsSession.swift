import Foundation
import Observation

/// Team membership and team details for the Settings window. Lists come straight from the
/// server, so edits start from current values rather than the navigation cache. Every change
/// asks the realtime session to reconcile its sidebar.
@MainActor @Observable public final class TeamSettingsSession {
  public private(set) var teams: [MattermostTeam] = []
  /// Open teams this account can join; loaded on demand.
  public private(set) var joinableTeams: [MattermostTeam] = []
  public private(set) var isLoading = false
  public private(set) var isLoadingJoinable = false
  /// Team IDs with a join, leave or save in flight.
  public private(set) var pendingTeamIDs: Set<String> = []
  public private(set) var isCreating = false
  public private(set) var message: String?
  public private(set) var isSystemAdmin = false
  private var adminTeamIDs: Set<String> = []
  private var client: MattermostAPIClient?
  private var credential: SessionCredential?
  private var generation = UUID()
  private var refresh: (@MainActor () -> Void)?
  private var expire: (@MainActor () -> Void)?

  public init() {}

  func start(
    client: MattermostAPIClient, credential: SessionCredential,
    refresh: @escaping @MainActor () -> Void, expire: @escaping @MainActor () -> Void
  ) {
    stop()
    self.client = client
    self.credential = credential
    self.refresh = refresh
    self.expire = expire
  }

  func stop() {
    generation = UUID()
    teams = []
    joinableTeams = []
    isLoading = false
    isLoadingJoinable = false
    pendingTeamIDs = []
    isCreating = false
    message = nil
    isSystemAdmin = false
    adminTeamIDs = []
    client = nil
    credential = nil
    refresh = nil
    expire = nil
  }

  public var isAvailable: Bool { client != nil }

  /// Team or system admin. The server stays authoritative and may still refuse a change.
  public func canManage(_ teamID: String) -> Bool {
    isSystemAdmin || adminTeamIDs.contains(teamID)
  }

  public func clearMessage() { message = nil }

  public func load() async {
    guard let client, let credential, !isLoading else { return }
    let current = generation
    isLoading = true
    defer { if current == generation { isLoading = false } }
    do {
      async let teams = client.teams(token: credential.token)
      async let members = client.ownTeamMembers(token: credential.token)
      async let user = client.currentUser(token: credential.token)
      let (loaded, memberships, me) = try await (teams, members, user)
      guard current == generation, !Task.isCancelled else { return }
      self.teams = Self.sorted(loaded)
      adminTeamIDs = Set(memberships.filter(\.isAdmin).map(\.teamID))
      isSystemAdmin = ChannelSettingsSession.isSystemAdmin(me)
      joinableTeams = joinableTeams.filter { team in !loaded.contains { $0.id == team.id } }
    } catch {
      guard current == generation, !Task.isCancelled else { return }
      handle(error, fallback: "Could not load your teams.")
    }
  }

  /// Pages through visible teams, keeping open ones this account has not joined.
  public func loadJoinable() async {
    guard let client, let credential, !isLoadingJoinable else { return }
    let current = generation
    isLoadingJoinable = true
    message = nil
    defer { if current == generation { isLoadingJoinable = false } }
    do {
      var found: [MattermostTeam] = []
      for page in 0..<20 {
        let batch = try await client.listTeams(page: page, token: credential.token)
        guard current == generation, !Task.isCancelled else { return }
        found += batch
        if batch.count < MattermostAPIClient.teamsPageSize { break }
      }
      joinableTeams = Self.joinable(found, joined: teams)
    } catch {
      guard current == generation, !Task.isCancelled else { return }
      handle(error, fallback: "Could not load teams you can join.")
    }
  }

  nonisolated static func joinable(_ visible: [MattermostTeam], joined: [MattermostTeam])
    -> [MattermostTeam]
  {
    let joinedIDs = Set(joined.map(\.id))
    var seen: Set<String> = []
    return sorted(
      visible.filter { $0.isOpen && !joinedIDs.contains($0.id) && seen.insert($0.id).inserted })
  }

  nonisolated static func sorted(_ teams: [MattermostTeam]) -> [MattermostTeam] {
    teams.sorted {
      ($0.displayName.localizedLowercase, $0.id) < ($1.displayName.localizedLowercase, $1.id)
    }
  }

  public func join(_ team: MattermostTeam) async -> Bool {
    await perform(on: team.id, fallback: "Could not join \(team.displayName).") {
      client, credential in
      try await client.joinTeam(
        teamID: team.id, userID: credential.userID, token: credential.token)
    }
  }

  public func leave(_ team: MattermostTeam) async -> Bool {
    await perform(on: team.id, fallback: "Could not leave \(team.displayName).") {
      client, credential in
      try await client.leaveTeam(
        teamID: team.id, userID: credential.userID, token: credential.token)
    }
  }

  /// Sends nothing when no field changed. Returns true when the server accepted the change.
  public func save(
    _ team: MattermostTeam, displayName: String, description: String, isOpen: Bool
  ) async -> Bool {
    let name = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !name.isEmpty else {
      message = "Team name cannot be empty."
      return false
    }
    guard name.count <= TeamName.displayNameLimit else {
      message = "Team name must be at most \(TeamName.displayNameLimit) characters."
      return false
    }
    guard description.count <= TeamName.descriptionLimit else {
      message = "Description must be at most \(TeamName.descriptionLimit) characters."
      return false
    }
    if name == team.displayName, description == (team.teamDescription ?? ""),
      isOpen == team.isOpen
    {
      return true
    }
    return await perform(on: team.id, fallback: "Could not save \(team.displayName).") {
      client, credential in
      _ = try await client.patchTeam(
        teamID: team.id, displayName: name, description: description, allowOpenInvite: isOpen,
        token: credential.token)
    }
  }

  public func create(displayName: String, name: String, isOpen: Bool) async -> Bool {
    let displayName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !displayName.isEmpty, displayName.count <= TeamName.displayNameLimit else {
      message = "Team name must be 1–\(TeamName.displayNameLimit) characters."
      return false
    }
    guard TeamName.isValid(name) else {
      message =
        "Team URL must be 2–64 lowercase letters, digits or single hyphens, and not a reserved word."
      return false
    }
    guard let client, let credential, !isCreating else { return false }
    let current = generation
    isCreating = true
    message = nil
    defer { if current == generation { isCreating = false } }
    do {
      _ = try await client.createTeam(
        name: name, displayName: displayName, isOpen: isOpen, token: credential.token)
      guard current == generation else { return false }
      refresh?()
      await load()
      return true
    } catch {
      guard current == generation else { return false }
      handle(error, fallback: "Could not create the team. The URL may already be taken.")
      return false
    }
  }

  private func perform(
    on teamID: String, fallback: String,
    _ operation: (MattermostAPIClient, SessionCredential) async throws -> Void
  ) async -> Bool {
    guard let client, let credential, !pendingTeamIDs.contains(teamID) else { return false }
    let current = generation
    pendingTeamIDs.insert(teamID)
    message = nil
    defer { if current == generation { pendingTeamIDs.remove(teamID) } }
    do {
      try await operation(client, credential)
      guard current == generation else { return false }
      refresh?()
      await load()
      return true
    } catch {
      guard current == generation else { return false }
      handle(error, fallback: fallback)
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
