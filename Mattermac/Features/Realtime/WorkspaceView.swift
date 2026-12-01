import MattermacCore
import SwiftUI

struct WorkspaceView: View {
  let realtime: RealtimeSession
  let user: MattermostUser?
  let serverAddress: String
  @AppStorage("showTeamLabels") private var showTeamLabels = false
  @AppStorage("trustedIconDomains") private var trustedIconDomainsText = ""
  @AppStorage private var favoriteChannelIDsData: Data
  /// Last opened channel or conversation per team, scoped like favorites.
  @AppStorage private var lastChannelByTeamData: Data
  @State private var selectedTeamID: String?
  @State private var columnVisibility: NavigationSplitViewVisibility = .all
  @State private var showingNewConversation = false
  @State private var membersChannel: MattermostChannel?
  @State private var settingsChannel: MattermostChannel?
  /// Each conversation opens with its header collapsed.
  @State private var isHeaderExpanded = false
  @State private var showingSearch = false
  @State private var channelQuery = ""
  @FocusState private var focus: WorkspaceFocus?

  init(realtime: RealtimeSession, user: MattermostUser?, serverAddress: String) {
    self.realtime = realtime
    self.user = user
    self.serverAddress = serverAddress
    // Scope local favorites to the signed-in account, including its server.
    let account = [serverAddress, user?.id ?? ""]
    let key = (try? JSONEncoder().encode(account))?.base64EncodedString() ?? ""
    _favoriteChannelIDsData = AppStorage(wrappedValue: Data(), "favoriteChannelIDs.\(key)")
    _lastChannelByTeamData = AppStorage(wrappedValue: Data(), "lastChannelByTeam.\(key)")
  }

  private var favoriteChannelIDs: Set<String> {
    Set((try? JSONDecoder().decode([String].self, from: favoriteChannelIDsData)) ?? [])
  }

  private var channels: [MattermostChannel] {
    let visible = realtime.synchronization.channels.filter {
      $0.teamID == selectedTeamID || $0.type == "D" || $0.type == "G"
    }
    return visible.filter { $0.type != "D" && $0.type != "G" }
      + NavigationSnapshot.recentConversations(visible.filter { $0.type == "D" || $0.type == "G" })
  }

  private func title(for channel: MattermostChannel) -> String {
    realtime.navigation.title(
      for: channel, currentUserID: user?.id ?? "", currentUsername: user?.username ?? "")
  }

  private var selectedChannel: MattermostChannel? {
    channels.first { $0.id == realtime.synchronization.selectedChannelID }
  }

  private var filteredChannels: [MattermostChannel] {
    let query = channelQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    return channels.filter {
      query.isEmpty || $0.name.localizedStandardContains(query)
        || title(for: $0)
          .localizedStandardContains(query)
    }
  }

  var body: some View {
    VStack(spacing: 0) {
      workspace
      if let message = realtime.channelActionMessage {
        Text(message)
          .font(.callout)
          .foregroundStyle(.red)
          .padding(8)
          .accessibilityLabel(message)
      }
      Divider()
      WorkspaceConnectionStatusView(realtime: realtime, serverAddress: serverAddress)
    }
  }

