import MattermacCore
import SwiftUI

struct ReactionPickerView: View {
  let session: ReactionSession
  let emoji: MessageEmojiStore?
  let select: (String) -> Void
  @State private var query = ""
  @State private var catalog: [String] = []
  @State private var searched: [String] = []
  @State private var notice: String?
  @State private var loading = false

  private struct Group: Identifiable {
    let id: String
    let title: String
    let symbol: String
    let names: [String]
  }

  private static let customTitle = "Custom"
  private static let symbols = [
    "Smileys & Emotion": "face.smiling", "People & Body": "hand.wave",
    "Animals & Nature": "pawprint", "Food & Drink": "fork.knife",
    "Activities": "soccerball", "Travel & Places": "car", "Objects": "lightbulb",
    "Symbols": "heart", "Flags": "flag",
  ]
  private static let categories = MessageInline.emojiCategories
  private static let names = MessageInline.emoji.keys.sorted()
  private static let common = [
    "+1", "heart", "smile", "tada", "eyes", "rocket", "white_check_mark", "pray",
    "laughing", "clap", "thinking", "fire", "-1", "cry", "wave", "100",
  ]
  private var term: String {
    String(query.trimmingCharacters(in: .whitespacesAndNewlines).prefix(64))
  }
  private var custom: [String] {
    let local =
      term.isEmpty ? catalog : catalog.filter { $0.localizedCaseInsensitiveContains(term) }
    return Array(Set(local + searched)).sorted()
  }
  /// Browsing mirrors Mattermost: frequent, standard categories, then server emoji last.
  private var groups: [Group] {
    var result: [Group]
    if term.isEmpty {
      result = [
        Group(id: "frequent", title: "Frequently used", symbol: "clock", names: Self.common)
      ]
      result += Self.categories.map {
        Group(
          id: $0.name, title: $0.name, symbol: Self.symbols[$0.name] ?? "circle", names: $0.emoji)
      }
    } else {
      let matches = Self.names.filter { $0.localizedCaseInsensitiveContains(term) }
      result = [
        Group(id: "results", title: "Standard emoji", symbol: "magnifyingglass", names: matches)
      ]
    }
    result.append(
      Group(id: Self.customTitle, title: Self.customTitle, symbol: "star", names: custom))
    return result.filter { !$0.names.isEmpty }
  }

  var body: some View {
    let groups = groups
    ScrollViewReader { proxy in
      VStack(alignment: .leading, spacing: 10) {
        Text("Add reaction").font(.headline)
        TextField("Find emoji by name", text: $query)
          .textFieldStyle(.roundedBorder)
        if term.isEmpty {
          HStack(spacing: 2) {
            ForEach(groups) { group in
              Button {
                withAnimation { proxy.scrollTo(group.id, anchor: .top) }
              } label: {
                Image(systemName: group.symbol).frame(maxWidth: .infinity, minHeight: 22)
              }
              .buttonStyle(.borderless).help(group.title).accessibilityLabel(group.title)
            }
          }
        }
        ScrollView {
          LazyVStack(alignment: .leading, spacing: 12) {
            ForEach(groups) { group in
              section(group).id(group.id)
            }
            if loading { ProgressView().controlSize(.small) }
            if let notice { Text(notice).font(.caption).foregroundStyle(.secondary) }
            if !term.isEmpty, groups.isEmpty, !loading {
              Text("No emoji match “\(term)”.").font(.caption).foregroundStyle(.secondary)
            }
          }
        }
      }
    }
    .padding().frame(width: 420, height: 480)
    .task {
      loading = true
      defer { loading = false }
      do {
        catalog = Array(Set(try await session.allCustomEmoji().map(\.name))).sorted()
      } catch is CancellationError {
      } catch {
        notice = "Server emoji list unavailable. Type a name to search the server."
      }
    }
    .task(id: term) {
      // Server search covers servers that restrict the full list or exceed its bound.
      searched = []
      guard term.count >= 2 else { return }
      let search = term
      do {
        try await Task.sleep(for: .milliseconds(300))
        let values = try await session.customEmoji(matching: search)
        guard !Task.isCancelled, term == search else { return }
        searched = values.map(\.name)
      } catch {}
    }
  }

  private func section(_ group: Group) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(group.title).font(.caption).foregroundStyle(.secondary)
      LazyVGrid(columns: [GridItem(.adaptive(minimum: 38), spacing: 4)]) {
        ForEach(group.names, id: \.self) { name in
          Button {
            select(name)
          } label: {
            ReactionEmojiView(name: name, store: emoji, size: 26).frame(width: 38, height: 38)
          }
          .buttonStyle(.borderless).help(":\(name):").accessibilityLabel(name)
        }
      }
    }
  }
}
