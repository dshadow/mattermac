import MattermacCore
import SwiftUI

struct MessageSearchView: View {
  let realtime: RealtimeSession
  @Environment(\.dismiss) private var dismiss
  @State private var terms = ""
  @State private var matchAny = false
  /// Channel or thread the search opened from; offered first in the scope picker.
  var initialScope: MessageSearchScope?
  @State private var scope = MessageSearchScope.everywhere(teamID: nil)
  @FocusState private var fieldFocused: Bool
  private var search: MessageSearchSession { realtime.search }

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      HStack {
        Text("Search messages").font(.title2)
        Spacer()
        Button("Done") { dismiss() }.keyboardShortcut(.cancelAction)
      }
      HStack {
        TextField(placeholder, text: $terms)
          .textFieldStyle(.roundedBorder).focused($fieldFocused)
          .onSubmit { submit() }
          .accessibilityLabel("Search messages")
        Button("Search") { submit() }
          .disabled(terms.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
      }
      HStack {
        Picker("Search in", selection: $scope) {
          if let initialScope, let label = scopeLabel(initialScope) {
            Text(label).tag(initialScope)
          }
          Text("All teams").tag(MessageSearchScope.everywhere(teamID: nil))
          ForEach(realtime.navigation.teams) { team in
            Text(team.displayName).tag(MessageSearchScope.everywhere(teamID: team.id))
          }
        }
        Toggle("Match any term", isOn: $matchAny)
      }
      Text(
        "Server syntax: from:username, in:channel, before:YYYY-MM-DD, after:YYYY-MM-DD, or quoted phrases."
      )
      .font(.caption).foregroundStyle(.secondary)
      Text("Search availability and pagination depend on your server’s search backend.")
        .font(.caption).foregroundStyle(.secondary)
      if scope == .everywhere(teamID: nil) {
        Text("Choose a team when using in:channel-name filters.")
          .font(.caption).foregroundStyle(.secondary)
      }
      if let message = search.message {
        Text(message).foregroundStyle(.secondary).accessibilityLabel(message)
      }
      if search.isSearching || search.isOpening { ProgressView("Loading…").controlSize(.small) }
      List(search.results) { post in
        Button {
          Task { if await search.open(post) { dismiss() } }
        } label: {
          VStack(alignment: .leading, spacing: 4) {
            HStack {
              Text(channelTitle(post.channelID)).font(.headline)
              Spacer()
              Text(Date(timeIntervalSince1970: Double(post.createAt) / 1_000), style: .date)
                .foregroundStyle(.secondary)
            }
            Text(post.message.isEmpty ? "Attachment message" : post.message)
              .lineLimit(6).frame(maxWidth: .infinity, alignment: .leading)
          }.padding(.vertical, 4).contentShape(Rectangle())
        }
        .buttonStyle(.plain).disabled(search.isOpening || search.isSearching)
        .accessibilityHint("Open message in its conversation")
      }
      .overlay {
        if !search.isSearching, search.results.isEmpty {
          ContentUnavailableView(
            search.submittedTerms.isEmpty ? "Search historical messages" : "No results",
            systemImage: "magnifyingglass")
        }
      }
      HStack {
        Button("Previous") { Task { await search.previousPage() } }
          .disabled(search.page == 0 || search.isSearching || search.isOpening)
        Text("Page \(search.page + 1)").monospacedDigit()
        Button("Next") { Task { await search.nextPage() } }
          .disabled(!search.hasNext || search.isSearching || search.isOpening)
        Spacer()
        Text("\(search.results.count) results").foregroundStyle(.secondary)
      }
    }
    .padding().frame(minWidth: 580, idealWidth: 680, minHeight: 440, idealHeight: 560)
    .onAppear {
      if let initialScope { scope = initialScope }
      fieldFocused = true
    }
    .onDisappear { search.clearSearch() }
  }

  private func submit() {
    let query = terms
    let any = matchAny
    let scope = scope
    Task { await search.search(query, scope: scope, isOrSearch: any) }
  }

  private var placeholder: String {
    switch scope {
    case .everywhere(nil): "Search across all teams and conversations"
    case .everywhere: "Search this team"
    case .channel(let channel): "Search in \(channelTitle(channel.id))"
    case .thread: "Search this thread"
    }
  }

  private func scopeLabel(_ scope: MessageSearchScope) -> String? {
    switch scope {
    case .everywhere: nil
    case .channel: "This conversation"
    case .thread: "This thread"
    }
  }

  private func channelTitle(_ id: String) -> String {
    guard let channel = realtime.synchronization.channels.first(where: { $0.id == id }) else {
      return "Conversation"
    }
    let title = realtime.navigation.title(
      for: channel, currentUserID: realtime.composition.userID ?? "")
    let team = realtime.navigation.teams.first { $0.id == channel.teamID }
    return team.map { "\($0.displayName) · \(title)" } ?? title
  }
}