  private var workspace: some View {
    NavigationSplitView(columnVisibility: $columnVisibility) {
      VStack(spacing: 0) {
        List(selection: Binding(get: { selectedTeamID }, set: selectTeam)) {
          Section {
            ForEach(realtime.navigation.teams) { team in
              let title = team.displayName.isEmpty ? team.name : team.displayName
              VStack(spacing: 4) {
                Group {
                  if let data = realtime.teamIcons[team.id], let image = NSImage(data: data) {
                    Image(nsImage: image).resizable().scaledToFit()
                      .frame(width: 40, height: 40)
                      .clipShape(RoundedRectangle(cornerRadius: 4))
                  } else {
                    Text(String(title.prefix(2)).uppercased())
                      .font(.system(size: 14, weight: .semibold))
                      .foregroundStyle(.secondary)
                      .frame(width: 40, height: 40)
                      .background(Color.secondary.opacity(0.15))
                      .clipShape(RoundedRectangle(cornerRadius: 4))
                  }
                }
                .accessibilityLabel(title)
                .overlay(alignment: .topTrailing) {
                  if realtime.synchronization.channels.contains(where: {
                    $0.teamID == team.id && realtime.navigation.badges[$0.id]?.unread == true
                  }) {
                    Image(systemName: "circle.fill")
                      .font(.system(size: 8))
                      .foregroundStyle(Color.green)
                      // Rasterize the badge so sidebar vibrancy cannot blend it with the icon.
                      .drawingGroup()
                      .offset(x: 3, y: -3)
                      .accessibilityLabel("Unread channels")
                  }
                }
                if showTeamLabels {
                  Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .frame(maxWidth: 65)
                }
              }
              .frame(maxWidth: .infinity, alignment: .center)
              .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
              .listRowSeparator(.hidden)
              .help(title)
              .tag(team.id)
              .task { await realtime.loadTeamIcon(team.id) }
            }
          }
          .listSectionSeparator(.hidden)
        }
        .listStyle(.plain)
        .contentMargins(.horizontal, 0, for: .scrollContent)
        .focused($focus, equals: .teams)
        .accessibilityLabel("Teams")
        .overlay {
          if realtime.navigation.teams.isEmpty {
            if realtime.state == .connecting || realtime.state == .synchronizing {
              ProgressView("Loading teams…")
            } else {
              Text("No teams available").foregroundStyle(.secondary).padding()
            }
          }
        }
      }
      .navigationSplitViewColumnWidth(65)
    } content: {
      VStack(spacing: 0) {
        TextField("Find channel or conversation", text: $channelQuery)
          .textFieldStyle(.roundedBorder)
          .focused($focus, equals: .channelSearch)
          .accessibilityLabel("Find channel or conversation")
          .onSubmit {
            if let channel = filteredChannels.first {
              realtime.selectChannel(channel.id)
              focus = .channels
            }
          }
          .onExitCommand {
            channelQuery = ""
            focus = .channels
          }
          .padding(8)
        List(
          selection: Binding(
            get: { selectedChannel?.id },
            set: { if let id = $0 { realtime.selectChannel(id) } })
        ) {
          ForEach(ChannelGroup.allCases, id: \.self) { group in
            let favorites = favoriteChannelIDs
            let items = filteredChannels.filter { group.contains($0, favoriteIDs: favorites) }
            Section(group.rawValue) {
              ForEach(items) { channel in
                let peer = peerID(for: channel)
                ChannelSidebarRow(
                  realtime: realtime,
                  channel: channel,
                  title: title(for: channel),
                  badge: realtime.navigation.badges[channel.id],
                  presence: presence(for: channel),
                  peerID: peer,
                  customStatus: customStatus(for: peer)
                )
                .equatable()
                .tag(channel.id)
                .contextMenu {
                  Button(
                    favorites.contains(channel.id) ? "Remove from Favorites" : "Add to Favorites",
                    systemImage: favorites.contains(channel.id) ? "star.slash" : "star"
                  ) {
                    toggleFavorite(channel.id)
                  }
                  Divider()
                  if channel.type == "D" || channel.type == "G" {
                    Button("Close conversation", systemImage: "xmark") {
                      Task { await realtime.dismissChannel(channel.id) }
                    }
                    .disabled(
                      realtime.state != .connected
                        || realtime.pendingChannelActions.contains(channel.id))
                  } else {
                    Button("Leave channel", systemImage: "rectangle.portrait.and.arrow.right") {
                      Task { await realtime.dismissChannel(channel.id) }
                    }
                    .disabled(
                      realtime.state != .connected
                        || realtime.pendingChannelActions.contains(channel.id))
                  }
                }
              }
            }
          }
        }
        .listStyle(.sidebar)
        .focused($focus, equals: .channels)
        .accessibilityLabel("Channels and conversations")
        .overlay {
          if filteredChannels.isEmpty {
            if !channelQuery.isEmpty {
              ContentUnavailableView.search(text: channelQuery)
            } else {
              if realtime.state == .connecting || realtime.state == .synchronizing {
                ProgressView("Loading channels…")
              } else {
                ContentUnavailableView(
                  "No channels", systemImage: "number",
                  description: Text("Choose a team or join a channel on your Mattermost server."))
              }
            }
          }
        }
      }
      .navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 360)
    } detail: {
      Group {
        if let selectedChannel {
          VStack(spacing: 0) {
            HStack(spacing: 8) {
              let isFavorite = favoriteChannelIDs.contains(selectedChannel.id)
              Button {
                toggleFavorite(selectedChannel.id)
              } label: {
                Image(systemName: isFavorite ? "star.fill" : "star")
                  .foregroundStyle(isFavorite ? Color.yellow : Color.secondary)
                  .font(.title3)
              }
              .buttonStyle(.plain)
              .help(isFavorite ? "Remove from Favorites" : "Add to Favorites")
              .accessibilityLabel(isFavorite ? "Remove from Favorites" : "Add to Favorites")
              // Direct and group conversations have no editable name, header, or privacy.
              if selectedChannel.type == "O" || selectedChannel.type == "P" {
                Button {
                  settingsChannel = selectedChannel
                } label: {
                  Text(title(for: selectedChannel))
                    .font(.title2).lineLimit(1)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("Channel Settings")
                .accessibilityHint("Opens channel settings")
                .layoutPriority(1)
              } else {
                Text(title(for: selectedChannel))
                  .font(.title2).lineLimit(1)
                  .layoutPriority(1)
              }
              let isMuted = realtime.navigation.badges[selectedChannel.id]?.muted == true
              Button {
                Task { await realtime.setChannelMuted(!isMuted, channelID: selectedChannel.id) }
              } label: {
                Image(systemName: isMuted ? "bell.slash" : "bell")
                  .foregroundStyle(.secondary)
                  .font(.title3)
              }
              .buttonStyle(.plain)
              .disabled(
                realtime.state != .connected
                  || realtime.pendingChannelActions.contains(selectedChannel.id)
              )
              .help(isMuted ? "Unmute Channel" : "Mute Channel")
              .accessibilityLabel(isMuted ? "Unmute Channel" : "Mute Channel")
              // Direct and group conversations have a fixed membership.
              if selectedChannel.type != "D" && selectedChannel.type != "G" {
                Button {
                  membersChannel = selectedChannel
                } label: {
                  Image(systemName: "person.2")
                    .foregroundStyle(.secondary)
                    .font(.title3)
                }
                .buttonStyle(.plain)
                .disabled(realtime.state != .connected)
                .help("Channel Members")
                .accessibilityLabel("Channel Members")
              }
              PinnedMessagesButton(realtime: realtime, channelID: selectedChannel.id)
              ChannelHeaderLine(
                header: selectedChannel.header ?? "", isExpanded: $isHeaderExpanded)
              Spacer(minLength: 0)
            }
            .padding()
            if isHeaderExpanded, let header = selectedChannel.header {
              ChannelHeaderBlock(header: header)
                .padding([.horizontal, .bottom])
            }
            Divider()
            RealtimeView(realtime: realtime).padding()
          }
        } else {
          ContentUnavailableView(
            "Select a conversation", systemImage: "bubble.left.and.bubble.right",
            description: Text("Choose a channel or direct message from the sidebar."))
        }
      }
      // Scoped to the detail column so items align with the message list, not the window.
      .toolbar { workspaceToolbar }
    }
    .navigationTitle("Mattermac")
    // The window title would sit between the account controls and the actions.
    .toolbar(removing: .title)
    .sheet(item: $settingsChannel) { channel in
      ChannelSettingsView(session: realtime.channelSettings, channel: channel)
    }
    .sheet(item: $membersChannel) { channel in
      ChannelMembersView(
        session: realtime.channelMembers, channelID: channel.id,
        title: title(for: channel))
    }
    .sheet(isPresented: $showingNewConversation) {
      NewConversationView(session: realtime.directMessages)
    }
    .sheet(isPresented: $showingSearch) { MessageSearchView(realtime: realtime) }
    .focusedSceneValue(
      \.workspaceActions,
      WorkspaceActions(
        focusTeams: {
          columnVisibility = .all
          focus = .teams
        },
        focusChannels: {
          columnVisibility = .all
          focus = .channels
        },
        nextChannel: { moveChannel(by: 1) }, previousChannel: { moveChannel(by: -1) },
        reconnect: { realtime.retry() }, searchMessages: { showingSearch = true },
        searchChannels: {
          columnVisibility = .all
          focus = .channelSearch
        })
    )
    .onChange(of: realtime.synchronization.selectedChannelID, initial: true) { _, _ in
      alignTeam()
      rememberSelection()
      isHeaderExpanded = false
    }
    .onChange(of: realtime.navigation.teams) { _, _ in alignTeam() }
    .onChange(of: selectedTeamID, initial: true) { _, id in realtime.preferredTeamID = id }
    .onChange(of: trustedIconDomainsText, initial: true) { _, text in
      realtime.trustedIconDomains = TrustedIconDomains.parse(text)
    }
  }

