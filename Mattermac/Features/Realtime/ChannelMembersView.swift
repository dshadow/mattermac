import MattermacCore
import SwiftUI

struct ChannelMembersView: View {
  let session: ChannelMembersSession
  let channelID: String
  let title: String
  @Environment(\.dismiss) private var dismiss
  @State private var term = ""

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("Members of \(title)").font(.title2).lineLimit(1)
      TextField("Add people by username or name", text: $term)
        .textFieldStyle(.roundedBorder)
        .disabled(session.isLoading)
      if term.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        roster
      } else {
        candidates
      }
      if let message = session.message {
        Text(message).foregroundStyle(.secondary).accessibilityLabel(message)
      }
      HStack {
        Text(summary).font(.caption).foregroundStyle(.secondary)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
      }
    }
    .padding(20)
    .frame(width: 520, height: 560)
    .task(id: channelID) { await session.load(channelID: channelID) }
    .task(id: term) { await session.search(term) }
    .onDisappear { session.close() }
  }

  private var summary: String {
    session.isLoading
      ? "" : "\(session.admins.count) admins, \(session.members.count) members"
  }

  private var roster: some View {
    List {
      Section("Channel Admins") {
        ForEach(session.admins) { row($0) }
      }
      Section("Members") {
        ForEach(session.members) { row($0) }
      }
    }
    .overlay {
      if session.isLoading {
        ProgressView("Loading members…")
      } else if session.entries.isEmpty, session.message == nil {
        Text("No members.").foregroundStyle(.secondary)
      }
    }
  }

  private var candidates: some View {
    List(session.results) { user in
      HStack {
        Text(ChannelMemberEntry(user: user, isAdmin: false).displayName).lineLimit(1)
        Spacer()
        if session.pending.contains(user.id) {
          ProgressView().controlSize(.small)
        } else {
          Button("Add") {
            Task {
              await session.add(user)
              if session.results.isEmpty { term = "" }
            }
          }
          .accessibilityLabel("Add \(user.username) to channel")
        }
      }
    }
    .overlay {
      if session.isSearching {
        ProgressView("Finding people…")
      } else if session.results.isEmpty {
        Text("No people found who are not already members.").foregroundStyle(.secondary)
      }
    }
  }

  private func row(_ entry: ChannelMemberEntry) -> some View {
    let isSelf = entry.id == session.currentUserID
    return HStack {
      Text(entry.displayName + (isSelf ? " — you" : "")).lineLimit(1)
      Spacer()
      if session.pending.contains(entry.id) {
        ProgressView().controlSize(.small)
      } else if entry.isSystemAdmin && isSelf {
        Text("System Admin").foregroundStyle(.secondary)
      } else {
        Menu {
          // Channel roles do not limit system admins; only membership can change.
          if entry.isSystemAdmin {
            EmptyView()
          } else if entry.isAdmin {
            Button("Make Member", systemImage: "person") {
              Task { await session.setAdmin(false, for: entry) }
            }
          } else {
            Button("Make Channel Admin", systemImage: "person.badge.key") {
              Task { await session.setAdmin(true, for: entry) }
            }
          }
          if !isSelf {
            if !entry.isSystemAdmin { Divider() }
            Button("Remove from Channel", systemImage: "person.badge.minus", role: .destructive) {
              Task { await session.remove(entry) }
            }
          }
        } label: {
          Text(entry.isSystemAdmin ? "System Admin" : entry.isAdmin ? "Admin" : "Member")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .accessibilityLabel("Role and actions for \(entry.user.username)")
      }
    }
  }
}
