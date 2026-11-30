import MattermacCore
import SwiftUI

/// Mattermost message attachments: a coloured bar with Markdown pretext, title, text and fields.
/// Remote images (author icon, image, thumbnail) are never loaded.
struct PostAttachmentsView: View {
  let attachments: [PostAttachment]
  var emoji: MessageEmojiStore? = nil

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      ForEach(Array(attachments.enumerated()), id: \.offset) { _, attachment in
        card(attachment)
      }
    }
  }

  private func card(_ attachment: PostAttachment) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      if !attachment.pretext.isEmpty {
        MessageTextView(message: attachment.pretext, emoji: emoji)
      }
      HStack(alignment: .top, spacing: 10) {
        RoundedRectangle(cornerRadius: 2)
          .fill(Self.color(attachment.color))
          .frame(width: 4)
        VStack(alignment: .leading, spacing: 6) {
          if !attachment.authorName.isEmpty {
            link(attachment.authorName, attachment.authorLink)
              .font(.callout).foregroundStyle(.secondary)
          }
          if !attachment.title.isEmpty {
            link(attachment.title, attachment.titleLink).font(.headline)
          }
          if !attachment.text.isEmpty {
            MessageTextView(message: attachment.text, emoji: emoji)
          } else if attachment.pretext.isEmpty, attachment.title.isEmpty,
            attachment.fields.isEmpty, !attachment.fallback.isEmpty
          {
            MessageTextView(message: attachment.fallback, emoji: emoji)
          }
          if !attachment.fields.isEmpty { fields(attachment.fields) }
          if !attachment.footer.isEmpty {
            Text(attachment.footer).font(.caption).foregroundStyle(.secondary)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .fixedSize(horizontal: false, vertical: true)
    }
    .accessibilityElement(children: .combine)
  }

  @ViewBuilder
  private func link(_ label: String, _ address: String) -> some View {
    if let url = URL(string: address), MessagePresentation.allowsLink(url) {
      Link(label, destination: url)
    } else {
      Text(label)
    }
  }

  /// Short fields pair up two per row, as in Mattermost; long fields take the full width.
  private func fields(_ values: [PostAttachment.Field]) -> some View {
    var rows: [[PostAttachment.Field]] = []
    for field in values {
      if field.short, let last = rows.last, last.count == 1, last[0].short {
        rows[rows.count - 1].append(field)
      } else {
        rows.append([field])
      }
    }
    return Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
      ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
        GridRow {
          ForEach(Array(row.enumerated()), id: \.offset) { _, field in
            VStack(alignment: .leading, spacing: 2) {
              if !field.title.isEmpty {
                Text(field.title).font(.callout.weight(.semibold))
              }
              MessageTextView(message: field.value, emoji: emoji)
            }
            .gridCellColumns(row.count == 1 ? 2 : 1)
            .frame(maxWidth: .infinity, alignment: .leading)
          }
        }
      }
    }
  }

  /// Named Mattermost colours or `#rgb` / `#rrggbb`; anything else uses the neutral separator.
  static func color(_ value: String) -> Color {
    switch value.lowercased() {
    case "good": return .green
    case "warning": return .orange
    case "danger": return .red
    default: break
    }
    var hex = value.trimmingCharacters(in: .whitespaces)
    guard hex.hasPrefix("#") else { return Color.secondary.opacity(0.5) }
    hex.removeFirst()
    if hex.count == 3 { hex = hex.map { "\($0)\($0)" }.joined() }
    guard hex.count == 6, let rgb = UInt32(hex, radix: 16) else {
      return Color.secondary.opacity(0.5)
    }
    return Color(
      red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255,
      blue: Double(rgb & 0xFF) / 255)
  }
}
