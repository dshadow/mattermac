import MattermacCore
import SwiftUI

/// One row of composer autocomplete: slash commands or mentions.
struct SuggestionItem: Identifiable, Equatable {
  let id: String
  let title: String
  var hint = ""
  var detail = ""
}

/// Autocomplete shown above the composer. Focus stays in the text view.
struct SuggestionList: View {
  let items: [SuggestionItem]
  let selection: Int
  let label: String
  let choose: (Int) -> Void
  let accept: (Int) -> Void

  var body: some View {
    ScrollViewReader { proxy in
      ScrollView {
        LazyVStack(alignment: .leading, spacing: 0) {
          ForEach(Array(items.enumerated()), id: \.element.id) { index, item in
            row(item, selected: index == selection)
              .id(index)
              .contentShape(.rect)
              .onHover { if $0 { choose(index) } }
              .onTapGesture { accept(index) }
              .accessibilityElement(children: .combine)
              .accessibilityAddTraits(index == selection ? [.isButton, .isSelected] : .isButton)
              .accessibilityAction { accept(index) }
          }
        }
        .padding(4)
      }
      .frame(maxWidth: 520, maxHeight: 220)
      .fixedSize(horizontal: false, vertical: true)
      .onChange(of: selection) { proxy.scrollTo(selection) }
    }
    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(.separator))
    .shadow(radius: 6, y: 2)
    .accessibilityLabel(label)
  }

  private func row(_ item: SuggestionItem, selected: Bool) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      HStack(spacing: 6) {
        Text(item.title).fontWeight(.medium)
        if !item.hint.isEmpty { Text(item.hint).foregroundStyle(.secondary) }
      }
      .lineLimit(1)
      if !item.detail.isEmpty {
        Text(item.detail).font(.caption).foregroundStyle(.secondary).lineLimit(2)
      }
    }
    .padding(.horizontal, 8).padding(.vertical, 5)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(
      selected ? Color.accentColor.opacity(0.2) : Color.clear,
      in: RoundedRectangle(cornerRadius: 5))
  }
}

/// Ephemeral command output. Links open only after an explicit click.
struct CommandResponseBanner: View {
  let response: CommandResponse
  let dismiss: () -> Void
  @Environment(\.openURL) private var openURL

  var body: some View {
    let text = response.text?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    if !text.isEmpty || response.link != nil {
      HStack(alignment: .top, spacing: 8) {
        Image(systemName: "command").foregroundStyle(.secondary).accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 4) {
          if !text.isEmpty {
            Text(text).font(.callout).textSelection(.enabled).lineLimit(8)
          }
          if let link = response.link {
            Button("Open \(link.host() ?? "link")") { openURL(link) }
              .buttonStyle(.link).help(link.absoluteString)
          }
        }
        Spacer()
        Button("Dismiss", systemImage: "xmark", action: dismiss)
          .labelStyle(.iconOnly).buttonStyle(.borderless)
      }
      .padding(8)
      .background(Color.secondary.opacity(0.10), in: RoundedRectangle(cornerRadius: 6))
      .accessibilityElement(children: .contain)
      .accessibilityLabel("Command result")
    }
  }
}
