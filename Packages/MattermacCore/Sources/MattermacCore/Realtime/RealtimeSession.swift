import Foundation
import Observation

public enum RealtimeConnectionState: String, Sendable {
  case stopped = "Disconnected"
  case connecting = "Connecting…"
  case synchronizing = "Recovering recent messages…"
  case connected = "Live"
  case reconnecting = "Connection lost. Reconnecting…"
  case suspended = "Waiting for network or wake…"
}

private struct AuthenticatedSocket: Sendable {
  let sequence: WebSocketSequence
  let pending: [WebSocketEvent]
}

private enum MembershipInvalidation: Error { case refreshRequired }

/// One app-owned connection, shared by all windows. All callbacks/imports carry a run fence.
@MainActor @Observable public final class RealtimeSession {
  public private(set) var state: RealtimeConnectionState = .stopped
  public let synchronization = SynchronizationCoordinator()
  public let composition: MessageComposition
  public let thread: ThreadSession
  /// Threads moved into their own windows, keyed by root post ID. Fed by the same events.
  public private(set) var detachedThreads: [String: ThreadSession] = [:]
  private var threadClient: MattermostAPIClient?
  private var allThreads: [ThreadSession] { [thread] + detachedThreads.values }
  public let directMessages = DirectMessageSession()
  public let channelMembers = ChannelMembersSession()
  public let channelSettings = ChannelSettingsSession()
  public let teamSettings = TeamSettingsSession()
  public let messageEmoji = MessageEmojiStore()
  public let emojiPreferences = EmojiPreferences()
  public let reactions = ReactionSession()
  public let status = StatusSession()
  public let notifications = NotificationSession()
  public let search = MessageSearchSession()
  public let pinned = PinnedMessagesSession()
  /// Unread threads for "Group messages by thread"; empty while grouping is off.
  public let threadInbox = ThreadInbox()
  public private(set) var groupsByThread = false
  /// A Collapsed Reply Threads preference still to be written to the server.
  private var pendingThreadPreference: Bool?
  public private(set) var cacheMessage: String?
  public private(set) var connectionMessage: String?
  public let storage: AccountPersistence?
  public private(set) var navigation = NavigationSnapshot()
  /// Team chosen in the sidebar; runs slash commands from conversations outside any team.
  public var preferredTeamID: String?
  public private(set) var navigationMessage: String?
  public private(set) var readStateMessage: String?
  public private(set) var channelActionMessage: String?
  public private(set) var pendingChannelActions: Set<String> = []
  private var acknowledgedRead: ReadReceipt?
  private var pendingReads: Set<ReadReceipt> = []
  public private(set) var isLoadingNavigation = false
  public private(set) var isLoadingHistory = false
  /// True while a channel switch on the live socket loads the selected channel's window.
  public private(set) var isLoadingChannel = false
  private var channelWorker: Task<Void, Never>?
  private var channelTaskID: UUID?
  private var probeWorker: Task<Void, Never>?
  public private(set) var hasOlderMessages = true
  public private(set) var historyMessage: String?
  public private(set) var authors: [String: MattermostUser] = [:]
  public private(set) var avatars: [String: Data] = [:]
  /// Presence fetched with author profiles, for people outside direct conversations.
  private var authorStatuses: [String: String] = [:]
  /// Integration post icons keyed by their reference. Same-server, memory-only.
  public private(set) var postIcons: [String: Data] = [:]
  public private(set) var teamIcons: [String: Data] = [:]
  private var teamIconRequests: Set<String> = []
  private var teamIconGeneration = UUID()
  private var historyWorker: Task<Void, Never>?
  private var historyTaskID: UUID?
  private var historyCursor: String?
  private var historyPermissionDenied = false
  private var authorRequests: Set<String> = []
  private var authorOrder: [String] = []
  private var avatarOrder: [String] = []
  private let iconTransport: any HTTPTransport
  /// User-approved external icon domains. Changing them retries icons that were refused.
  public var trustedIconDomains: [String] = [] {
    didSet { if trustedIconDomains != oldValue { unavailablePostIcons = [] } }
  }
  public var serverAddress: String? { credential?.serverAddress }
  private var postIconOrder: [String] = []
  private var postIconRequests: Set<String> = []
  private var unavailablePostIcons: Set<String> = []
  private var authorQueue: [String] = []
  private var authorBatch: Task<Void, Never>?
  private var authorGeneration = UUID()
  private var failurePhase: String?
  private var lastEventName: String?

  private let transport: any WebSocketTransport
  private let authentication: WebSocketAuthentication
  private let allowInsecureLocalhost: Bool
  private let makeClient: @Sendable (MattermostServer) throws -> MattermostAPIClient
  private let sleep: @Sendable (TimeInterval) async throws -> Void
  private let random: @Sendable () -> Double
  private let idleTime: @Sendable () -> TimeInterval?
  private var credential: SessionCredential?
  private var unauthorized: (@MainActor () -> Void)?
  private var worker: Task<Void, Never>?
  private var navigationWorker: Task<Void, Never>?
  private var navigationTaskID: UUID?
  private var navigationRevision: UInt64 = 0
  private var socket: (any WebSocketConnection)?
  private var runID = UUID()
  private var sleeping = false
  private var networkAvailable = true
  private var retryNotBefore: Date?

  public init(
    storage: AccountPersistence? = nil,
    transport: any WebSocketTransport = URLSessionWebSocketTransport(),
    authentication: WebSocketAuthentication = .bearerHeader,
    allowInsecureLocalhost: Bool = false,
    makeClient: @escaping @Sendable (MattermostServer) throws -> MattermostAPIClient = {
      try MattermostAPIClient(server: $0)
    },
    sleep: @escaping @Sendable (TimeInterval) async throws -> Void = {
      try await Task.sleep(for: .seconds($0))
    },
    random: @escaping @Sendable () -> Double = { Double.random(in: 0...1) },
    iconTransport: any HTTPTransport = URLSessionHTTPTransport(),
    idleTime: @escaping @Sendable () -> TimeInterval? = { nil }
  ) {
    self.storage = storage
    composition = MessageComposition(storage: storage)
    thread = ThreadSession(storage: storage)
    self.transport = transport
    self.authentication = authentication
    self.allowInsecureLocalhost = allowInsecureLocalhost
    self.makeClient = makeClient
    self.sleep = sleep
    self.random = random
    self.iconTransport = iconTransport
    self.idleTime = idleTime
  }

