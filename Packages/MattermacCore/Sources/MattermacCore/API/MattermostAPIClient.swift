import Foundation

/// No mutable account state: each authenticated operation receives its own session token.
public struct MattermostAPIClient: Sendable {
  let server: MattermostServer
  private let transport: any HTTPTransport
  private let requestTimeout: TimeInterval
  private let retryPolicy: APIRetryPolicy
  private let sleep: @Sendable (TimeInterval) async throws -> Void
  private let now: @Sendable () -> Date
  private let log: @Sendable (APIRequestEvent) -> Void

  public init(
    server: MattermostServer,
    transport: any HTTPTransport = URLSessionHTTPTransport(),
    requestTimeout: TimeInterval = 30,
    retryPolicy: APIRetryPolicy = .standard,
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
      try await Task.sleep(for: .seconds($0))
    },
    now: @escaping @Sendable () -> Date = { Date() },
    log: @escaping @Sendable (APIRequestEvent) -> Void = APIRequestLogger.log
  ) throws {
    guard requestTimeout.isFinite, requestTimeout > 0, requestTimeout <= 60 else {
      throw APIError.invalidConfiguration
    }
    self.server = server
    self.transport = transport
    self.requestTimeout = requestTimeout
    self.retryPolicy = retryPolicy
    self.sleep = sleep
    self.now = now
    self.log = log
  }

  public func login(_ credentials: LoginCredentials) async throws -> LoginSession {
    let response = try await send(
      .login, path: ["users", "login"], body: encode(credentials))
    guard let value = response.response.value(forHTTPHeaderField: "Token"), !value.isEmpty else {
      throw APIError.missingSessionToken
    }
    return try LoginSession(user: decode(response), token: SessionToken(value))
  }

  /// Revokes only the supplied server session. Local credential cleanup belongs to Phase 3.
  public func logout(token: SessionToken) async throws {
    _ = try await send(.logout, path: ["users", "logout"], token: token)
  }

  public func currentUser(token: SessionToken) async throws -> MattermostUser {
    let user: MattermostUser = try decode(
      await send(.currentUser, path: ["users", "me"], token: token))
    guard !user.id.isEmpty else { throw APIError.invalidResponse }
    guard (user.deleteAt ?? 0) == 0 else { throw APIError.unauthorized }
    return user
  }

  public func teams(token: SessionToken) async throws -> [MattermostTeam] {
    try decode(await send(.teams, path: ["users", "me", "teams"], token: token))
  }

  public func teamIcon(teamID: String, token: SessionToken) async throws -> Data {
    let response = try await send(.teamIcon, path: ["teams", teamID, "image"], token: token)
    guard response.data.count <= 262_144,
      response.response.mimeType?.lowercased() == "image/png"
    else { throw APIError.decodingFailed }
    return response.data
  }

  /// This membership endpoint returns all joined channels for the team, including DMs/groups.
  public func channels(teamID: String, token: SessionToken) async throws -> [MattermostChannel] {
    try decode(
      await send(
        .channels, path: ["users", "me", "teams", teamID, "channels"], token: token))
  }

  public func channelPosts(
    channelID: String, page: PostPage = .recent, token: SessionToken
  ) async throws -> ChannelPosts {
    try decode(
      await send(
        .channelPosts, path: ["channels", channelID, "posts"], query: page.query, token: token))
  }

  public func olderPosts(channelID: String, before postID: String, token: SessionToken)
    async throws -> ChannelPosts
  {
    guard !postID.isEmpty else { throw APIError.invalidPagination }
    let page: ChannelPosts = try decode(
      await send(
        .channelPosts, path: ["channels", channelID, "posts"],
        query: [
          URLQueryItem(name: "before", value: postID),
          URLQueryItem(name: "per_page", value: "100"),
        ], token: token))
    guard page.posts.count <= 200 else { throw APIError.decodingFailed }
    return page
  }

  public func avatar(userID: String, token: SessionToken) async throws -> Data {
    let response = try await send(.avatar, path: ["users", userID, "image"], token: token)
    guard response.data.count <= 262_144 else { throw APIError.decodingFailed }
    return response.data
  }

  public func emojis(names: [String], token: SessionToken) async throws -> [MattermostEmoji] {
    guard !names.isEmpty, names.count <= 64,
      names.allSatisfy({
        $0.range(
          of: #"^[a-zA-Z0-9_+\-]{1,64}$"#,
          options: .regularExpression) != nil
      })
    else { throw APIError.invalidConfiguration }
    let values: [MattermostEmoji]? = try decode(
      await send(.emojisByNames, path: ["emoji", "names"], token: token, body: encode(names)))
    guard (values?.count ?? 0) <= names.count else { throw APIError.decodingFailed }
    return values ?? []
  }

  /// An integration post icon hosted on this server. Other origins are rejected before sending.
  public func postIcon(reference: String, token: SessionToken) async throws -> Data {
    guard let path = server.apiPath(for: reference) else { throw APIError.invalidConfiguration }
    let response = try await send(.postIcon, path: path, token: token)
    guard response.data.count <= 262_144,
      ["image/png", "image/gif", "image/jpeg", "image/webp"].contains(
        response.response.mimeType?.lowercased() ?? "")
    else { throw APIError.decodingFailed }
    return response.data
  }

  public func emojiImage(id: String, token: SessionToken) async throws -> Data {
    guard id.range(of: #"^[a-z0-9]{26}$"#, options: .regularExpression) != nil else {
      throw APIError.invalidConfiguration
    }
    let response = try await send(.emojiImage, path: ["emoji", id, "image"], token: token)
    guard response.data.count <= 1_048_576,
      ["image/png", "image/gif", "image/jpeg", "image/webp"].contains(
        response.response.mimeType?.lowercased() ?? "")
    else { throw APIError.decodingFailed }
    return response.data
  }

  /// Mattermost 11.7 uses camelCase thread cursors. Never omit perPage: default is unbounded.
  public func threadPosts(rootID: String, before: PostCursor? = nil, token: SessionToken)
    async throws -> ChannelPosts
  {
    guard !rootID.isEmpty else { throw APIError.invalidPagination }
    var query = [
      URLQueryItem(name: "perPage", value: "100"),
      URLQueryItem(name: "direction", value: "up"),
      URLQueryItem(name: "collapsedThreads", value: "true"),
    ]
    if let before {
      query.append(URLQueryItem(name: "fromPost", value: before.id))
      query.append(URLQueryItem(name: "fromCreateAt", value: String(before.createdAt)))
    }
    let page: ChannelPosts = try decode(
      await send(.threadPosts, path: ["posts", rootID, "thread"], query: query, token: token))
    // The root may be included separately from the requested reply page.
    guard page.posts.count <= 101 else { throw APIError.decodingFailed }
    return page
  }

  /// Never automatically replay a send: a lost response can still mean the post was created.
  public func createPost(_ post: CreatePost, token: SessionToken) async throws -> MattermostPost {
    try decode(await send(.createPost, path: ["posts"], token: token, body: encode(post)))
  }

  public func editPost(id: String, message: String, token: SessionToken) async throws
    -> MattermostPost
  {
    try decode(
      await send(
        .editPost, path: ["posts", id, "patch"], token: token,
        body: encode(EditPost(message: message))))
  }

  /// The server returns every pinned post of the channel in one unpaged list.
  public func pinnedPosts(channelID: String, token: SessionToken) async throws -> ChannelPosts {
    guard !channelID.isEmpty else { throw APIError.invalidConfiguration }
    let page: ChannelPosts = try decode(
      await send(.pinnedPosts, path: ["channels", channelID, "pinned"], token: token))
    guard page.posts.count <= PinnedMessagesSession.maximumCount else {
      throw APIError.decodingFailed
    }
    return page
  }

  public func deletePost(id: String, token: SessionToken) async throws {
    _ = try await send(.deletePost, path: ["posts", id], token: token)
  }

  public func maximumPostSize(token: SessionToken) async throws -> Int? {
    let config: [String: String] = try decode(
      await send(
        .clientConfiguration,
        path: ["config", "client"], query: [URLQueryItem(name: "format", value: "old")],
        token: token))
    guard let value = config["MaxPostSize"].flatMap(Int.init), value > 0 else { return nil }
    return value
  }

  public func postReactions(postID: String, token: SessionToken) async throws
    -> [MattermostReaction]
  {
    let reactions: [MattermostReaction]? = try decode(
      await send(.postReactions, path: ["posts", postID, "reactions"], token: token))
    guard (reactions?.count ?? 0) <= 2_000,
      reactions?.allSatisfy({ $0.postID == postID }) ?? true
    else { throw APIError.decodingFailed }
    return reactions ?? []
  }

  public func addReaction(_ reaction: MattermostReaction, token: SessionToken) async throws {
    _ = try await send(.addReaction, path: ["reactions"], token: token, body: encode(reaction))
  }

  public func removeReaction(_ reaction: MattermostReaction, token: SessionToken) async throws {
    _ = try await send(
      .removeReaction,
      path: ["users", reaction.userID, "posts", reaction.postID, "reactions", reaction.emojiName],
      token: token)
  }

  public func searchEmoji(term: String, token: SessionToken) async throws -> [MattermostEmoji] {
    guard !term.isEmpty, term.utf8.count <= 64 else { throw APIError.invalidConfiguration }
    let values: [MattermostEmoji]? = try decode(
      await send(
        .searchEmoji, path: ["emoji", "search"], token: token,
        body: encode(["term": term])))
    guard (values?.count ?? 0) <= 200 else { throw APIError.decodingFailed }
    return values ?? []
  }

  /// One name-sorted page of the server's custom emoji.
  public func listEmoji(page: Int, perPage: Int = 200, token: SessionToken) async throws
    -> [MattermostEmoji]
  {
    guard page >= 0, (1...200).contains(perPage) else { throw APIError.invalidConfiguration }
    let values: [MattermostEmoji]? = try decode(
      await send(
        .listEmoji, path: ["emoji"],
        query: [
          URLQueryItem(name: "page", value: String(page)),
          URLQueryItem(name: "per_page", value: String(perPage)),
          URLQueryItem(name: "sort", value: "name"),
        ], token: token))
    guard (values?.count ?? 0) <= perPage else { throw APIError.decodingFailed }
    return values ?? []
  }

  public func channelMemberships(teamID: String, token: SessionToken) async throws
    -> [NavigationMembership]
  {
    try decode(
      await send(
        .channelMemberships,
        path: ["users", "me", "teams", teamID, "channels", "members"], token: token))
  }

  public func users(ids: [String], token: SessionToken) async throws -> [MattermostUser] {
    guard !ids.isEmpty, ids.count <= 200 else { throw APIError.invalidConfiguration }
    return try decode(
      await send(
        .usersByIDs, path: ["users", "ids"], token: token,
        body: encode(ids)))
  }

  /// Group conversation names list member usernames; this resolves them to profiles.
  public func users(usernames: [String], token: SessionToken) async throws -> [MattermostUser] {
    guard !usernames.isEmpty, usernames.count <= 200 else {
      throw APIError.invalidConfiguration
    }
    let users: [MattermostUser] = try decode(
      await send(
        .usersByUsernames, path: ["users", "usernames"], token: token,
        body: encode(usernames)))
    guard users.count <= usernames.count else { throw APIError.decodingFailed }
    return users
  }

  /// Includes teamless direct/group conversations. The server streams a complete membership list.
  public func allChannels(token: SessionToken) async throws -> [MattermostChannel] {
    let channels: [MattermostChannel] = try decode(
      await send(.allChannels, path: ["users", "me", "channels"], token: token))
    guard channels.count <= 10_000 else { throw APIError.decodingFailed }
    return channels
  }

  public func channelMember(channelID: String, token: SessionToken) async throws
    -> NavigationMembership
  {
    try decode(
      await send(
        .channelMember, path: ["channels", channelID, "members", "me"], token: token))
  }

  /// Acknowledge only the visible channel, never the previous channel on navigation.
  /// Without thread grouping the timeline includes replies, so the server marks the channel's
  /// threads read too. With grouping, threads keep their own read state.
  public func viewChannel(
    channelID: String, collapsedThreads: Bool = false, token: SessionToken
  ) async throws {
    guard !channelID.isEmpty else { throw APIError.invalidConfiguration }
    _ = try await send(
      .viewChannel, path: ["channels", "members", "me", "view"], token: token,
      body: encode(
        ChannelView(channelID: channelID, collapsedThreadsSupported: collapsedThreads)))
  }

  public func searchUsers(term: String, token: SessionToken) async throws -> [MattermostUser] {
    let term = term.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !term.isEmpty, term.count <= 128 else { throw APIError.invalidConfiguration }
    let users: [MattermostUser] = try decode(
      await send(
        .searchUsers, path: ["users", "search"], token: token,
        body: encode(UserSearch(term: term))))
    guard users.count <= 50 else { throw APIError.decodingFailed }
    return users
  }

  public func openConversation(userIDs: [String], token: SessionToken) async throws
    -> MattermostChannel
  {
    let ids = Array(Set(userIDs)).sorted()
    guard (2...8).contains(ids.count), !ids.contains("") else {
      throw APIError.invalidConfiguration
    }
    let direct = ids.count == 2
    let channel: MattermostChannel = try decode(
      await send(
        direct ? .createDirectChannel : .createGroupChannel,
        path: ["channels", direct ? "direct" : "group"], token: token, body: encode(ids)))
    guard channel.type == (direct ? "D" : "G") else { throw APIError.decodingFailed }
    return channel
  }

  public func userStatuses(ids: [String], token: SessionToken) async throws -> [UserPresence] {
    guard !ids.isEmpty, ids.count <= 200 else { throw APIError.invalidConfiguration }
    let statuses: [UserPresence] = try decode(
      await send(
        .userStatuses, path: ["users", "status", "ids"], token: token, body: encode(ids)))
    guard statuses.count <= ids.count else { throw APIError.decodingFailed }
    return statuses
  }

  public func userStatus(userID: String, token: SessionToken) async throws -> UserStatusRecord {
    let record: UserStatusRecord = try decode(
      await send(.userStatus, path: ["users", userID, "status"], token: token))
    guard record.userID == userID else { throw APIError.decodingFailed }
    return record
  }

  /// `dndEnds` applies only to Do Not Disturb; other statuses never send an end time.
  public func setStatus(
    _ availability: UserAvailability, userID: String, dndEnds: Date? = nil, token: SessionToken
  ) async throws -> UserStatusRecord {
    var body = UserStatusRecord(userID: userID, status: availability.rawValue)
    if availability == .dnd, let dndEnds {
      body.dndEndTime = Int64(dndEnds.timeIntervalSince1970)
    }
    let record: UserStatusRecord = try decode(
      await send(.setStatus, path: ["users", userID, "status"], token: token, body: encode(body)))
    guard record.userID == userID else { throw APIError.decodingFailed }
    return record
  }

  /// The signed-in user's custom status, nil when none is set.
  public func customStatus(token: SessionToken) async throws -> CustomStatus? {
    let profile: UserStatusProfile = try decode(
      await send(.currentUser, path: ["users", "me"], token: token))
    guard !profile.id.isEmpty else { throw APIError.invalidResponse }
    return profile.customStatus
  }

  public func setCustomStatus(_ status: CustomStatus, userID: String, token: SessionToken)
    async throws
  {
    guard !status.isEmpty else { throw APIError.invalidConfiguration }
    _ = try await send(
      .setCustomStatus, path: ["users", userID, "status", "custom"], token: token,
      body: encode(status))
  }

  public func clearCustomStatus(userID: String, token: SessionToken) async throws {
    _ = try await send(
      .clearCustomStatus, path: ["users", userID, "status", "custom"], token: token)
  }

  func encode(_ body: some Encodable) throws -> Data {
    do { return try JSONEncoder().encode(body) } catch { throw APIError.encodingFailed }
  }

  func decode<Value: Decodable>(_ response: HTTPResponse) throws -> Value {
    try Task.checkCancellation()
    do { return try JSONDecoder().decode(Value.self, from: response.data) } catch {
      RealtimeDiagnostics.decodingFailed("rest.\(Value.self)", error: error)
      throw APIError.decodingFailed
    }
  }

  func send(
    _ operation: APIOperation, path: [String], query: [URLQueryItem] = [],
    token: SessionToken? = nil, body: Data? = nil
  ) async throws -> HTTPResponse {
    let isRead = ![
      APIOperation.login, .logout, .createPost, .editPost, .deletePost,
      .createDirectChannel, .createGroupChannel,
      .viewChannel, .addReaction, .removeReaction,
      .leaveChannel, .savePreferences, .setStatus, .setCustomStatus, .clearCustomStatus,
      .updateChannelNotifyProps, .addChannelMember, .removeChannelMember,
      .updateChannelMemberRoles, .patchChannel, .updateChannelPrivacy, .executeCommand,
      .markThreadRead, .followThread, .unfollowThread, .joinTeam, .leaveTeam, .patchTeam,
      .createTeam,
    ].contains(
      operation)
    var request = URLRequest(
      url: try server.url(path: path, query: query),
      cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: requestTimeout)
    request.httpMethod =
      isRead
        && ![
          .usersByIDs, .usersByUsernames, .searchUsers, .userStatuses, .emojisByNames, .searchEmoji,
          .searchPosts,
        ]
        .contains(
          operation)
      ? "GET" : "POST"
    if [
      .editPost, .savePreferences, .setStatus, .setCustomStatus, .updateChannelNotifyProps,
      .updateChannelMemberRoles, .patchChannel, .updateChannelPrivacy, .markThreadRead,
      .followThread, .patchTeam,
    ]
    .contains(operation) {
      request.httpMethod = "PUT"
    }
    if [
      .deletePost, .removeReaction, .leaveChannel, .removeChannelMember, .clearCustomStatus,
      .unfollowThread, .leaveTeam,
    ]
    .contains(operation) {
      request.httpMethod = "DELETE"
    }
    request.httpShouldHandleCookies = false
    request.setValue(
      operation == .avatar || operation == .teamIcon
        ? "image/png"
        : operation == .emojiImage || operation == .postIcon
          ? "image/png,image/gif,image/jpeg,image/webp" : "application/json",
      forHTTPHeaderField: "Accept")
    if let token { request.setValue("Bearer " + token.value, forHTTPHeaderField: "Authorization") }
    if let body {
      request.httpBody = body
      request.setValue("application/json", forHTTPHeaderField: "Content-Type")
    }

    let limit = isRead ? retryPolicy.maximumAttempts : 1
    for attempt in 1...limit {
      try Task.checkCancellation()
      log(APIRequestEvent(operation: operation, attempt: attempt, outcome: .started))
      let response: HTTPResponse
      do {
        response = try await transport.send(request)
        try Task.checkCancellation()
      } catch {
        if Task.isCancelled || error is CancellationError
          || (error as? URLError)?.code == .cancelled
        {
          log(APIRequestEvent(operation: operation, attempt: attempt, outcome: .cancelled))
          throw CancellationError()
        }
        let failure = Self.networkError(error)
        log(APIRequestEvent(operation: operation, attempt: attempt, outcome: .failed))
        if attempt < limit, Self.isRetryable(failure),
          let delay = retryPolicy.delay(attempt: attempt, serverMinimum: nil)
        {
          try await sleep(delay)
          continue
        }
        throw failure
      }

      let status = response.response.statusCode
      log(
        APIRequestEvent(operation: operation, attempt: attempt, outcome: .response(status: status)))
      if (200...299).contains(status) { return response }
      let minimum = APIRetryPolicy.serverDelay(response.response, now: now())
      if attempt < limit, [408, 429, 500, 502, 503, 504].contains(status),
        let delay = retryPolicy.delay(attempt: attempt, serverMinimum: minimum)
      {
        try await sleep(delay)
        continue
      }
      switch status {
      case 401: throw APIError.unauthorized
      case 403: throw APIError.forbidden
      case 429: throw APIError.rateLimited(retryAfter: minimum)
      default: throw APIError.http(status: status, retryAfter: minimum)
      }
    }
    throw APIError.transportFailed
  }

  private static func networkError(_ error: any Error) -> APIError {
    if let error = error as? APIError { return error }
    guard let error = error as? URLError else { return .transportFailed }
    switch error.code {
    case .timedOut: return .timedOut
    case .notConnectedToInternet: return .offline
    default: return .network(code: error.errorCode)
    }
  }

  private static func isRetryable(_ error: APIError) -> Bool {
    switch error {
    case .timedOut: return true
    case .network(let code):
      return [URLError.networkConnectionLost.rawValue, URLError.cannotConnectToHost.rawValue]
        .contains(code)
    default: return false
    }
  }
}

private struct ChannelView: Encodable {
  let channelID: String
  let prevChannelID = ""
  let collapsedThreadsSupported: Bool

  enum CodingKeys: String, CodingKey {
    case channelID = "channel_id"
    case prevChannelID = "prev_channel_id"
    case collapsedThreadsSupported = "collapsed_threads_supported"
  }
}