  /// Account and status on the leading edge; workspace actions on the trailing edge.
  @ToolbarContentBuilder private var workspaceToolbar: some ToolbarContent {
    ToolbarItem(placement: .navigation) {
      AccountStatusView(realtime: realtime, user: user)
    }
    ToolbarItemGroup(placement: .primaryAction) {
      Button("Search messages", systemImage: "magnifyingglass") { showingSearch = true }
      Button("New conversation", systemImage: "square.and.pencil") {
        showingNewConversation = true
      }
      .keyboardShortcut("n", modifiers: [.command, .shift])
      Button("Reconnect", systemImage: "arrow.clockwise") { realtime.retry() }
    }
  }

  private func alignTeam() {
    let teams = realtime.navigation.teams
    if let channel = realtime.synchronization.channels.first(where: {
      $0.id == realtime.synchronization.selectedChannelID
    }), teams.contains(where: { $0.id == channel.teamID }) {
      selectedTeamID = channel.teamID
    } else if !teams.contains(where: { $0.id == selectedTeamID }) {
      selectedTeamID = teams.first?.id
    }
  }

  private func presence(for channel: MattermostChannel) -> String? {
    peerID(for: channel).flatMap(realtime.presence(for:))
  }

  /// The other participant of a direct message; the signed-in user for a self conversation.
  private func peerID(for channel: MattermostChannel) -> String? {
    guard channel.type == "D" else { return nil }
    let ids = channel.name.components(separatedBy: "__").filter { !$0.isEmpty }
    guard ids.count == 2 else { return nil }
    return ids.first { $0 != user?.id } ?? user?.id
  }

