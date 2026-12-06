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
  /// Shows a green dot: the thread has replies the user has not read.
  var unreadThread = false
  var openThread: (() -> Void)? = nil
  /// Loaded integration icon for `post.overrideIconURL`; nil shows a neutral icon.
  var postIcon: Data? = nil
  var loadPostIcon: ((String) async -> Void)? = nil
  /// The author's presence; shown on the avatar of real user posts only.
  var presence: String? = nil
  /// Draws a bar before thread replies; off where every row belongs to one thread.
  var marksReplies = true
  var reactorName: (String) -> String? = { _ in nil }
  var loadReactor: (@MainActor (String) async -> Void)? = nil
  /// The signed-in user wrote this post; bubble mode tints it and may align it right.
  var isOwn = false
  /// Last row of an author run. Bubble mode draws the tail and avatar here.
  var endsGroup = true
  /// Bubble mode quotes the thread root above a channel reply.
  var replyQuote: ReplyQuote? = nil
  @AppStorage(AppStorageKey.messageBubbles) private var bubbles = true
  @AppStorage(AppStorageKey.ownMessagesOnRight) private var ownOnRight = true
  @State private var hovering = false
  @State private var expanded = false
  @State private var collapsible = false
  @Environment(\.messageLinks) private var links

  private var usesBubble: Bool { bubbles && !post.isSystem }
  private var trailingBubble: Bool { usesBubble && isOwn && ownOnRight }

  /// Plain rows show the avatar on a group's first row; bubbles on its last, beside the tail.
  private var drawsAvatar: Bool {
    usesBubble ? endsGroup && !trailingBubble : !grouped
  }

  private var showsPresence: Bool {
    drawsAvatar && !post.isSystem && post.overrideIconURL == nil && post.overrideUsername == nil
      && (author?.deleteAt ?? 0) == 0
  }

  private var date: Date { Date(timeIntervalSince1970: Double(post.createAt) / 1_000) }
  private var edited: Bool { (post.editAt ?? 0) > 0 }
  private var name: String {
    if let override = post.overrideUsername { return override }
    return author?.displayName ?? "Unknown author"
  }
  private var isIntegration: Bool { post.overrideUsername != nil || post.overrideIconURL != nil }

  /// The author's own custom status; integration identities never borrow it.
  private var customStatus: CustomStatus? {
    guard !post.isSystem, post.overrideUsername == nil, post.overrideIconURL == nil,
      (author?.deleteAt ?? 0) == 0
    else { return nil }
    return author?.visibleCustomStatus().flatMap { $0.emoji.isEmpty ? nil : $0 }
  }

  var body: some View {
    Group {
      if usesBubble { bubbleRow } else { plainRow }
    }
    .contentShape(Rectangle())
    .onHover { hovering = $0 }
    .task(id: post.overrideIconURL) {
      if drawsAvatar, let reference = post.overrideIconURL { await loadPostIcon?(reference) }
    }
    .accessibilityElement(children: .contain)
  }

  // MARK: Plain layout

  private var plainRow: some View {
    HStack(alignment: .top, spacing: 10) {
      avatarView
      VStack(alignment: .leading, spacing: 4) {
        // Header Stack
        HStack {
          // User Name and Date Time Stack
          HStack(spacing: 8) {
            if !grouped { Text(post.isSystem ? "System" : name).fontWeight(.semibold) }
            if !grouped { identityBadges }
            Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
              .font(.caption).foregroundStyle(.secondary)
            if edited {
              Text("edited").font(.caption).foregroundStyle(.secondary)
            }
          }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel(
            "\(post.isSystem ? "System" : name), \(date.formatted()), \(edited ? "edited" : "")"
          )
          Spacer()
          // The buttons are taller than the name line. Let them overflow vertically, keeping
          // their hit area, so the header stays one text line high: the name lines up with the
          // avatar's top and sits right above the message body.
          actions.padding(.vertical, -8)
        }
        // Message Stack
        HStack(alignment: .top, spacing: 10) {
          if marksReplies, !post.rootID.isEmpty {
            Rectangle().fill(.secondary.opacity(0.4)).frame(width: 3)
          }
          messageContent
        }
        .fixedSize(horizontal: false, vertical: true)
        attachmentsAndReactions
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(.horizontal, 8).padding(.top, grouped ? 4 : 14).padding(.bottom, 4)
  }

  // MARK: Bubble layout

  private var bubbleRow: some View {
    HStack(alignment: .bottom, spacing: 8) {
      if trailingBubble {
        Spacer(minLength: 60)
        bubbleActions
      } else {
        avatarView
      }
      bubble.layoutPriority(1)
      if !trailingBubble {
        bubbleActions
        Spacer(minLength: 60)
      }
    }
    .padding(.horizontal, 12).padding(.top, grouped ? 2 : 10).padding(.bottom, 2)
  }

  private var bubble: some View {
    VStack(alignment: .trailing, spacing: 2) {
      VStack(alignment: .leading, spacing: 4) {
        if !grouped, !trailingBubble {
          HStack(spacing: 6) {
            Text(name).fontWeight(.semibold)
              .foregroundStyle(ChatAppearance.nameColor(for: post.userID))
            identityBadges
          }
        }
        let isReply = marksReplies && !post.rootID.isEmpty
        if isReply, let replyQuote { quote(replyQuote) }
        HStack(alignment: .top, spacing: 10) {
          // A reply whose root is not loaded keeps the plain reply bar.
          if isReply, replyQuote == nil {
            Rectangle().fill(.secondary.opacity(0.4)).frame(width: 3)
          }
          messageContent
        }
        .fixedSize(horizontal: false, vertical: true)
        attachmentsAndReactions
      }
      HStack(spacing: 4) {
        if collapsible {
          CollapseToggle(expanded: $expanded, font: .caption2)
          Text("·")
        }
        if edited { Text("edited") }
        Text(date, format: .dateTime.hour().minute())
      }
      .font(.caption2).foregroundStyle(.secondary)
      .help(date.formatted(date: .complete, time: .shortened))
    }
    .padding(.horizontal, 12).padding(.vertical, 8)
    .background {
      ChatColorFill(
        isOwn ? .ownBubble : .bubble,
        in: MessageBubbleShape(tail: endsGroup, trailing: trailingBubble))
    }
  }

  /// Bubble actions stay out of the way until hover, unless the thread has replies to show.
  /// Hover actions stack above the reply button, so the reply count stays next to the bubble.
  private var bubbleActions: some View {
    VStack(alignment: trailingBubble ? .trailing : .leading, spacing: 0) {
      hoverActions
      replyButton
        .opacity(hovering || replyCount > 0 || unreadThread ? 1 : 0)
    }
    // Fixed size: the high-priority bubble must not squeeze the reply count into a column.
    .fixedSize()
  }

  private func quote(_ quote: ReplyQuote) -> some View {
    let accent = ChatAppearance.nameColor(for: quote.authorID)
    return HStack(spacing: 8) {
      Rectangle().fill(accent).frame(width: 3)
      VStack(alignment: .leading, spacing: 1) {
        Text(quote.author).font(.callout.weight(.semibold)).foregroundStyle(accent)
        if !quote.text.isEmpty {
          Text(verbatim: quote.text).font(.callout).lineLimit(1).truncationMode(.tail)
        }
      }
      .padding(.vertical, 4).padding(.trailing, 8)
    }
    .fixedSize(horizontal: false, vertical: true)
    .background(accent.opacity(0.12))
    .clipShape(RoundedRectangle(cornerRadius: 6))
    .accessibilityElement(children: .ignore)
    .accessibilityLabel("Reply to \(quote.author): \(quote.text)")
  }

  // MARK: Shared parts

  private var avatarView: some View {
    Group {
      if post.isSystem {
        Image(systemName: "info.circle").foregroundStyle(.secondary)
      } else if drawsAvatar {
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
    .frame(width: 32, height: 32)
    .clipShape(RoundedRectangle(cornerRadius: usesBubble ? 16 : 6))
    .overlay(alignment: .bottomTrailing) {
      if showsPresence, let presence {
        PresenceDot(presence: presence, size: 10).offset(x: 3, y: 3)
      }
    }
    .accessibilityHidden(true)
  }

  @ViewBuilder private var identityBadges: some View {
    if let customStatus {
      ReactionEmojiView(name: customStatus.emoji, store: emoji, size: 14)
        .help(customStatus.summary())
    }
    if isIntegration {
      // Mark integration-supplied identities so they cannot pass as real users.
      Text("BOT")
        .font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
        .padding(.horizontal, 4).padding(.vertical, 1)
        .background(.secondary.opacity(0.15), in: RoundedRectangle(cornerRadius: 3))
        .help("Posted by an integration")
    }
  }

  // Header actions sit close together; each keeps a small padded hit area.
  private var actions: some View {
    HStack(spacing: 0) {
      hoverActions
      replyButton
    }
  }

  /// Add reaction and Copy link, shown only on hover. Hidden, not removed, so the other
  /// actions do not shift when the pointer arrives.
  private var hoverActions: some View {
    HStack(spacing: 0) {
      if !post.isSystem, let reactionSession {
        AddReactionButton(
          post: post, session: reactionSession, emoji: emoji, enabled: reactionsEnabled)
      }
      if !post.isSystem, let url = links?.permalink(post) {
        CopyLinkButton(url: url)
      }
    }
    .opacity(hovering ? 1 : 0)
    .allowsHitTesting(hovering)
  }

  @ViewBuilder private var replyButton: some View {
    if !post.isSystem, let openThread {
      Button {
        openThread()
      } label: {
        HStack(spacing: 5) {
          Image(systemName: "arrow.turn.up.left").imageScale(.large)
          if unreadThread {
            Circle().fill(.green).frame(width: 8, height: 8)
              .accessibilityHidden(true)
          }
          if replyCount > 0 {
            Text("\(replyCount)").fontWeight(.medium).monospacedDigit()
          }
        }
        .font(.body)
        .padding(.horizontal, 4).padding(.vertical, 3)
        .contentShape(.rect)
      }
      .buttonStyle(.borderless)
      .accessibilityValue(
        [replyCount > 0 ? "\(replyCount) replies" : "", unreadThread ? "unread" : ""]
          .filter { !$0.isEmpty }.joined(separator: ", ")
      )
      .help(unreadThread ? "Thread has unread replies" : "Reply in thread")
      .accessibilityLabel("Reply in thread")
    }
  }

  private var messageContent: some View {
    // Bubbles show the toggle on the time line; plain rows keep it under the text.
    CollapsibleContent(
      expanded: $expanded, showsToggle: !usesBubble, collapsible: $collapsible
    ) {
      VStack(alignment: .leading, spacing: 6) {
        if !post.message.isEmpty {
          MessageTextView(message: post.message, emoji: emoji)
            .foregroundStyle(post.isSystem ? .secondary : .primary)
        }
        let cards = post.messageAttachments
        if !cards.isEmpty { PostAttachmentsView(attachments: cards, emoji: emoji) }
      }
    }
  }

  @ViewBuilder private var attachmentsAndReactions: some View {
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