  public func start(
    credential: SessionCredential, unauthorized: @escaping @MainActor () -> Void
  ) {
    if self.credential == credential, worker != nil { return }
    stop()
    self.credential = credential
    notifications.start(userID: credential.userID)
    self.unauthorized = unauthorized
    if let server = try? MattermostServer(
      credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost),
      let client = try? makeClient(server)
    {
      if let token = try? credential.token {
        messageEmoji.start(client: client, token: token)
        emojiPreferences.start(client: client, userID: credential.userID, token: token)
      }
      reactions.start(
        client: client, credential: credential,
        publish: { [weak self] reaction, added, channelID in
          guard let self, self.credential == credential else {
            throw AuthenticationError.staleSession
          }
          let current = self.runID
          let encoded = String(decoding: try JSONEncoder().encode(reaction), as: UTF8.self)
          let bytes = try JSONSerialization.data(withJSONObject: [
            "event": added ? "reaction_added" : "reaction_removed",
            "data": ["reaction": encoded], "broadcast": ["channel_id": channelID],
          ])
          let event = try WebSocketEvent.decode(bytes)
          guard try await self.persist(event, current: current), self.isCurrent(current) else {
            throw AuthenticationError.staleSession
          }
          try self.synchronization.apply(event, origin: .recovery, userID: credential.userID)
        },
        expire: { [weak self] in
          guard let self else { return }
          let callback = self.unauthorized
          self.stop()
          callback?()
        })
      status.start(
        client: client, credential: credential,
        expire: { [weak self] in
          guard let self, self.credential == credential else { return }
          let callback = self.unauthorized
          self.stop()
          callback?()
        })
      pinned.start(
        client: client, credential: credential,
        expire: { [weak self] in
          guard let self, self.credential == credential else { return }
          let callback = self.unauthorized
          self.stop()
          callback?()
        })
      search.start(
        client: client, credential: credential,
        publish: { [weak self] channel in
          guard let self, self.credential == credential else { return }
          if !self.synchronization.channels.contains(where: { $0.id == channel.id }) {
            self.synchronization.setChannels(self.synchronization.channels + [channel])
          }
          self.selectChannel(channel.id)
        },
        expire: { [weak self] in
          guard let self else { return }
          let callback = self.unauthorized
          self.stop()
          callback?()
        })
      directMessages.start(
        client: client, credential: credential,
        publish: { [weak self] channel in
          guard let self, self.credential == credential else {
            throw AuthenticationError.staleSession
          }
          var channels = self.synchronization.channels.filter { $0.id != channel.id }
          channels.append(channel)
          self.synchronization.setChannels(channels)
          self.synchronization.selectChannel(channel.id)
          self.restart(reason: "open-conversation")
        },
        expire: { [weak self] in
          guard let self else { return }
          let callback = self.unauthorized
          self.stop()
          callback?()
        })
      channelMembers.start(
        client: client, credential: credential,
        changed: { [weak self] _ in
          guard let self, self.credential == credential else { return }
          // Membership changes alter channel badges; reconcile them over REST.
          self.scheduleNavigationRefresh(current: self.runID)
        },
        expire: { [weak self] in
          guard let self else { return }
          let callback = self.unauthorized
          self.stop()
          callback?()
        })
      channelSettings.start(
        client: client, credential: credential,
        publish: { [weak self] channel in
          guard let self, self.credential == credential else { return }
          await self.publishChannelUpdate(channel)
        },
        expire: { [weak self] in
          guard let self else { return }
          let callback = self.unauthorized
          self.stop()
          callback?()
        })
      teamSettings.start(
        client: client, credential: credential,
        refresh: { [weak self] in
          guard let self, self.credential == credential else { return }
          self.scheduleNavigationRefresh(current: self.runID)
        },
        expire: { [weak self] in
          guard let self else { return }
          let callback = self.unauthorized
          self.stop()
          callback?()
        })
      composition.commandTeam = { [weak self] in self?.commandTeam(for: $0) }
      composition.start(
        client: client, credential: credential,
        publish: { [weak self] post, deleted in
          guard let self, self.credential == credential else {
            throw AuthenticationError.staleSession
          }
          try await self.acceptComposition(post, deleted: deleted, credential: credential)
        },
        expire: { [weak self] in
          guard let self else { return }
          let callback = self.unauthorized
          self.stop()
          callback?()
        })
      threadClient = client
      startThread(thread, client: client, credential: credential)
      threadInbox.start(
        client: client, credential: credential,
        team: { [weak self] in self?.commandTeam(for: $0) },
        expire: { [weak self] in
          guard let self, self.credential == credential else { return }
          let callback = self.unauthorized
          self.stop()
          callback?()
        })
    }
    restart(reason: "start")
  }

  /// Moves the side-panel thread into its own session for a separate window.
  /// Returns the root post ID that identifies the window, or nil when nothing can move.
  public func detachThread() async -> String? {
    guard let rootID = thread.rootID, let root = thread.root else { return nil }
    if detachedThreads[rootID] == nil {
      // Persist the panel draft so the window composer restores it.
      guard await thread.composition.flushDraft() else { return nil }
      guard thread.rootID == rootID, let client = threadClient, let credential else { return nil }
      let session = ThreadSession(storage: storage)
      startThread(session, client: client, credential: credential)
      session.open(root)
      detachedThreads[rootID] = session
    }
    thread.close()
    return rootID
  }

  /// Opens a thread directly in its own session for a separate window, skipping the side panel.
  /// Moves the panel thread when it shows the same conversation, so its draft carries over.
  /// Returns the root post ID that identifies the window, or nil when nothing can open.
  public func openDetachedThread(_ post: MattermostPost) async -> String? {
    guard !post.isSystem, post.deleteAt == 0 else { return nil }
    let rootID = post.threadID
    if thread.rootID == rootID, thread.root != nil { return await detachThread() }
    if detachedThreads[rootID] == nil {
      guard let client = threadClient, let credential else { return nil }
      let session = ThreadSession(storage: storage)
      startThread(session, client: client, credential: credential)
      session.open(post)
      detachedThreads[rootID] = session
    }
    return rootID
  }

  public func closeDetachedThread(_ rootID: String) async {
    guard let session = detachedThreads[rootID] else { return }
    _ = await session.composition.flushDraft()
    guard detachedThreads[rootID] === session else { return }
    detachedThreads[rootID] = nil
    session.stop()
  }

  /// Keeps every window showing the thread and the unread inbox in step with its follow state.
  private func observeThreadFollow(_ rootID: String, following: Bool) {
    for session in allThreads { session.observeFollow(rootID, following: following) }
    threadInbox.setFollowing(rootID, following: following)
  }

  /// Shareable server link to a post, matching the Mattermost web app's permalink.
  public func permalink(for post: MattermostPost) -> URL? {
    guard let address = credential?.serverAddress, let server = URL(string: address),
      let teamID = commandTeam(for: post.channelID),
      let team = navigation.teams.first(where: { $0.id == teamID })
    else { return nil }
    return MessagePermalink.url(server: server, teamName: team.name, postID: post.id)
  }

  /// Post ID when `url` is a permalink on this session's server.
  public func permalinkPostID(_ url: URL) -> String? {
    guard let address = credential?.serverAddress, let server = URL(string: address) else {
      return nil
    }
    return MessagePermalink.postID(in: url, server: server)
  }

  /// Channel team first; direct and group messages use the selected or first team.
  func commandTeam(for channelID: String) -> String? {
    if let team = synchronization.channels.first(where: { $0.id == channelID })?.teamID,
      !team.isEmpty
    {
      return team
    }
    if let preferredTeamID, navigation.teams.contains(where: { $0.id == preferredTeamID }) {
      return preferredTeamID
    }
    return navigation.teams.first?.id
  }

  private func startThread(
    _ session: ThreadSession, client: MattermostAPIClient, credential: SessionCredential
  ) {
    session.composition.commandTeam = { [weak self] in self?.commandTeam(for: $0) }
    session.onRead = { [weak self] rootID, channelID in
      self?.threadInbox.markRead(rootID, channelID: channelID)
    }
    session.onFollowChange = { [weak self] rootID, following in
      self?.observeThreadFollow(rootID, following: following)
    }
    session.start(
      client: client, credential: credential,
      publish: { [weak self] post, deleted in
        guard let self, self.credential == credential else {
          throw AuthenticationError.staleSession
        }
        try await self.acceptComposition(post, deleted: deleted, credential: credential)
      },
      expire: { [weak self] in
        guard let self else { return }
        let callback = self.unauthorized
        self.stop()
        callback?()
      },
      invalidate: { [weak self] in
        self?.historyPermissionDenied = true
        self?.socket?.cancel()
      })
  }

  public func stop() {
    search.stop()
    pinned.stop()
    notifications.stop()
    reactions.stop()
    status.stop()
    messageEmoji.stop()
    emojiPreferences.stop()
    directMessages.stop()
    channelMembers.stop()
    channelSettings.stop()
    teamSettings.stop()
    composition.stop()
    thread.stop()
    for session in detachedThreads.values { session.stop() }
    threadInbox.stop()
    pendingThreadPreference = groupsByThread ? true : nil
    detachedThreads = [:]
    threadClient = nil
    cancelRun()
    credential = nil
    unauthorized = nil
    synchronization.reset()
    state = .stopped
    cacheMessage = nil
    connectionMessage = nil
    retryNotBefore = nil
    navigation = NavigationSnapshot()
    navigationMessage = nil
    readStateMessage = nil
    channelActionMessage = nil
    pendingChannelActions = []
    resetAuthors()
    clearTeamIcons()
  }

