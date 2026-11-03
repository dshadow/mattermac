import AppKit
import ImageIO
import MattermacCore
import SwiftUI

struct MessageReactionsView: View {
  let post: MattermostPost
  let values: Set<MattermostReaction>
  let session: ReactionSession?
  let emoji: MessageEmojiStore?
  let enabled: Bool
  @State private var picking = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      ScrollView(.horizontal) {
        LazyHStack(spacing: 6) {
          ForEach(ReactionSummary.group(values, userID: session?.userID)) { reaction in
            Button {
              Task { await session?.set(reaction.name, on: post, added: !reaction.isOwn) }
            } label: {
              HStack(spacing: 4) {
                ReactionEmojiView(name: reaction.name, store: emoji)
                Text(reaction.count, format: .number).monospacedDigit()
              }
              .padding(4)
              .background(
                reaction.isOwn ? Color.accentColor.opacity(0.18) : Color.secondary.opacity(0.10),
                in: RoundedRectangle(cornerRadius: 6))
            }
            .buttonStyle(.plain)
            .disabled(!enabled || session == nil || session?.pending.contains(post.id) == true)
            .help(":\(reaction.name): · \(reaction.count)\(reaction.isOwn ? " · You reacted" : "")")
            .accessibilityLabel("\(reaction.name), \(reaction.count) reactions")
            .accessibilityValue(reaction.isOwn ? "You reacted" : "")
            .accessibilityHint(reaction.isOwn ? "Remove your reaction" : "Add your reaction")
          }
          if session != nil {
            Button("Add reaction", systemImage: "face.smiling") { picking = true }
              .labelStyle(.iconOnly).buttonStyle(.borderless)
              .disabled(!enabled || session?.pending.contains(post.id) == true)
              .popover(isPresented: $picking) {
                if let session {
                  ReactionPickerView(session: session, emoji: emoji) { name in
                    picking = false
                    Task { await session.set(name, on: post, added: true) }
                  }
                }
              }
          }
        }
      }
      .font(.caption)
      .frame(height: 28)
      .scrollIndicators(.hidden)
      if let notice = session?.notices[post.id] {
        Text(notice).font(.caption).foregroundStyle(.secondary)
      }
    }
  }
}

struct ReactionEmojiView: View {
  let name: String
  let store: MessageEmojiStore?

  var body: some View {
    Group {
      if let glyph = MessageInline.emoji[name] {
        Text(glyph)
      } else if let data = store?.images[name], let image = thumbnail(data) {
        Image(nsImage: image).resizable().scaledToFit().frame(width: 18, height: 18)
      } else {
        Text(":\(name):").lineLimit(1).truncationMode(.middle)
      }
    }
    .task(id: name) {
      if MessageInline.emoji[name] == nil { await store?.load([name]) }
    }
  }

  private func thumbnail(_ data: Data) -> NSImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: 40,
        kCGImageSourceCreateThumbnailWithTransform: true,
      ] as CFDictionary
    let cgImage =
      CGImageSourceCreateThumbnailAtIndex(source, 0, options)
      ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    guard let cgImage else { return nil }
    return NSImage(cgImage: cgImage, size: NSSize(width: 18, height: 18))
  }
}
