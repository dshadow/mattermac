import AppKit
import ImageIO
import MattermacCore
import SwiftUI

struct MessageRowView: View {
  let post: MattermostPost
  let grouped: Bool
  let author: MattermostUser?
  let avatar: Data?
  let reactions: Set<MattermostReaction>
  var emoji: MessageEmojiStore? = nil
  var reactionSession: ReactionSession? = nil
  var reactionsEnabled = false
  var attachments: AttachmentSession? = nil
  var replyCount = 0
  var openThread: (() -> Void)? = nil

  private var date: Date { Date(timeIntervalSince1970: Double(post.createAt) / 1_000) }
  private var name: String {
    guard let author else { return "Unknown author" }
    if (author.deleteAt ?? 0) > 0 { return "Deactivated user" }
    let full = [author.firstName, author.lastName].compactMap { $0 }
      .filter { !$0.isEmpty }.joined(separator: " ")
    return full.isEmpty ? "@\(author.username)" : full
  }

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Group {
        if post.isSystem {
          Image(systemName: "info.circle").foregroundStyle(.secondary)
        } else if !grouped {
          if let avatar, let image = thumbnail(avatar) {
            Image(nsImage: image).resizable().scaledToFill()
          } else {
            Image(systemName: "person.crop.circle.fill").resizable()
              .foregroundStyle(.secondary)
          }
        } else {
          Color.clear
        }
      }
      .frame(width: 32, height: 32).clipShape(RoundedRectangle(cornerRadius: 6))
      .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        // Header Stack
        HStack {
          // User Name and Date Time Stack
          HStack(spacing: 8) {
            if !grouped { Text(post.isSystem ? "System" : name).fontWeight(.semibold) }
            Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
              .font(.caption).foregroundStyle(.secondary)
            if (post.editAt ?? 0) > 0 {
              Text("edited").font(.caption).foregroundStyle(.secondary)
            }
          }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(
            "\(post.isSystem ? "System" : name), \(date.formatted()), \((post.editAt ?? 0) > 0 ? "edited" : "")"
          )
          Spacer()
          if !post.isSystem, let openThread {
            // Reply in thread button
            Button {
              openThread()
            } label: {
              HStack(spacing: 6) {
                Image(systemName: "arrow.turn.up.left")
                if replyCount > 0 {
                  Text("\(replyCount)")
                }
              }
              .font(.caption)
            }
            .buttonStyle(.borderless)
            .help("Reply in thread")
            .accessibilityLabel("Reply in thread")
          }
        }
        // Message Stack
        HStack(alignment: .top, spacing: 10) {
          if !post.rootID.isEmpty {
            Rectangle().fill(.secondary.opacity(0.4)).frame(width: 3)
          }
          MessageTextView(message: post.message, emoji: emoji)
            .foregroundStyle(post.isSystem ? .secondary : .primary)
        }
        .fixedSize(horizontal: false, vertical: true)
        if let attachments, let ids = post.fileIDs, !ids.isEmpty {
          MessageAttachmentsView(ids: ids, session: attachments)
        }
        if !post.isSystem, !reactions.isEmpty || reactionSession != nil {
          MessageReactionsView(
            post: post, values: reactions, session: reactionSession, emoji: emoji,
            enabled: reactionsEnabled)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 8).padding(.top, grouped ? 4 : 14).padding(.bottom, 4)
    .contentShape(Rectangle())
    .accessibilityElement(children: .contain)
  }

  private func thumbnail(_ data: Data) -> NSImage? {
    guard let source = CGImageSourceCreateWithData(data as CFData, nil),
      let image = CGImageSourceCreateThumbnailAtIndex(
        source, 0,
        [
          kCGImageSourceCreateThumbnailFromImageAlways: true,
          kCGImageSourceThumbnailMaxPixelSize: 64,
          kCGImageSourceCreateThumbnailWithTransform: true,
        ] as CFDictionary)
    else { return nil }
    return NSImage(cgImage: image, size: NSSize(width: 32, height: 32))
  }
}