  public func selectChannel(_ id: String) {
    guard synchronization.channels.contains(where: { $0.id == id }),
      synchronization.selectedChannelID != id
    else { return }
    search.closeContext()
    synchronization.selectChannel(id)
    // The socket is account-wide; only the selected window changes.
    guard [.connected, .synchronizing].contains(state), socket != nil, let credential else {
      restart(reason: "select-offline")
      return
    }
    loadSelectedChannel(credential)
  }

  public func retry() { restart(reason: "retry") }

  /// Deletes cached messages and attachments, then resynchronizes from the server.
  /// Drafts and pending messages live in a separate store and are kept.
  public func clearCache() async throws {
    guard let storage else { return }
    // Fence and cancel in-flight work so nothing writes into the store being replaced.
    cancelRun()
    do {
      try await storage.rebuildCache()
    } catch {
      restart(reason: "clear-cache-failed")
      throw error
    }
    resetAuthors()
    // Equal-revision posts in memory would otherwise win over the fresh server copies.
    synchronization.resetWindow()
    restart(reason: "clear-cache")
    for session in allThreads { session.refresh() }
  }

  /// Replace a server-confirmed channel in place. Membership-derived fields such as message
  /// counts are not part of a channel patch response, so keep the local values for those.
  private func publishChannelUpdate(_ channel: MattermostChannel) async {
    guard let index = synchronization.channels.firstIndex(where: { $0.id == channel.id }) else {
      return
    }
    let current = runID
    var updated = channel
    let previous = synchronization.channels[index]
    updated.totalMsgCount = channel.totalMsgCount ?? previous.totalMsgCount
    updated.totalMsgCountRoot = channel.totalMsgCountRoot ?? previous.totalMsgCountRoot
    updated.lastPostAt = channel.lastPostAt ?? previous.lastPostAt
    var channels = synchronization.channels
    channels[index] = updated
    synchronization.setChannels(channels)
    do {
      try await storage?.cache?.replaceChannels(synchronization.channels)
    } catch {
      guard isCurrent(current) else { return }
      cacheMessage = "Could not update local cache. Reconnecting will retry."
    }
  }

  /// Publish the new mute state only after the server accepts it, then reconcile unread badges.
  public func setChannelMuted(_ muted: Bool, channelID id: String) async {
    guard state == .connected, !pendingChannelActions.contains(id), let credential,
      synchronization.channels.contains(where: { $0.id == id })
    else { return }
    let current = runID
    pendingChannelActions.insert(id)
    channelActionMessage = nil
    defer {
      if self.credential == credential { pendingChannelActions.remove(id) }
    }
    do {
      let server = try MattermostServer(
        credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost)
      try await makeClient(server).setChannelMuted(
        muted, channelID: id, userID: credential.userID, token: credential.token)
      guard isCurrent(current) else { return }
      var badge =
        navigation.badges[id] ?? NavigationBadge(unread: false, mentions: 0)
      badge.muted = muted
      navigation.badges[id] = badge
      notifications.invalidateSettings()
      scheduleNavigationRefresh(current: current)
    } catch {
      guard isCurrent(current) else { return }
      if error as? APIError == .unauthorized {
        let callback = unauthorized
        stop()
        callback?()
      } else {
        channelActionMessage =
          error as? APIError == .forbidden
          ? "Your server does not permit this action."
          : muted
            ? "Could not mute this channel. Try again."
            : "Could not unmute this channel. Try again."
      }
    }
  }

  /// Publish removal only after the server accepts it; failures leave the row available to retry.
  public func dismissChannel(_ id: String) async {
    guard state == .connected, !pendingChannelActions.contains(id), let credential,
      let channel = synchronization.channels.first(where: { $0.id == id })
    else { return }
    let current = runID
    pendingChannelActions.insert(id)
    channelActionMessage = nil
    defer {
      if self.credential == credential { pendingChannelActions.remove(id) }
    }
    do {
      let server = try MattermostServer(
        credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost)
      let client = try makeClient(server)
      if channel.type == "D" || channel.type == "G" {
        try await client.setConversationVisible(
          false, channel: channel, userID: credential.userID, token: credential.token)
      } else {
        try await client.leaveChannel(
          channelID: id, userID: credential.userID, token: credential.token)
      }
      guard isCurrent(current) else { return }
      let remaining = synchronization.channels.filter { $0.id != id }
      synchronization.setChannels(remaining)
      for session in allThreads where session.channelID == id { session.close() }
      if search.contextChannelID == id { search.closeContext() }
      navigationWorker?.cancel()
      navigationWorker = nil
      navigationTaskID = nil
      do {
        try await storage?.cache?.replaceChannels(remaining)
      } catch {
        guard isCurrent(current) else { return }
        cacheMessage = "Could not update local cache. Reconnecting will retry."
      }
      guard isCurrent(current) else { return }
      // Cancel in-flight navigation snapshots and reconcile membership/visibility authoritatively.
      restart(reason: "dismiss-channel")
    } catch {
      guard isCurrent(current) else { return }
      if error as? APIError == .unauthorized {
        let callback = unauthorized
        stop()
        callback?()
      } else {
        channelActionMessage =
          error as? APIError == .forbidden
          ? "Your server does not permit this action."
          : "Could not leave or close this conversation. Try again."
      }
    }
  }

  /// Views must additionally require a key, active window at the bottom of the timeline.
  public var readReceipt: ReadReceipt? {
    guard search.contextChannelID == nil, state == .connected, !isLoadingHistory,
      !synchronization.isBrowsingHistory, !synchronization.hasDeferredMessages,
      let channelID = synchronization.selectedChannelID,
      let checkpoint = synchronization.checkpoint
    else { return nil }
    return ReadReceipt(
      runID: runID, channelID: channelID, checkpoint: checkpoint,
      arrivalRevision: synchronization.arrivalRevision)
  }

  /// The caller cancels when visibility/focus/scroll position changes. Never called by imports.
  public func acknowledgeRead(_ receipt: ReadReceipt) async {
    guard receipt == readReceipt, acknowledgedRead != receipt,
      !pendingReads.contains(receipt), let credential
    else { return }
    pendingReads.insert(receipt)
    defer { pendingReads.remove(receipt) }
    do {
      try await Task.sleep(for: .milliseconds(500))
      guard receipt == readReceipt else { return }
      let server = try MattermostServer(
        credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost)
      let client = try makeClient(server)
      try await client.viewChannel(
        channelID: receipt.channelID, collapsedThreads: groupsByThread, token: credential.token)
      guard isCurrent(receipt.runID) else { return }
      acknowledgedRead = receipt
      readStateMessage = nil
      // Do not zero local counts: a newer post may already exist on the server.
      scheduleNavigationRefresh(current: receipt.runID)
    } catch {
      guard isCurrent(receipt.runID), !(error is CancellationError) else { return }
      if error as? APIError == .unauthorized {
        let callback = unauthorized
        stop()
        callback?()
      } else {
        readStateMessage = "Could not mark this channel as read. Reconnect to retry."
      }
    }
  }

  public func showRecentMessages() {
    synchronization.resetWindow()
    restart(reason: "show-recent")
  }

