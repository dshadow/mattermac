import MattermacCore
import SwiftUI

struct ReactionPickerView: View {
  let session: ReactionSession
  let emoji: MessageEmojiStore?
  let select: (String) -> Void
  @State private var query = ""
  @State private var custom: [String] = []
  @State private var notice: String?
  @State private var searching = false

  private static let names = MessageInline.emoji.keys.sorted()
  private static let common = [
    "+1", "heart", "smile", "tada", "eyes", "rocket", "white_check_mark", "pray",
    "laughing", "clap", "thinking", "fire", "-1", "cry", "wave", "100",
  ]
  private var term: String {
    String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
  }
  private var standard: [String] {
    term.isEmpty
      ? Self.common
      : Array(Self.names.filter { $0.localizedCaseInsensitiveContains(term) }.prefix(100))
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 10) {
      Text("Add reaction").font(.headline)
      TextField("Find emoji by name", text: $query)
        .textFieldStyle(.roundedBorder)
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          choices(standard)
          if !custom.isEmpty {
            Text("Server emoji").font(.caption).foregroundStyle(.secondary)
            choices(custom)
          }
          if searching { ProgressView().controlSize(.small) }
          if let notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
          if term.count < 2 {
            Text("Type at least two characters to find server emoji.")
              .font(.caption).foregroundStyle(.secondary)
          }
          if !term.isEmpty {
            Text("Showing up to 100 standard and 200 server emoji. Refine name to narrow results.")
              .font(.caption).foregroundStyle(.secondary)
          }
        }
      }
    }
    .padding().frame(width: 330, height: 340)
    .task(id: term) {
      custom = []
      notice = nil
      searching = false
      guard term.count >= 2 else { return }
      let search = term
      do {
        try await Task.sleep(for: .milliseconds(300))
        searching = true
        let values = try await session.customEmoji(matching: search)
        guard !Task.isCancelled, term == search else { return }
        custom = Array(Set(values.map(\.name))).sorted()
        searching = false
      } catch {
        guard !Task.isCancelled, term == search else { return }
        searching = false
        notice = "Server emoji unavailable. Standard emoji remain available. Change name to retry."
      }
    }
  }

  private func choices(_ names: [String]) -> some View {
    LazyVGrid(columns: [GridItem(.adaptive(minimum: 44))]) {
      ForEach(names, id: \.self) { name in
        Button {
          select(name)
        } label: {
          ReactionEmojiView(name: name, store: emoji).frame(width: 44, height: 30)
        }
        .buttonStyle(.borderless).help(":\(name):").accessibilityLabel(name)
      }
    }
  }
}
