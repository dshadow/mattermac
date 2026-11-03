import ImageIO
import MattermacCore
import SwiftUI

/// Shared native renderer. Never loads Markdown images or executes HTML.
struct MessageTextView: View {
  let message: String
  var emoji: MessageEmojiStore? = nil
  @State private var rendered: [RenderedMessageBlock] = []

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      if rendered.isEmpty { Text(verbatim: message) }
      ForEach(Array(rendered.enumerated()), id: \.offset) { _, block in
        switch block.source.kind {
        case .code:
          code(block)
        case .quote:
          HStack(alignment: .top, spacing: 10) {
            Rectangle().fill(.secondary.opacity(0.4)).frame(width: 3)
            inline(block.content).foregroundStyle(.secondary)
          }.fixedSize(horizontal: false, vertical: true).padding(.leading, 4)
        case .heading(let level):
          inline(block.content).font(level <= 2 ? .title3 : .headline).fontWeight(.bold)
        case .list(let marker, let depth):
          HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: marker).monospacedDigit().frame(minWidth: 18, alignment: .trailing)
            inline(block.content)
          }.padding(.leading, CGFloat(depth) * 16)
        case .table:
          ScrollView(.horizontal) {
            Grid(alignment: .topLeading, horizontalSpacing: 16, verticalSpacing: 8) {
              ForEach(Array(block.cells.enumerated()), id: \.offset) { row, cells in
                GridRow {
                  ForEach(Array(cells.enumerated()), id: \.offset) { _, cell in
                    inline(cell).fontWeight(row == 0 ? .semibold : .regular)
                      .frame(minWidth: 70, maxWidth: 280, alignment: .leading)
                  }
                }
                if row == 0 { Divider().gridCellUnsizedAxes(.horizontal) }
              }
            }.padding(8)
          }.background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 4))
        case .paragraph:
          inline(block.content)
        }
      }
    }
    .textSelection(.enabled)
    .environment(
      \.openURL,
      OpenURLAction { url in
        MessagePresentation.allowsLink(url) ? .systemAction : .discarded
      }
    )
    .task(id: message) {
      let source = message
      let work = Task.detached(priority: .userInitiated) {
        MessageBlock.parse(source).map(RenderedMessageBlock.init)
      }
      let value = await withTaskCancellationHandler {
        await work.value
      } onCancel: {
        work.cancel()
      }
      guard !Task.isCancelled else { return }
      rendered = value
    }
    .task(id: customNames) { await emoji?.load(customNames) }
  }

  private var customNames: [String] {
    Array(Set(rendered.flatMap(\.customNames))).sorted()
  }

  private func code(_ block: RenderedMessageBlock) -> some View {
    VStack(alignment: .leading, spacing: 4) {
      if !block.source.language.isEmpty {
        Text(verbatim: block.source.language).font(.caption).foregroundStyle(.secondary)
      }
      ScrollView(.horizontal) {
        Text(highlight(block.tokens)).font(.system(.body, design: .monospaced))
          .fixedSize(horizontal: true, vertical: true)
      }
    }
    .padding(8).frame(maxWidth: .infinity, alignment: .leading)
    .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
  }

  private func highlight(_ tokens: [MessageHighlight]) -> AttributedString {
    var result = AttributedString()
    for token in tokens {
      var text = AttributedString(token.text)
      switch token.style {
      case .plain: break
      case .keyword: text.foregroundColor = .purple
      case .string: text.foregroundColor = .orange
      case .number: text.foregroundColor = .cyan
      case .comment: text.foregroundColor = .secondary
      }
      result.append(text)
    }
    return result
  }

  private func inline(_ input: AttributedString) -> Text {
    var text = input
    for run in text.runs where run.inlinePresentationIntent?.contains(.code) == true {
      text[run.range].font = .system(.body, design: .monospaced)
      text[run.range].backgroundColor = .secondary.opacity(0.12)
    }
    let names = MessageInline.customEmojiNames(in: text).prefix(16)
    guard !names.isEmpty else { return Text(text) }
    let plain = String(text.characters)
    var replacements: [(Range<AttributedString.Index>, NSImage)] = []
    for name in names {
      guard let data = emoji?.images[name], let image = emojiImage(data) else { continue }
      var cursor = plain.startIndex
      while let range = plain.range(of: ":\(name):", range: cursor..<plain.endIndex) {
        if let target = Range(range, in: text),
          text[target].runs.allSatisfy({
            $0.link == nil && $0.inlinePresentationIntent?.contains(.code) != true
          })
        {
          replacements.append((target, image))
        }
        cursor = range.upperBound
      }
    }
    replacements.sort { $0.0.lowerBound < $1.0.lowerBound }
    var result = Text("")
    var cursor = text.startIndex
    for (range, image) in replacements {
      let prefix = Text(AttributedString(text[cursor..<range.lowerBound]))
      let icon = Image(nsImage: image).renderingMode(.original)
      result = Text("\(result)\(prefix)\(icon)")
      cursor = range.upperBound
    }
    return Text("\(result)\(Text(AttributedString(text[cursor...])))")
  }

  private func emojiImage(_ data: Data) -> NSImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 40,
        kCGImageSourceCreateThumbnailWithTransform: true,
      ] as CFDictionary
    let cgImage =
      CGImageSourceCreateThumbnailAtIndex(source, 0, options)
      // Some synthetic/server PNGs decode but refuse thumbnail creation.
      ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    guard let cgImage else { return nil }
    return NSImage(cgImage: cgImage, size: NSSize(width: 18, height: 18))
  }
}

private struct RenderedMessageBlock: Sendable {
  let source: MessageBlock
  let content: AttributedString
  let cells: [[AttributedString]]
  let tokens: [MessageHighlight]
  let customNames: [String]

  nonisolated init(_ block: MessageBlock) {
    source = block
    content = block.isCode ? AttributedString() : MessageInline.parse(block.text)
    cells = block.rows.map { $0.map(MessageInline.parse) }
    tokens = block.isCode ? MessageHighlight.parse(block.text, language: block.language) : []
    customNames = ([content] + cells.flatMap { $0 }).flatMap(MessageInline.customEmojiNames)
  }
}