  public func loadOlderMessages() {
    guard !isLoadingHistory, hasOlderMessages, state == .connected,
      let credential, let ticket = synchronization.beginImport(),
      let oldest = synchronization.posts.first
    else { return }
    let current = runID
    let cursor = historyCursor ?? oldest.id
    let taskID = UUID()
    historyTaskID = taskID
    isLoadingHistory = true
    historyMessage = nil
    historyWorker = Task { [weak self] in
      guard let self else { return }
      defer {
        if current == runID, historyTaskID == taskID {
          isLoadingHistory = false
          historyWorker = nil
          historyTaskID = nil
        }
      }
      do {
        let server = try MattermostServer(
          credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost)
        let client = try makeClient(server)
        var page = try await client.olderPosts(
          channelID: ticket.channelID, before: cursor, token: credential.token)
        let baseline = try await client.recoverReactions(page, token: credential.token)
        guard isCurrent(current) else { return }
        let oldestIncoming = page.posts.values.filter {
          $0.channelID == ticket.channelID && ($0.createAt, $0.id) < (oldest.createAt, oldest.id)
        }.min { ($0.createAt, $0.id) < ($1.createAt, $1.id) }
        try await storage?.cache?.importPosts(
          Array(page.posts.values), channelID: ticket.channelID)
        if let cache = storage?.cache {
          let accepted = try await cache.posts(
            ids: Array(page.posts.keys), channelID: ticket.channelID)
          page = ChannelPosts(
            order: accepted.map(\.id),
            posts: Dictionary(uniqueKeysWithValues: accepted.map { ($0.id, $0) }))
        }
        guard isCurrent(current) else { return }
        if synchronization.prepend(page, reactions: baseline, ticket: ticket) {
          hasOlderMessages = oldestIncoming != nil && oldestIncoming?.id != cursor
          historyCursor = oldestIncoming?.id
        }
      } catch {
        guard isCurrent(current) else { return }
        if error as? APIError == .unauthorized {
          let callback = unauthorized
          stop()
          callback?()
        } else if error as? APIError == .forbidden {
          // Closing the socket joins concurrent REST/event work before the run loop purges cache.
          historyPermissionDenied = true
          socket?.cancel()
        } else {
          historyMessage = "Could not load older messages. Try again."
        }
      }
    }
  }

  /// Load only visible team icons, using the current account's authenticated API client.
  public func loadTeamIcon(_ id: String) async {
    let generation = teamIconGeneration
    while teamIconRequests.count >= 4 {
      do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
      guard generation == teamIconGeneration else { return }
    }
    guard !id.isEmpty, teamIcons[id] == nil, !teamIconRequests.contains(id),
      let credential
    else { return }
    teamIconRequests.insert(id)
    defer { if generation == teamIconGeneration { teamIconRequests.remove(id) } }
    do {
      let server = try MattermostServer(
        credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost)
      let client = try makeClient(server)
      let data = try await client.teamIcon(teamID: id, token: credential.token)
      guard generation == teamIconGeneration, !Task.isCancelled else { return }
      if teamIcons.count >= 64, let evicted = teamIcons.keys.first {
        teamIcons[evicted] = nil
      }
      teamIcons[id] = data
    } catch {
      guard generation == teamIconGeneration, !Task.isCancelled else { return }
      if error as? APIError == .unauthorized {
        let callback = unauthorized
        stop()
        callback?()
      }
    }
  }

  private func clearTeamIcons() {
    teamIconGeneration = UUID()
    teamIcons = [:]
    teamIconRequests = []
  }

  /// Called by visible rows only. No avatar disk cache or third-party image requests.
  /// Rows request authors concurrently; requests coalesce into `users/ids` batches.
  public func loadAuthor(_ id: String) async {
    let current = runID
    let generation = authorGeneration
    guard !id.isEmpty, authors[id] == nil, credential != nil, isCurrent(current) else { return }
    if !authorRequests.contains(id) {
      authorRequests.insert(id)
      authorQueue.append(id)
    }
    while authorRequests.contains(id), current == runID, generation == authorGeneration {
      let batch = authorBatch ?? startAuthorBatch(current: current, generation: generation)
      await batch.value
      if Task.isCancelled { return }
    }
  }

  /// Whether an integration icon reference can load from this server. Other origins never load.
  public func canLoadPostIcon(_ reference: String) -> Bool {
    serverIconPath(reference) != nil || trustedIconURL(reference) != nil
  }

  private func serverIconPath(_ reference: String) -> [String]? {
    guard let credential,
      let server = try? MattermostServer(
        credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost)
    else { return nil }
    return server.apiPath(for: reference)
  }

  private func trustedIconURL(_ reference: String) -> URL? {
    guard !trustedIconDomains.isEmpty,
      !reference.unicodeScalars.contains(where: { $0.value < 33 }),
      let url = URL(string: reference),
      TrustedIconDomains.matches(url, domains: trustedIconDomains)
    else { return nil }
    return url
  }

  /// Called by visible rows only. Failures are remembered for the session to avoid retry storms.
  public func loadPostIcon(_ reference: String) async {
    let current = runID
    let generation = authorGeneration
    guard postIcons[reference] == nil, !postIconRequests.contains(reference),
      !unavailablePostIcons.contains(reference), let credential, isCurrent(current),
      canLoadPostIcon(reference)
    else { return }
    postIconRequests.insert(reference)
    defer { if generation == authorGeneration { postIconRequests.remove(reference) } }
    do {
      let data: Data
      if serverIconPath(reference) != nil {
        let server = try MattermostServer(
          credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost)
        data = try await makeClient(server).postIcon(
          reference: reference, token: credential.token)
      } else if let url = trustedIconURL(reference) {
        // Another host: never send the session token.
        data = try await TrustedIconDomains.fetch(url, transport: iconTransport)
      } else {
        return
      }
      guard isCurrent(current), generation == authorGeneration else { return }
      if postIcons[reference] == nil, postIcons.count >= 100, !postIconOrder.isEmpty {
        postIcons[postIconOrder.removeFirst()] = nil
      }
      postIconOrder.append(reference)
      postIcons[reference] = data
    } catch {
      guard isCurrent(current), generation == authorGeneration,
        !(error is CancellationError)
      else { return }
      if error as? APIError == .unauthorized {
        let callback = unauthorized
        stop()
        callback?()
        return
      }
      if unavailablePostIcons.count >= 200 { unavailablePostIcons.removeAll() }
      unavailablePostIcons.insert(reference)
    }
  }

  private func startAuthorBatch(current: UUID, generation: UUID) -> Task<Void, Never> {
    let task = Task { [weak self] () -> Void in
      guard let self else { return }
      await drainAuthors(current: current, generation: generation)
    }
    authorBatch = task
    return task
  }

  private func drainAuthors(current: UUID, generation: UUID) async {
    defer {
      if generation == authorGeneration {
        authorBatch = nil
        for id in authorQueue { authorRequests.remove(id) }
        authorQueue = []
      }
    }
    // Let rows appearing in the same layout pass join the first batch.
    await Task.yield()
    guard let credential else { return }
    do {
      let server = try MattermostServer(
        credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost)
      let client = try makeClient(server)
      while !authorQueue.isEmpty, isCurrent(current), generation == authorGeneration {
        let batch = Array(authorQueue.prefix(200))
        authorQueue.removeFirst(batch.count)
        defer {
          if generation == authorGeneration { for id in batch { authorRequests.remove(id) } }
        }
        let requested = Set(batch)
        let users = try await fetchAuthors(batch, client: client, token: credential.token)
          .filter { requested.contains($0.id) }
        guard isCurrent(current), generation == authorGeneration else { return }
        for user in users { storeAuthor(user) }
        let loaded = try await fetchAvatars(
          users.map(\.id), client: client, token: credential.token)
        guard isCurrent(current), generation == authorGeneration else { return }
        for (id, data) in loaded where authors[id] != nil { storeAvatar(id, data) }
        let presence = try await fetchAuthorStatuses(
          users.map(\.id), client: client, token: credential.token)
        guard isCurrent(current), generation == authorGeneration else { return }
        if authorStatuses.count + presence.count > 2_000 { authorStatuses = [:] }
        for status in presence { authorStatuses[status.userID] = status.status }
      }
    } catch {
      guard isCurrent(current), generation == authorGeneration else { return }
      if error as? APIError == .unauthorized {
        let callback = unauthorized
        stop()
        callback?()
      }
    }
  }

  /// Busy servers rate-limit bursts; retry briefly instead of leaving rows unnamed.
  private func fetchAuthors(
    _ ids: [String], client: MattermostAPIClient, token: SessionToken
  ) async throws -> [MattermostUser] {
    var attempt = 0
    while true {
      do { return try await client.users(ids: ids, token: token) } catch {
        let failure = error as? APIError
        guard attempt < 2, failure != .unauthorized, failure != .forbidden,
          failure != .invalidConfiguration, !(error is CancellationError)
        else {
          if failure == .unauthorized { throw error }
          return []
        }
        attempt += 1
        try await sleep(max(1, failure?.retryMinimum ?? 1) * Double(attempt))
      }
    }
  }

