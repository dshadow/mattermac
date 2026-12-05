import AppKit
import MattermacCore
import SwiftUI

/// Joined teams with join, leave, create and (for admins) edit actions.
struct TeamsSettingsSection: View {
  let realtime: RealtimeSession
  let teams: TeamSettingsSession
  @State private var editing: MattermostTeam?
  @State private var leaving: MattermostTeam?
  @State private var joining = false
  @State private var creating = false

  var body: some View {
    Section {
      if teams.teams.isEmpty {
        if teams.isLoading {
          ProgressView().frame(maxWidth: .infinity)
        } else {
          Text("You are not a member of any team.").foregroundStyle(.secondary)
        }
      }
      ForEach(teams.teams) { team in
        row(team)
      }
      if let message = teams.message {
        Text(message).foregroundStyle(.red)
      }
    } header: {
      HStack {
        Text("Teams")
        Spacer()
        Button("Join…") { joining = true }
        Button("Create…") { creating = true }
      }
      .controlSize(.small)
    }
    .task { await teams.load() }
    .sheet(item: $editing) { team in
      TeamEditorSheet(team: team, teams: teams)
    }
    .sheet(isPresented: $joining) {
      JoinTeamSheet(teams: teams)
    }
    .sheet(isPresented: $creating) {
      CreateTeamSheet(teams: teams)
    }
    .confirmationDialog(
      "Leave \(leaving?.displayName ?? "team")?",
      isPresented: Binding(get: { leaving != nil }, set: { if !$0 { leaving = nil } }),
      titleVisibility: .visible, presenting: leaving
    ) { team in
      Button("Leave Team", role: .destructive) {
        Task { _ = await teams.leave(team) }
      }
      Button("Cancel", role: .cancel) {}
    } message: { team in
      Text(
        team.isOpen
          ? "You can join this team again later."
          : "This team is invite-only. You will need a new invitation to rejoin.")
    }
  }

  private func row(_ team: MattermostTeam) -> some View {
    let pending = teams.pendingTeamIDs.contains(team.id)
    return HStack(spacing: 10) {
      TeamBadge(team: team, icon: realtime.teamIcons[team.id])
        .task { await realtime.loadTeamIcon(team.id) }
      VStack(alignment: .leading, spacing: 1) {
        Text(team.displayName.isEmpty ? team.name : team.displayName)
        Text(team.isOpen ? "\(team.name) · Open" : "\(team.name) · Invite only")
          .font(.caption).foregroundStyle(.secondary)
      }
      Spacer()
      if pending { ProgressView().controlSize(.small) }
      if teams.canManage(team.id) {
        Button("Edit…") { editing = team }
          .disabled(pending)
      }
      Button("Leave…") { leaving = team }
        .disabled(pending)
    }
  }
}

struct TeamBadge: View {
  let team: MattermostTeam
  let icon: Data?

  var body: some View {
    let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
    Group {
      if let icon, let image = NSImage(data: icon) {
        Image(nsImage: image).resizable().scaledToFit()
      } else {
        Text(
          String((team.displayName.isEmpty ? team.name : team.displayName).prefix(2))
            .uppercased()
        )
        .font(.system(size: 11, weight: .semibold))
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.secondary.opacity(0.15))
      }
    }
    .frame(width: 28, height: 28)
    .clipShape(shape)
    .accessibilityHidden(true)
  }
}
