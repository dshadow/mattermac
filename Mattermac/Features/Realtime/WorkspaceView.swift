import MattermacCore
import SwiftUI

struct WorkspaceView: View {
  let realtime: RealtimeSession
  let user: MattermostUser?
  let serverAddress: String
  @AppStorage("showTeamLabels") private var showTeamLabels = false
  @AppStorage private var favoriteChannelIDsData: Data
  @State private var selectedTeamID: String?
  @State private var columnVisibility: NavigationSplitViewVisibility = .all
  @State private var showingNewConversation = false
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

  private var selectedChannel: MattermostChannel? {
    channels.first { $0.id == realtime.synchronization.selectedChannelID }
  }

  private var filteredChannels: [MattermostChannel] {
    let query = channelQuery.trimmingCharacters(in: .whitespacesAndNewlines)
    return channels.filter {
      query.isEmpty || $0.name.localizedStandardContains(query)
        || realtime.navigation.title(for: $0, currentUserID: user?.id ?? "")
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
        Divider()
        VStack(spacing: 4) {
          Image(systemName: "person.crop.square.fill")
            .resizable()
            .scaledToFit()
            .frame(width: 40, height: 40)
            .foregroundStyle(.secondary)
            .clipShape(RoundedRectangle(cornerRadius: 4))
          if showTeamLabels {
            Text(user?.username ?? "Signed in")
              .font(.caption)
              .foregroundStyle(.secondary)
              .lineLimit(1)
              .frame(maxWidth: 65)
          }
        }
        .frame(maxWidth: .infinity)
        .padding(12)
        .help(user?.username ?? "Signed in")
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(user?.username ?? "Signed in")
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
              /*if group == .favorites && items.isEmpty && channelQuery.isEmpty {
                Text("Right-click a conversation to add favorites.")
                  .font(.caption)
                  .foregroundStyle(.secondary)
              }*/
              ForEach(items) { channel in
                ChannelSidebarRow(
                  channel: channel,
                  title: realtime.navigation.title(for: channel, currentUserID: user?.id ?? ""),
                  badge: realtime.navigation.badges[channel.id],
                  presence: presence(for: channel)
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
      if let selectedChannel {
        VStack(spacing: 0) {
          HStack {
            Text(realtime.navigation.title(for: selectedChannel, currentUserID: user?.id ?? ""))
              .font(.title2).lineLimit(1)
            Spacer()
          }
          .padding()
          Divider()
          RealtimeView(realtime: realtime).padding()
        }
      } else {
        ContentUnavailableView(
          "Select a conversation", systemImage: "bubble.left.and.bubble.right",
          description: Text("Choose a channel or direct message from the sidebar."))
      }
    }
    .navigationTitle("Mattermac")
    .toolbar {
      Button("Search messages", systemImage: "magnifyingglass") { showingSearch = true }
      Button("New conversation", systemImage: "square.and.pencil") {
        showingNewConversation = true
      }
      .keyboardShortcut("n", modifiers: [.command, .shift])
      Button("Reconnect", systemImage: "arrow.clockwise") { realtime.retry() }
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
    }
    .onChange(of: realtime.navigation.teams) { _, _ in alignTeam() }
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
    guard channel.type == "D", realtime.state == .connected,
      let peer = channel.name.components(separatedBy: "__").first(where: { $0 != user?.id })
    else { return nil }
    return realtime.synchronization.statuses[peer] ?? realtime.navigation.statuses[peer]
  }

  private func selectTeam(_ id: String?) {
    guard let id, id != selectedTeamID else { return }
    selectedTeamID = id
    channelQuery = ""
    if let channel = realtime.synchronization.channels.first(where: { $0.teamID == id }) {
      realtime.selectChannel(channel.id)
    }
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
  let channel: MattermostChannel
  let title: String
  let badge: NavigationBadge?
  let presence: String?

  nonisolated static func == (lhs: Self, rhs: Self) -> Bool {
    lhs.channel.id == rhs.channel.id && lhs.channel.type == rhs.channel.type
      && lhs.title == rhs.title && lhs.badge == rhs.badge && lhs.presence == rhs.presence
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
    HStack {
      Label(title, systemImage: badge?.muted == true ? "bell.slash" : symbol).lineLimit(1)
        .fontWeight(badge?.unread == true ? .semibold : .regular)
        .help(badge?.muted == true ? "Muted: mentions only" : title)
      Spacer(minLength: 4)
      if let presence {
        Image(systemName: presence == "online" ? "circle.fill" : "circle")
          .font(.system(size: 7))
          .foregroundStyle(presence == "online" ? Color.green : Color.secondary)
          .help(presence).accessibilityLabel("Presence: \(presence)")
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

  private func conversationCount(_ badge: NavigationBadge) -> Int {
    !badge.muted && (channel.type == "D" || channel.type == "G") ? badge.messages : 0
  }
}