  /// Presence is optional: a forbidden or failing request leaves rows without a badge.
  private func fetchAuthorStatuses(
    _ ids: [String], client: MattermostAPIClient, token: SessionToken
  ) async throws -> [UserPresence] {
    guard !ids.isEmpty else { return [] }
    do {
      let requested = Set(ids)
      return try await client.userStatuses(ids: ids, token: token)
        .filter { requested.contains($0.userID) }
    } catch {
      if error as? APIError == .unauthorized { throw error }
      return []
    }
  }

  /// Latest known presence: live socket changes first, then navigation and author snapshots.
  /// Nil while disconnected, when the value could be stale.
  public func presence(for userID: String) -> String? {
    guard state == .connected, !userID.isEmpty else { return nil }
    return synchronization.statuses[userID] ?? navigation.statuses[userID]
      ?? authorStatuses[userID]
  }

  private func fetchAvatars(
    _ ids: [String], client: MattermostAPIClient, token: SessionToken
  ) async throws -> [(String, Data)] {
    try await withThrowingTaskGroup(of: (String, Data?).self) { group in
      var iterator = ids.makeIterator()
      func next() {
        guard let id = iterator.next() else { return }
        group.addTask {
          do { return (id, try await client.avatar(userID: id, token: token)) } catch {
            if error as? APIError == .unauthorized { throw error }
            return (id, nil)
          }
        }
      }
      for _ in 0..<4 { next() }
      var loaded: [(String, Data)] = []
      while let (id, data) = try await group.next() {
        if let data { loaded.append((id, data)) }
        next()
      }
      return loaded
    }
  }

  private static let authorCapacity = 1_000
  private static let avatarCapacity = 200

  private func storeAuthor(_ user: MattermostUser) {
    if authors[user.id] == nil, authors.count >= Self.authorCapacity, !authorOrder.isEmpty {
      let oldest = authorOrder.removeFirst()
      authors[oldest] = nil
      avatars[oldest] = nil
      avatarOrder.removeAll { $0 == oldest }
    }
    authorOrder.removeAll { $0 == user.id }
    authorOrder.append(user.id)
    authors[user.id] = user
  }

  private func storeAvatar(_ id: String, _ data: Data) {
    // The signed-in user's picture stays visible in the sidebar, so it is never evicted.
    if avatars[id] == nil, avatars.count >= Self.avatarCapacity,
      let index = avatarOrder.firstIndex(where: { $0 != credential?.userID })
    {
      avatars[avatarOrder.remove(at: index)] = nil
    }
    avatarOrder.removeAll { $0 == id }
    avatarOrder.append(id)
    avatars[id] = data
  }

  /// A profile change evicts that user only; rows reload it when their author disappears.
  private func invalidateAuthor(_ id: String?) {
    guard let id, !id.isEmpty else {
      resetAuthors()
      return
    }
    authors[id] = nil
    avatars[id] = nil
    authorStatuses[id] = nil
    authorOrder.removeAll { $0 == id }
    avatarOrder.removeAll { $0 == id }
  }

  private func resetAuthors() {
    authorGeneration = UUID()
    authorBatch?.cancel()
    authorBatch = nil
    authorQueue = []
    authorRequests = []
    authors = [:]
    avatars = [:]
    authorStatuses = [:]
    authorOrder = []
    avatarOrder = []
    postIcons = [:]
    postIconOrder = []
    postIconRequests = []
    unavailablePostIcons = []
  }

  public func suspend() {
    sleeping = true
    restart(reason: "suspend")
  }

  public func resume() {
    sleeping = false
    restart(reason: "resume")
  }

  /// Call for both reachability and interface changes; no online polling while offline.
  public func networkChanged(available: Bool) {
    guard available == networkAvailable, available else {
      networkAvailable = available
      restart(reason: "network")
      return
    }
    // Wi-Fi rescans and route changes report the same satisfied path repeatedly. A live socket
    // is probed instead of redialed; a dial in progress already uses the current path.
    switch state {
    case .connected, .synchronizing: probeSocket()
    case .suspended, .reconnecting: restart(reason: "network")
    default: break
    }
  }

  private func probeSocket() {
    guard probeWorker == nil, let connection = socket else { return }
    let current = runID
    probeWorker = Task { [weak self] in
      do {
        try await withSocketDeadline(connection, seconds: 5) { try await connection.ping() }
      } catch {
        RealtimeDiagnostics.logger.error(
          "Network probe failed error=\(RealtimeDiagnostics.describe(error), privacy: .public)")
        // Closing the socket lets the run loop reconnect with its normal backoff.
        connection.cancel()
      }
      guard let self, current == runID else { return }
      probeWorker = nil
    }
  }

  private func cancelRun() {
    search.closeContext()
    notifications.invalidateSettings()
    reactions.cancelPending()
    for session in allThreads { session.cancelLoad() }
    runID = UUID()
    acknowledgedRead = nil
    readStateMessage = nil
    worker?.cancel()
    worker = nil
    navigationWorker?.cancel()
    navigationWorker = nil
    navigationTaskID = nil
    isLoadingNavigation = false
    historyWorker?.cancel()
    historyWorker = nil
    historyTaskID = nil
    isLoadingHistory = false
    hasOlderMessages = true
    historyCursor = nil
    historyPermissionDenied = false
    historyMessage = nil
    channelWorker?.cancel()
    channelWorker = nil
    channelTaskID = nil
    isLoadingChannel = false
    probeWorker?.cancel()
    probeWorker = nil
    // Loaded authors survive a run restart; in-flight batches belong to the old run.
    authorGeneration = UUID()
    authorBatch?.cancel()
    authorBatch = nil
    authorQueue = []
    authorRequests = []
    socket?.cancel()
    socket = nil
  }

  private func restart(reason: String) {
    RealtimeDiagnostics.logger.info("Realtime restart reason=\(reason, privacy: .public)")
    cancelRun()
    guard let credential else { return }
    guard !sleeping, networkAvailable else {
      state = .suspended
      return
    }
    let current = runID
    state = .connecting
    worker = Task { [weak self] in
      await self?.run(credential, current: current)
    }
  }

  private func isCurrent(_ current: UUID) -> Bool {
    current == runID && !Task.isCancelled
  }

