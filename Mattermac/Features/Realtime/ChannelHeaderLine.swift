import MattermacCore
import SwiftUI

/// Mattermost channel header helpers shared by the collapsed line and the expanded block.
enum ChannelHeader {
  /// Newlines fold into spaces so the title row keeps a fixed, single-line height.
  static func line(_ header: String) -> String {
    header.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty }
      .joined(separator: " ")
  }

  static func full(_ header: String) -> String {
    header.trimmingCharacters(in: .whitespacesAndNewlines)
  }
}

/// One-line header in the title row, with a disclosure button when content is hidden.
/// Never wraps inside the row: row children are measured at narrow probe widths, and wrapped
/// text there reports a huge minimum height that breaks the whole window layout.
struct ChannelHeaderLine: View {
  let header: String
  @Binding var isExpanded: Bool
  @State private var lineWidth: CGFloat = 0
  @State private var idealWidth: CGFloat = 0

  /// Folded line breaks count as hidden content even when the joined line fits.
  private var isTruncated: Bool {
    ChannelHeader.full(header).contains(where: \.isNewline) || idealWidth > lineWidth + 1
  }

  var body: some View {
    let line = ChannelHeader.line(header)
    if !line.isEmpty {
      HStack(spacing: 4) {
        if !isExpanded {
          Text(MessageInline.parse(line))
            .font(.callout)
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .truncationMode(.tail)
            .textSelection(.enabled)
            .help(header)
            .accessibilityLabel("Channel header: \(line)")
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { lineWidth = $0 }
            .background(alignment: .leading) {
              // Unconstrained single-line width; wider than the shown line means truncation.
              Text(MessageInline.parse(line))
                .font(.callout)
                .lineLimit(1)
                .fixedSize()
                .hidden()
                .onGeometryChange(for: CGFloat.self, of: \.size.width) { idealWidth = $0 }
            }
        }
        if isExpanded || isTruncated {
          Button {
            isExpanded.toggle()
          } label: {
            Image(systemName: isExpanded ? "chevron.up" : "chevron.down")
              .font(.caption.weight(.semibold))
              .foregroundStyle(.secondary)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .help(isExpanded ? "Show Less" : "Show Full Header")
          .accessibilityLabel(isExpanded ? "Collapse channel header" : "Expand channel header")
        }
      }
      .padding(.leading, 4)
    }
  }
}

/// Full header below the title row, at the detail column's width, with original line breaks.
struct ChannelHeaderBlock: View {
  let header: String

  var body: some View {
    let full = ChannelHeader.full(header)
    Text(MessageInline.parse(full))
      .font(.callout)
      .foregroundStyle(.secondary)
      .textSelection(.enabled)
      .frame(maxWidth: .infinity, alignment: .leading)
      .accessibilityLabel("Channel header: \(full)")
  }
}
