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
  /// Loaded integration icon for `post.overrideIconURL`; nil shows a neutral icon.
  var postIcon: Data? = nil
  var loadPostIcon: ((String) async -> Void)? = nil
  /// The author's presence; shown on the avatar of real user posts only.
  var presence: String? = nil
  var reactorName: (String) -> String? = { _ in nil }
  var loadReactor: (@MainActor (String) async -> Void)? = nil
  @State private var hovering = false

  private var showsPresence: Bool {
    !grouped && !post.isSystem && post.overrideIconURL == nil && post.overrideUsername == nil
      && (author?.deleteAt ?? 0) == 0
  }

  private var date: Date { Date(timeIntervalSince1970: Double(post.createAt) / 1_000) }
  private var name: String {
    if let override = post.overrideUsername { return override }
    return author?.displayName ?? "Unknown author"
  }

  /// The author's own custom status; integration identities never borrow it.
  private var customStatus: CustomStatus? {
    guard !post.isSystem, post.overrideUsername == nil, post.overrideIconURL == nil,
      (author?.deleteAt ?? 0) == 0
    else { return nil }
    return author?.visibleCustomStatus().flatMap { $0.emoji.isEmpty ? nil : $0 }
  }

  var body: some View {
    HStack(alignment: .top, spacing: 10) {
      Group {
        if post.isSystem {
          Image(systemName: "info.circle").foregroundStyle(.secondary)
        } else if !grouped {
          if post.overrideIconURL != nil {
            // Never fall back to the poster's own avatar for an integration-provided icon.
            if let postIcon, let image = thumbnail(postIcon) {
              Image(nsImage: image).resizable().scaledToFill()
            } else {
              Image(systemName: "app.connected.to.app.below.fill").resizable().scaledToFit()
                .padding(4).foregroundStyle(.secondary)
            }
          } else if let avatar, let image = thumbnail(avatar) {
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
      .overlay(alignment: .bottomTrailing) {
        if showsPresence, let presence {
          PresenceDot(presence: presence, size: 10).offset(x: 3, y: 3)
        }
      }
      .accessibilityHidden(true)
      VStack(alignment: .leading, spacing: 4) {
        // Header Stack
        HStack {
          // User Name and Date Time Stack
          HStack(spacing: 8) {
            if !grouped { Text(post.isSystem ? "System" : name).fontWeight(.semibold) }
            if !grouped, let customStatus {
              ReactionEmojiView(name: customStatus.emoji, store: emoji, size: 14)
                .help(customStatus.summary())
            }
            if !grouped, post.overrideUsername != nil || post.overrideIconURL != nil {
              // Mark integration-supplied identities so they cannot pass as real users.
              Text("BOT")
                .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                .padding(.horizontal, 4).padding(.vertical, 1)
                .background(.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
                .help("Posted by an integration")
            }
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
          // Header actions sit close together; each keeps a small padded hit area.
          HStack(spacing: 0) {
            if !post.isSystem, let reactionSession {
              AddReactionButton(
                post: post, session: reactionSession, emoji: emoji, enabled: reactionsEnabled)
            }
            if !post.isSystem, let openThread {
              // Reply in thread button
              Button {
                openThread()
              } label: {
                HStack(spacing: 5) {
                  Image(systemName: "arrow.turn.up.left").imageScale(.large)
                  if replyCount > 0 {
                    Text("\(replyCount)").fontWeight(.medium).monospacedDigit()
                  }
                }
                .font(.body)
                .padding(.horizontal, 4).padding(.vertical, 3)
                .contentShape(.rect)
              }
              .buttonStyle(.borderless)
              .accessibilityValue(replyCount > 0 ? "\(replyCount) replies" : "")
              .help("Reply in thread")
              .accessibilityLabel("Reply in thread")
            }
          }
          // The buttons are taller than the name line. Let them overflow vertically, keeping
          // their hit area, so the header stays one text line high: the name lines up with the
          // avatar's top and sits right above the message body.
          .padding(.vertical, -8)
        }
        // Message Stack
        HStack(alignment: .top, spacing: 10) {
          if !post.rootID.isEmpty {
            Rectangle().fill(.secondary.opacity(0.4)).frame(width: 3)
          }
          VStack(alignment: .leading, spacing: 6) {
            if !post.message.isEmpty {
              MessageTextView(message: post.message, emoji: emoji)
                .foregroundStyle(post.isSystem ? .secondary : .primary)
            }
            let cards = post.messageAttachments
            if !cards.isEmpty { PostAttachmentsView(attachments: cards, emoji: emoji) }
          }
        }
        .fixedSize(horizontal: false, vertical: true)
        if let attachments, let ids = post.fileIDs, !ids.isEmpty {
          MessageAttachmentsView(ids: ids, session: attachments)
        }
        if !post.isSystem,
          !reactions.isEmpty || reactionSession?.notices[post.id] != nil
        {
          MessageReactionsView(
            post: post, values: reactions, session: reactionSession, emoji: emoji,
            enabled: reactionsEnabled, revealsAddButton: hovering,
            reactorName: reactorName, loadReactor: loadReactor)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 8).padding(.top, grouped ? 4 : 14).padding(.bottom, 4)
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .task(id: post.overrideIconURL) {
      if !grouped, let reference = post.overrideIconURL { await loadPostIcon?(reference) }
    }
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