  private func run(_ credential: SessionCredential, current: UUID) async {
    let cache = storage?.cache
    do {
      if let cache {
        if synchronization.channels.isEmpty {
          let snapshot = try await cache.snapshot()
          guard isCurrent(current) else { return }
          synchronization.restore(snapshot)
          let teams = try await cache.teams()
          guard isCurrent(current) else { return }
          navigation.teams = teams.sorted { ($0.displayName, $0.id) < ($1.displayName, $1.id) }
        } else if let channelID = synchronization.selectedChannelID {
          try await cache.selectChannel(channelID)
          let snapshot = try await cache.snapshot()
          guard isCurrent(current) else { return }
          synchronization.restore(snapshot)
        }
      }
    } catch {
      guard isCurrent(current) else { return }
      cacheMessage = "Could not read local cache. Reconnecting will retry."
    }
    var failures = 0
    while isCurrent(current) {
      if let deadline = retryNotBefore {
        do {
          // Keep server guidance across Retry, sleep/wake and network route changes.
          while deadline.timeIntervalSinceNow > 0 {
            try await sleep(min(deadline.timeIntervalSinceNow, 86_400))
            guard isCurrent(current) else { return }
          }
          retryNotBefore = nil
        } catch { return }
      }
      let connectedAt = Date()
      failurePhase = nil
      lastEventName = nil
      var phase = "identity"
      do {
        let server = try MattermostServer(
          credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost)
        let client = try makeClient(server)
        // A close frame need not explain token expiry. REST verifies identity before each dial.
        let user = try await client.currentUser(token: credential.token)
        guard isCurrent(current) else { return }
        guard user.id == credential.userID, (user.deleteAt ?? 0) == 0 else {
          throw APIError.unauthorized
        }
        try await storage?.cache?.saveIdentity(user, teams: [])
        guard isCurrent(current) else { return }
        phase = "connect"
        var request = URLRequest(url: try server.webSocketURL(), timeoutInterval: 15)
        request.httpShouldHandleCookies = false
        if authentication == .bearerHeader {
          request.setValue(
            "Bearer " + (try credential.token.value), forHTTPHeaderField: "Authorization")
        }
        let connection = transport.connect(request)
        socket = connection
        try await withTaskCancellationHandler {
          try await connected(connection, credential: credential, client: client, current: current)
        } onCancel: {
          connection.cancel()
        }
      } catch {
        guard isCurrent(current) else { return }
        RealtimeDiagnostics.runFailed(
          phase: failurePhase ?? phase, error: error, lastEvent: lastEventName,
          uptime: Date().timeIntervalSince(connectedAt))
        reactions.cancelPending()
        search.closeContext()
        for session in allThreads { session.cancelLoad() }
        historyWorker?.cancel()
        historyWorker = nil
        historyTaskID = nil
        isLoadingHistory = false
        socket?.cancel()
        socket = nil
        navigationWorker?.cancel()
        navigationWorker = nil
        navigationTaskID = nil
        isLoadingNavigation = false
        if error as? APIError == .unauthorized {
          let callback = unauthorized
          stop()
          callback?()
          return
        }
        if error as? APIError == .forbidden || error is MembershipInvalidation
          || historyPermissionDenied
        {
          historyPermissionDenied = false
          resetAuthors()
          clearTeamIcons()
          synchronization.setChannels([])
          search.clearSearch()
          for session in allThreads { session.close() }
          navigation = NavigationSnapshot()
          do { try await storage?.invalidatePermissions() } catch {
            cacheMessage = "Permission cleanup failed. Synchronization will retry."
          }
          guard isCurrent(current) else { return }
        }
        if error as? WebSocketFailure == .capacityExceeded { synchronization.resetWindow() }
        if error is PersistenceError {
          cacheMessage = "Could not save local cache. Synchronization will retry."
        }
        // Reset backoff only after a stable connection, never on a short-lived hello.
        if Date().timeIntervalSince(connectedAt) >= 60 { failures = 0 }
        state = .reconnecting
        connectionMessage =
          (error as? APIError)?.recoveryMessage
          ?? "Connection interrupted. Recovering recent messages automatically."
        if let minimum = (error as? APIError)?.retryMinimum {
          retryNotBefore = Date().addingTimeInterval(minimum)
        }
        let delay = WebSocketBackoff().delay(attempt: failures, randomUnit: random())
        failures = min(failures + 1, 5)
        do { try await sleep(delay) } catch { return }
      }
    }
  }

  private func connected(
    _ connection: any WebSocketConnection, credential: SessionCredential,
    client: MattermostAPIClient, current: UUID
  ) async throws {
    let authentication = authentication
    failurePhase = "handshake"
    let handshake = try await withSocketDeadline(connection, seconds: 15) {
      if authentication == .challenge {
        let challenge = AuthenticationChallenge(
          data: .init(token: try credential.token.value))
        try await connection.send(JSONEncoder().encode(challenge))
      }
      var sequence = WebSocketSequence()
      var pending: [WebSocketEvent] = []
      var hello = false
      var authenticated = authentication == .bearerHeader
      while !hello || !authenticated {
        let event = try WebSocketEvent.decode(await connection.receive())
        if event.replySequence == 1 {
          guard event.status == "OK" else { throw APIError.unauthorized }
          authenticated = true
        } else if try sequence.accept(event) {
          if !hello {
            guard event.event == "hello" else { throw WebSocketFailure.malformedMessage }
            hello = true
          } else {
            guard pending.count < 200 else { throw WebSocketFailure.capacityExceeded }
            pending.append(event)
          }
        }
      }
      return AuthenticatedSocket(sequence: sequence, pending: pending)
    }
    guard isCurrent(current) else { throw CancellationError() }
    failurePhase = "pending-events"
    state = .synchronizing
    synchronization.beginRecovery()
    for event in handshake.pending {
      lastEventName = event.event
      try checkPermissions(event, userID: credential.userID)
      if try await persist(event, current: current) {
        guard isCurrent(current) else { throw CancellationError() }
        try synchronization.apply(event, origin: .recovery, userID: credential.userID)
        try notifications.accept(event, origin: .recovery)
      }
    }
    failurePhase = nil
    try await withThrowingTaskGroup(of: Void.self) { group in
      group.addTask {
        do {
          try await self.readEvents(
            connection, sequence: handshake.sequence, userID: credential.userID, current: current)
        } catch {
          await self.noteFailure("events")
          throw error
        }
      }
      group.addTask {
        do {
          try await self.reconcile(client: client, credential: credential, current: current)
        } catch {
          await self.noteFailure("reconcile")
          throw error
        }
      }
      group.addTask {
        do { try await self.heartbeat(connection, current: current) } catch {
          await self.noteFailure("heartbeat")
          throw error
        }
      }
      defer {
        group.cancelAll()
        connection.cancel()
      }
      while try await group.next() != nil {}
    }
  }

  /// The first failing child names the phase; siblings then fail from cancellation.
  private func noteFailure(_ phase: String) {
    if failurePhase == nil { failurePhase = phase }
  }

  private func readEvents(
    _ connection: any WebSocketConnection, sequence initial: WebSocketSequence,
    userID: String, current: UUID
  ) async throws {
    var sequence = initial
    while !Task.isCancelled {
      let event = try WebSocketEvent.decode(await connection.receive())
      guard isCurrent(current) else { return }
      lastEventName = event.event ?? "reply"
      guard try sequence.accept(event) else { continue }
      if event.event == "hello" { throw WebSocketFailure.sequenceGap }
      if ["preferences_changed", "preference_changed", "channel_member_updated", "user_updated"]
        .contains(event.event ?? "")
      {
        notifications.invalidateSettings()
      }
      let preferences = event.changedPreferences
      if !preferences.isEmpty {
        emojiPreferences.observe(preferences, deleted: event.event == "preferences_deleted")
      }
      if event.event == "user_updated" {
        invalidateAuthor(event.data?.updatedUserID)
        status.observeProfileChange(userID: event.data?.updatedUserID)
      }
      if event.event == "status_change" {
        status.observe(userID: event.data?.userID, status: event.data?.status)
      }
      if ["thread_updated", "thread_read_changed"].contains(event.event ?? "") {
        threadInbox.apply(event, teamIDs: navigation.teams.map(\.id))
      }
      if event.event == "thread_follow_changed", let id = event.data?.threadID, !id.isEmpty,
        let following = event.data?.followState
      {
        observeThreadFollow(id, following: following)
      }
      try checkPermissions(event, userID: userID)
      guard try await persist(event, current: current) else { continue }
      guard isCurrent(current) else { return }
      let refresh = try synchronization.apply(
        event, origin: state == .connected ? .live : .recovery, userID: userID)
      try notifications.accept(event, origin: state == .connected ? .live : .recovery)
      // Membership and metadata changes refresh navigation over REST. Busy servers broadcast
      // them constantly for other users, so they must never tear down the socket.
      if refresh
        || [
          "posted", "post_deleted", "channel_viewed", "multiple_channels_viewed", "post_unread",
          "thread_read_changed",
          "preferences_changed", "preference_changed", "channel_member_updated", "user_updated",
        ].contains(event.event ?? "")
      {
        scheduleNavigationRefresh(current: current)
      }
    }
  }

  private func heartbeat(_ connection: any WebSocketConnection, current: UUID) async throws {
    var ticks = 0
    // Per socket: a reconnect reports again on the first active tick.
    var activity = ActivityReporter()
    while !Task.isCancelled {
      try await Task.sleep(for: .seconds(5))
      guard isCurrent(current) else { return }
      synchronization.expireTyping()
      ticks += 1
      if let message = activity.message(idle: idleTime(), now: Date()) {
        try await withSocketDeadline(connection, seconds: 10) { try await connection.send(message) }
      }
      if ticks % 4 == 0 {
        try await withSocketDeadline(connection, seconds: 10) { try await connection.ping() }
      }
      if ticks % 720 == 0 {
        await storage?.maintain(activeChannelID: synchronization.selectedChannelID)
      }
    }
  }