  private func customStatus(for userID: String?) -> CustomStatus? {
    guard let userID else { return nil }
    if userID == user?.id { return realtime.status.visibleCustomStatus }
    let profile = realtime.authors[userID] ?? realtime.navigation.users[userID]
    return profile?.visibleCustomStatus()
  }

  private func selectTeam(_ id: String?) {
    guard let id, id != selectedTeamID else { return }
    selectedTeamID = id
    channelQuery = ""
    let available = realtime.synchronization.channels
    // Restore the team's last channel or conversation while it is still joined.
    if let remembered = lastChannelByTeam[id],
      let channel = available.first(where: { $0.id == remembered }),
      channel.teamID == id || channel.type == "D" || channel.type == "G"
    {
      realtime.selectChannel(channel.id)
    } else if let channel = available.first(where: { $0.teamID == id }) {
      realtime.selectChannel(channel.id)
    }
  }

  private var lastChannelByTeam: [String: String] {
    (try? JSONDecoder().decode([String: String].self, from: lastChannelByTeamData)) ?? [:]
  }

  private func rememberSelection() {
    guard let teamID = selectedTeamID, let channelID = realtime.synchronization.selectedChannelID,
      let channel = realtime.synchronization.channels.first(where: { $0.id == channelID }),
      channel.teamID == teamID || channel.type == "D" || channel.type == "G"
    else { return }
    var values = lastChannelByTeam
    guard values[teamID] != channelID else { return }
    values[teamID] = channelID
    if let data = try? JSONEncoder().encode(values) { lastChannelByTeamData = data }
  }

