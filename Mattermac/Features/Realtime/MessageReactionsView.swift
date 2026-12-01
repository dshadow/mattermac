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
  /// Hover state from the message row; the add button stays visible while its picker is open.
  var revealsAddButton = true
  /// Display name for a reacting user, or nil while the profile is not loaded.
  var reactorName: (String) -> String? = { _ in nil }
  var loadReactor: (@MainActor (String) async -> Void)? = nil
  @State private var picking = false

  var body: some View {
    VStack(alignment: .leading, spacing: 4) {
      if !values.isEmpty {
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
              .help(reaction.reactorsDescription(name: reactorName))
              .task(id: reaction.userIDs) {
                guard let loadReactor else { return }
                // Concurrent requests coalesce into one users/ids batch.
                for id in reaction.userIDs.prefix(ReactionSummary.namedReactorLimit) {
                  Task { await loadReactor(id) }
                }
              }
              .accessibilityLabel("\(reaction.name), \(reaction.count) reactions")
              .accessibilityValue(reaction.reactorsDescription(name: reactorName))
              .accessibilityHint(reaction.isOwn ? "Remove your reaction" : "Add your reaction")
            }
            if session != nil {
              Button("Add reaction", systemImage: "face.smiling") { picking = true }
                .labelStyle(.iconOnly).buttonStyle(.borderless)
                .disabled(!enabled || session?.pending.contains(post.id) == true)
                .opacity(revealsAddButton || picking ? 1 : 0)
                .allowsHitTesting(revealsAddButton || picking)
                .animation(.easeOut(duration: 0.12), value: revealsAddButton)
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
      }
      if let notice = session?.notices[post.id] {
        Text(notice).font(.caption).foregroundStyle(.secondary)
      }
    }
  }
}

struct ReactionEmojiView: View {
  let name: String
  let store: MessageEmojiStore?
  /// Point size for glyphs and server images; nil keeps the compact reaction-chip size.
  var size: CGFloat? = nil

  var body: some View {
    Group {
      if let glyph = MessageInline.glyph(named: name) {
        Text(glyph).font(size.map { .system(size: $0) })
      } else if let data = store?.images[name], let image = thumbnail(data) {
        Image(nsImage: image).resizable().scaledToFit()
          .frame(width: size ?? 18, height: size ?? 18)
      } else {
        Text(":\(name):").lineLimit(1).truncationMode(.middle)
      }
    }
    .task(id: name) {
      if MessageInline.glyph(named: name) == nil { await store?.load([name]) }
    }
  }

  private func thumbnail(_ data: Data) -> NSImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
    let options =
      [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceThumbnailMaxPixelSize: Int((size ?? 18) * 2) + 4,
        kCGImageSourceCreateThumbnailWithTransform: true,
      ] as CFDictionary
    let cgImage =
      CGImageSourceCreateThumbnailAtIndex(source, 0, options)
      ?? CGImageSourceCreateImageAtIndex(source, 0, nil)
    guard let cgImage else { return nil }
    return NSImage(cgImage: cgImage, size: NSSize(width: size ?? 18, height: size ?? 18))
  }
}

/// Always-visible header action that opens the reaction picker for one message.
struct AddReactionButton: View {
  let post: MattermostPost
  let session: ReactionSession
  let emoji: MessageEmojiStore?
  let enabled: Bool
  @State private var picking = false

  var body: some View {
    Button {
      picking = true
    } label: {
      Image(systemName: "face.smiling").imageScale(.large)
        .font(.body)
        .padding(.horizontal, 4).padding(.vertical, 3)
        .contentShape(.rect)
    }
    .buttonStyle(.borderless)
    .disabled(!enabled || session.pending.contains(post.id))
    .help("Add reaction")
    .accessibilityLabel("Add reaction")
    .popover(isPresented: $picking) {
      ReactionPickerView(session: session, emoji: emoji) { name in
        picking = false
        Task { await session.set(name, on: post, added: true) }
      }
    }
  }
}