  private func reconcile(
    client: MattermostAPIClient, credential: SessionCredential, current: UUID
  ) async throws {
    let token = try credential.token
    let teams = try await client.teams(token: token)
    let joined = try await client.sidebarChannels(userID: credential.userID, token: token)
    let channels = Dictionary(joined.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
    guard isCurrent(current) else { throw CancellationError() }
    let cache = storage?.cache
    if let cache {
      let user = try await client.currentUser(token: token)
      guard isCurrent(current) else { throw CancellationError() }
      try await cache.saveIdentity(user, teams: teams)
    }
    guard isCurrent(current) else { throw CancellationError() }
    try await cache?.replaceChannels(Array(channels.values))
    guard isCurrent(current) else { throw CancellationError() }
    synchronization.setChannels(Array(channels.values))
    navigation.teams = teams.sorted { ($0.displayName, $0.id) < ($1.displayName, $1.id) }
    // A selection change during recovery leaves this import stale; the channel loader owns it.
    _ = try await importLatestPage(client: client, token: token, current: current)
    guard isCurrent(current) else { throw CancellationError() }
    state = .connected
    status.refresh()
    refreshThreadInbox()
    // Each (re)connect catches tone changes missed while offline and retries unsaved choices.
    Task { [emojiPreferences] in await emojiPreferences.load() }
    connectionMessage = nil
    for session in allThreads {
      if let channelID = session.channelID, !channels.keys.contains(channelID) {
        session.close()
      } else {
        session.refresh()
      }
    }
    if let channelID = search.contextChannelID, !channels.keys.contains(channelID) {
      search.closeContext()
    }
    cacheMessage = nil
    scheduleNavigationRefresh(current: current)
  }

  /// Imports the selected channel's latest page. Returns false when the selection or window
  /// changed meanwhile, so the page was discarded.
  private func importLatestPage(
    client: MattermostAPIClient, token: SessionToken, current: UUID
  ) async throws -> Bool {
    guard let ticket = synchronization.beginImport() else { return true }
    let cache = storage?.cache
    try await cache?.selectChannel(ticket.channelID)
    let priorIDs = Set(synchronization.posts.map(\.id))
    let cacheTicket = try await cache?.beginImport() ?? .max
    let page = try await client.channelPosts(
      channelID: ticket.channelID, page: PostPage(size: 200), token: token
    ).latestWindow(channelID: ticket.channelID, limit: 200)
    let reactions = try await client.recoverReactions(page, token: token)
    guard isCurrent(current) else { throw CancellationError() }
    guard ticket.channelID == synchronization.selectedChannelID else { return false }
    let checkpoint = UUID()
    try await cache?.importPosts(
      Array(page.posts.values), channelID: ticket.channelID,
      checkpoint: checkpoint, authoritativeWindow: priorIDs, ticket: cacheTicket,
      reactions: reactions)
    var visiblePage = page
    if let cache {
      let stored = try await cache.recentPosts(channelID: ticket.channelID)
      visiblePage = ChannelPosts(
        order: stored.map(\.id),
        posts: Dictionary(uniqueKeysWithValues: stored.map { ($0.id, $0) }))
    }
    guard isCurrent(current) else { throw CancellationError() }
    return synchronization.commit(
      visiblePage, reactions: reactions, ticket: ticket, checkpoint: checkpoint)
  }

  /// Switch channels on the live socket: cancel channel-scoped work, show the cached window,
  /// then import the latest page. Any failure falls back to full recovery, which also owns
  /// permission cleanup.
  private func loadSelectedChannel(_ credential: SessionCredential) {
    let current = runID
    let taskID = UUID()
    acknowledgedRead = nil
    readStateMessage = nil
    historyWorker?.cancel()
    historyWorker = nil
    historyTaskID = nil
    isLoadingHistory = false
    hasOlderMessages = true
    historyCursor = nil
    historyMessage = nil
    channelWorker?.cancel()
    channelTaskID = taskID
    isLoadingChannel = true
    channelWorker = Task { [weak self] in
      guard let self else { return }
      defer {
        if current == runID, channelTaskID == taskID {
          channelWorker = nil
          channelTaskID = nil
          isLoadingChannel = false
        }
      }
      do {
        if let cache = storage?.cache, let channelID = synchronization.selectedChannelID {
          try await cache.selectChannel(channelID)
          let snapshot = try await cache.snapshot()
          guard isCurrent(current), channelTaskID == taskID else { return }
          if snapshot.selectedChannelID == synchronization.selectedChannelID {
            synchronization.restore(snapshot)
          }
        }
        let server = try MattermostServer(
          credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost)
        let client = try makeClient(server)
        _ = try await importLatestPage(client: client, token: credential.token, current: current)
      } catch {
        guard isCurrent(current), channelTaskID == taskID else { return }
        RealtimeDiagnostics.runFailed(
          phase: "channel-switch", error: error, lastEvent: lastEventName, uptime: 0)
        if error as? APIError == .unauthorized {
          let callback = unauthorized
          stop()
          callback?()
          return
        }
        restart(reason: "channel-switch-failed")
      }
    }
  }

  /// Coalesce event bursts; an event arriving during a request gets another authoritative pass.
  private func scheduleNavigationRefresh(current: UUID) {
    navigationRevision &+= 1
    guard navigationWorker == nil, let credential else { return }
    let taskID = UUID()
    navigationTaskID = taskID
    navigationWorker = Task { [weak self] in
      guard let self else { return }
      defer {
        if current == runID, navigationTaskID == taskID {
          navigationWorker = nil
          navigationTaskID = nil
          isLoadingNavigation = false
        }
      }
      while isCurrent(current) {
        let revision = navigationRevision
        do {
          try await Task.sleep(for: .milliseconds(500))
          guard isCurrent(current) else { return }
          isLoadingNavigation = true
          let server = try MattermostServer(
            credential.serverAddress, allowInsecureLocalhost: allowInsecureLocalhost)
          let client = try makeClient(server)
          var snapshot = NavigationSnapshot()
          let notificationUser = try await client.currentUser(token: credential.token)
          var notificationMembers: [String: NavigationMembership] = [:]
          snapshot.teams = try await client.teams(token: credential.token)
            .sorted { ($0.displayName, $0.id) < ($1.displayName, $1.id) }
          guard isCurrent(current) else { return }
          let joined = try await client.sidebarChannels(
            userID: credential.userID, token: credential.token)
          let indexed = Dictionary(joined.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
          for team in snapshot.teams {
            let members = try await client.channelMemberships(
              teamID: team.id, token: credential.token)
            for member in members {
              notificationMembers[member.channelID] = member
              if let channel = indexed[member.channelID] {
                snapshot.badges[channel.id] = NavigationSnapshot.badge(
                  channel: channel, member: member, collapsedThreads: groupsByThread)
              }
            }
            guard isCurrent(current) else { return }
          }
          // Teamless accounts also have DMs. Team membership endpoints cannot cover them.
          for channel in joined
          where (channel.type == "D" || channel.type == "G")
            && snapshot.badges[channel.id] == nil
          {
            let member = try await client.channelMember(
              channelID: channel.id, token: credential.token)
            notificationMembers[member.channelID] = member
            snapshot.badges[channel.id] = NavigationSnapshot.badge(
              channel: channel, member: member, collapsedThreads: groupsByThread)
            guard isCurrent(current) else { return }
          }
          let ids = Array(
            Set(
              joined.filter { $0.type == "D" }
                .flatMap { $0.name.components(separatedBy: "__") }
                .filter { !$0.isEmpty && $0 != credential.userID })
          ).sorted()
          for offset in stride(from: 0, to: ids.count, by: 200) {
            let batch = Array(ids[offset..<min(offset + 200, ids.count)])
            for user in try await client.users(ids: batch, token: credential.token) {
              snapshot.users[user.id] = user
            }
            guard isCurrent(current) else { return }
          }
          // Group titles name members by username. Profiles add display names when available.
          let known = Set(snapshot.users.values.map { $0.username.lowercased() })
          let usernames = Array(
            Set(
              joined.filter { $0.type == "G" }
                .flatMap { $0.displayName.split(separator: ",") }
                .map { $0.trimmingCharacters(in: .whitespaces).lowercased() }
                .filter { !$0.isEmpty && !known.contains($0) })
          ).sorted()
          for offset in stride(from: 0, to: usernames.count, by: 200) {
            let batch = Array(usernames[offset..<min(offset + 200, usernames.count)])
            do {
              for user in try await client.users(usernames: batch, token: credential.token)
              where user.id != credential.userID {
                snapshot.users[user.id] = user
              }
            } catch {
              if error as? APIError == .unauthorized { throw error }
            }
            guard isCurrent(current) else { return }
          }
          // Presence is optional; forbidden/unsupported presence must not hide conversations.
          let presenceIDs = ids + [credential.userID]
          for offset in stride(from: 0, to: presenceIDs.count, by: 200) {
            do {
              for status in try await client.userStatuses(
                ids: Array(presenceIDs[offset..<min(offset + 200, presenceIDs.count)]),
                token: credential.token)
              {
                snapshot.statuses[status.userID] = status.status
              }
            } catch {
              if error as? APIError == .unauthorized { throw error }
            }
            guard isCurrent(current) else { return }
          }
          try await storage?.cache?.replaceChannels(joined)
          guard isCurrent(current) else { return }
          let selected = synchronization.selectedChannelID
          synchronization.setChannels(joined)
          if navigation != snapshot { navigation = snapshot }
          notifications.configure(
            user: notificationUser, channels: joined, members: notificationMembers,
            navigation: snapshot)
          navigationMessage = nil
          if selected != synchronization.selectedChannelID {
            restart(reason: "navigation-selection")
            return
          }
        } catch {
          guard isCurrent(current) else { return }
          if error as? APIError == .unauthorized {
            let callback = unauthorized
            stop()
            callback?()
            return
          }
          navigationMessage =
            "Could not refresh unread counts or conversation names. Retry to reconnect."
        }
        // Publish each completed snapshot, then repeat if events arrived during the request.
        // Dropping every dirty pass would freeze badges in continuously busy channels.
        if revision == navigationRevision { return }
      }
    }
  }

  private func persist(_ event: WebSocketEvent, current: UUID) async throws -> Bool {
    guard isCurrent(current) else { throw CancellationError() }
    let cache = storage?.cache
    switch event.event {
    case "posted", "post_edited", "post_deleted":
      let post = try event.embedded(event.data?.post, as: MattermostPost.self)
      await composition.observe(post)
      for session in allThreads { await session.composition.observe(post) }
      guard isCurrent(current) else { throw CancellationError() }
      let deleted = event.event == "post_deleted" || post.deleteAt > 0
      try await cache?.importPosts(
        [post], channelID: post.channelID,
        deletedIDs: deleted ? [post.id] : [])
      guard isCurrent(current) else { throw CancellationError() }
      if !deleted, let cache {
        let accepted = try await cache.post(id: post.id)
        guard isCurrent(current) else { throw CancellationError() }
        guard accepted == post else { return false }
      }
      for session in allThreads {
        session.observe(
          post, deleted: deleted, live: state == .connected && event.event == "posted")
      }
      threadInbox.observe(
        post, deleted: deleted, live: state == .connected && event.event == "posted",
        reading: allThreads.contains { $0.isReadingLatest(post.rootID) })
      search.observe(post, deleted: deleted)
      pinned.observe(post, deleted: deleted)
    case "reaction_added", "reaction_removed":
      let reaction = try event.embedded(event.data?.reaction, as: MattermostReaction.self)
      reactions.observe(reaction)
      if let channelID = synchronization.selectedChannelID,
        synchronization.posts.contains(where: { $0.id == reaction.postID })
      {
        try await cache?.applyReaction(
          reaction, added: event.event == "reaction_added", channelID: channelID)
      }
      guard isCurrent(current) else { throw CancellationError() }
      for session in allThreads {
        try session.observeReaction(reaction, added: event.event == "reaction_added")
      }
    default: break
    }
    return true
  }

  /// "Group messages by thread": hides replies from channel timelines and tracks unread threads.
  /// Like the official clients, this also sets the account's Collapsed Reply Threads display
  /// preference, so the server keeps per-thread read state instead of clearing it on channel view.
  public func setGroupsByThread(_ enabled: Bool) {
    guard enabled != groupsByThread else { return }
    groupsByThread = enabled
    threadInbox.setEnabled(enabled)
    pendingThreadPreference = enabled
    guard state == .connected else { return }
    refreshThreadInbox()
    // Channel badges switch between root-only and total counts.
    scheduleNavigationRefresh(current: runID)
  }

  private func refreshThreadInbox() {
    guard let credential, let client = threadClient else { return }
    if let enabled = pendingThreadPreference {
      pendingThreadPreference = nil
      let current = runID
      Task { [weak self] in
        do {
          try await client.setCollapsedReplyThreads(
            enabled, userID: credential.userID, token: credential.token)
          guard let self, self.isCurrent(current), enabled else { return }
          // The server tracks threads from now on; read its current state.
          self.threadInbox.refresh(teamIDs: self.navigation.teams.map(\.id))
        } catch {
          guard let self, self.isCurrent(current) else { return }
          if error as? APIError == .unauthorized {
            let callback = self.unauthorized
            self.stop()
            callback?()
          } else {
            if self.pendingThreadPreference == nil { self.pendingThreadPreference = enabled }
          }
        }
      }
    }
    if groupsByThread { threadInbox.refresh(teamIDs: navigation.teams.map(\.id)) }
  }

  private func acceptComposition(
    _ post: MattermostPost, deleted: Bool, credential: SessionCredential
  ) async throws {
    let current = runID
    try await storage?.cache?.importPosts(
      [post], channelID: post.channelID, deletedIDs: deleted ? [post.id] : [])
    guard self.credential == credential, current == runID else {
      throw AuthenticationError.staleSession
    }
    for session in allThreads { session.observe(post, deleted: deleted, live: false) }
    threadInbox.observe(post, deleted: deleted, live: false, reading: false)
    search.observe(post, deleted: deleted)
    pinned.observe(post, deleted: deleted)
    let encoded = String(decoding: try JSONEncoder().encode(post), as: UTF8.self)
    let bytes = try JSONSerialization.data(withJSONObject: [
      "event": deleted ? "post_deleted" : "post_edited", "data": ["post": encoded],
    ])
    try synchronization.apply(
      WebSocketEvent.decode(bytes), origin: .recovery, userID: credential.userID)
  }

  /// Invalidate only when the event revokes this account's access. Missing targeting data is
  /// treated as affecting this account.
  private func checkPermissions(_ event: WebSocketEvent, userID: String) throws {
    let affected: Bool
    switch event.event {
    case "user_removed", "leave_team":
      // Channel/team broadcasts name the removed user in data; the copy sent to the removed
      // user carries only the broadcast user.
      let target = event.data?.userID.flatMap { $0.isEmpty ? nil : $0 }
      let recipient = event.broadcast?.userID.flatMap { $0.isEmpty ? nil : $0 }
      affected = target == userID || recipient == userID || (target == nil && recipient == nil)
    case "channel_deleted":
      let id = event.data?.channelID.flatMap { $0.isEmpty ? nil : $0 }
      affected = id.map { id in synchronization.channels.contains { $0.id == id } } ?? true
    case "delete_team":
      affected = true
    default:
      affected = false
    }
    if affected {
      synchronization.setChannels([])
      search.clearSearch()
      search.closeContext()
      for session in allThreads { session.close() }
      // Throw first to cancel and join concurrent REST work. Purge afterwards in the run loop,
      // preventing an in-flight membership response from repopulating revoked cache content.
      throw MembershipInvalidation.refreshRequired
    }
  }

}
