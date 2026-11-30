import SwiftUI

/// A horizontal rule with a centered day title between messages from different days.
struct DaySeparatorView: View {
  let title: String

  var body: some View {
    HStack(spacing: 10) {
      line
      Text(title)
        .font(.caption.weight(.semibold))
        .foregroundStyle(.secondary)
        .fixedSize()
      line
    }
    .padding(.horizontal)
    .padding(.vertical, 8)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }

  private var line: some View {
    Rectangle().fill(.separator).frame(height: 1)
  }
}
