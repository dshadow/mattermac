import MattermacCore
import SwiftUI

struct NewConversationView: View {
  let session: DirectMessageSession
  @Environment(\.dismiss) private var dismiss
  @State private var term = ""
  @State private var selected: [MattermostUser] = []

  var body: some View {
    VStack(alignment: .leading, spacing: 12) {
      Text("New conversation").font(.title2)
      TextField("Find people by username or name", text: $term)
        .textFieldStyle(.roundedBorder)
        .disabled(session.isOpening)
      if !selected.isEmpty {
        Text("To: " + selected.map { "@" + $0.username }.joined(separator: ", "))
          .lineLimit(3)
        Button("Clear recipients") { selected = [] }.disabled(session.isOpening)
      }
      List(session.results) { user in
        let included = selected.contains { $0.id == user.id }
        Button {
          if included {
            selected.removeAll { $0.id == user.id }
          } else if selected.count < 7 {
            selected.append(user)
          }
        } label: {
          HStack {
            Text("@" + user.username)
            Spacer()
            if included { Image(systemName: "checkmark") }
          }
          .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(session.isOpening || (!included && selected.count == 7))
        .accessibilityLabel("\(user.username), \(included ? "selected" : "not selected")")
      }
      .overlay {
        if session.isSearching {
          ProgressView("Finding people…")
        } else if session.results.isEmpty {
          Text(term.isEmpty ? "Enter a name to find people." : "No people found.")
            .foregroundStyle(.secondary)
        }
      }
      Text("Choose one person for a direct message, or up to seven for a group.")
        .font(.caption).foregroundStyle(.secondary)
      if let message = session.message {
        Text(message).foregroundStyle(.secondary).accessibilityLabel(message)
      }
      HStack {
        Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
          .disabled(session.isOpening)
        Spacer()
        if session.isOpening { ProgressView().controlSize(.small) }
        Button("Open conversation") {
          Task {
            if await session.open(userIDs: selected.map(\.id)) { dismiss() }
          }
        }
        .keyboardShortcut(.defaultAction)
        .disabled(selected.isEmpty || session.isOpening)
      }
    }
    .padding(20)
    .frame(width: 460, height: 440)
    .task(id: term) { await session.search(term) }
    .onDisappear { session.clearSearch() }
    .interactiveDismissDisabled(session.isOpening)
  }
}