  private func moveChannel(by offset: Int) {
    let favorites = favoriteChannelIDs
    let ordered = ChannelGroup.allCases.flatMap { group in
      channels.filter { group.contains($0, favoriteIDs: favorites) }
    }
    guard !ordered.isEmpty else { return }
    let index =
      ordered.firstIndex { $0.id == selectedChannel?.id }
      ?? (offset > 0 ? -1 : 0)
    realtime.selectChannel(ordered[(index + offset + ordered.count) % ordered.count].id)
  }

  private func toggleFavorite(_ channelID: String) {
    var favorites = favoriteChannelIDs
    if !favorites.insert(channelID).inserted { favorites.remove(channelID) }
    if let data = try? JSONEncoder().encode(favorites.sorted()) {
      favoriteChannelIDsData = data
    }
  }
}

private enum WorkspaceFocus: Hashable { case teams, channels, channelSearch }

private struct ChannelSidebarRow: View, Equatable {
  /// Not compared: the avatar and emoji views observe it on their own.
  let realtime: RealtimeSession
  let channel: MattermostChannel
  let title: String
  let badge: NavigationBadge?
  let presence: String?
  let peerID: String?
  let customStatus: CustomStatus?

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.channel.id == rhs.channel.id && lhs.channel.type == rhs.channel.type
      && lhs.title == rhs.title && lhs.badge == rhs.badge && lhs.presence == rhs.presence
      && lhs.peerID == rhs.peerID && lhs.customStatus == rhs.customStatus
  }

  private var symbol: String {
    switch channel.type {
    case "P": "lock"
    case "D": "person"
    case "G": "person.2"
    default: "number"
    }
  }

  var body: some View {
    HStack(spacing: 4) {
      Label {
        HStack(spacing: 4) {
          Text(title).lineLimit(1)
          if let customStatus, !customStatus.emoji.isEmpty {
            let label = customStatus.summary()
            ReactionEmojiView(name: customStatus.emoji, store: realtime.messageEmoji, size: 13)
              .help(label)
              .accessibilityLabel("Custom status: \(label)")
          }
        }
      } icon: {
        if let peerID {
          AccountAvatarView(realtime: realtime, userID: peerID, size: 18)
            .overlay(alignment: .bottomTrailing) { presenceDot }
        } else {
          Image(systemName: badge?.muted == true ? "bell.slash" : symbol)
        }
      }
      .fontWeight(badge?.unread == true ? .semibold : .regular)
      .help(badge?.muted == true ? "Muted: mentions only" : title)
      Spacer(minLength: 4)
      // Direct messages show the avatar as their icon, so muting is marked here instead.
      if peerID != nil, badge?.muted == true {
        Image(systemName: "bell.slash").font(.caption).foregroundStyle(.secondary)
          .help("Muted: mentions only").accessibilityLabel("Muted")
      }
      if let badge,
        max(badge.mentions, conversationCount(badge)) > 0
      {
        Text(max(conversationCount(badge), badge.mentions).formatted()).font(.caption.bold())
          .padding(.horizontal, 6).padding(.vertical, 2)
          .background(.tint, in: Capsule()).foregroundStyle(.white)
          .accessibilityLabel("\(badge.messages) unread messages, \(badge.mentions) mentions")
      } else if badge?.unread == true {
        Image(systemName: "circle.fill").font(.system(size: 7))
          .accessibilityLabel("Unread")
      }
    }
  }

  @ViewBuilder private var presenceDot: some View {
    if let presence { PresenceDot(presence: presence).offset(x: 2, y: 2) }
  }

  private func conversationCount(_ badge: NavigationBadge) -> Int {
    !badge.muted && (channel.type == "D" || channel.type == "G") ? badge.messages : 0
  }
}
