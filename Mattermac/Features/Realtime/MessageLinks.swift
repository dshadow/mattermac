import AppKit
import MattermacCore
import SwiftUI

/// Permalink actions for message views in every window of one account.
struct MessageLinks: Sendable {
  /// Shareable link to a post, or nil while its team is unknown.
  var permalink: @MainActor @Sendable (MattermostPost) -> URL?
  /// Opens a same-server permalink in the app. Returns false for any other link.
  var open: @MainActor @Sendable (URL) -> Bool

  @MainActor static func copy(_ url: URL) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(url.absoluteString, forType: .URL)
    pasteboard.setString(url.absoluteString, forType: .string)
  }
}

extension EnvironmentValues {
  @Entry var messageLinks: MessageLinks? = nil
}

extension View {
  func messageLinks(_ realtime: RealtimeSession?) -> some View {
    modifier(MessageLinksModifier(realtime: realtime))
  }
}

private struct MessageLinksModifier: ViewModifier {
  let realtime: RealtimeSession?
  @Environment(\.openWindow) private var openWindow

  func body(content: Content) -> some View {
    content.environment(\.messageLinks, realtime.map(links))
  }

  private func links(_ realtime: RealtimeSession) -> MessageLinks {
    let openWindow = openWindow
    return MessageLinks(
      permalink: { realtime.permalink(for: $0) },
      open: { url in
        guard let postID = realtime.permalinkPostID(url) else { return false }
        // Links in thread windows still navigate the main conversation.
        openWindow(id: "main")
        Task {
          // Fall back to the browser when the post is unavailable or another open is pending.
          guard let post = await realtime.search.open(postID: postID) else {
            NSWorkspace.shared.open(url)
            return
          }
          // Like the web app, a reply also opens its thread.
          if !post.rootID.isEmpty { openWindow.thread(post, in: realtime) }
        }
        return true
      })
  }
}

/// Header action that copies the message permalink, with brief confirmation.
struct CopyLinkButton: View {
  let url: URL
  @State private var copied = false

  var body: some View {
    Button {
      MessageLinks.copy(url)
      copied = true
    } label: {
      Image(systemName: copied ? "checkmark" : "link").imageScale(.large)
        .font(.body)
        .frame(minWidth: 18)
        .padding(.horizontal, 4).padding(.vertical, 3)
        .contentShape(.rect)
    }
    .buttonStyle(.borderless)
    .help(copied ? "Link copied" : "Copy link")
    .accessibilityLabel("Copy link")
    .task(id: copied) {
      guard copied else { return }
      try? await Task.sleep(for: .seconds(1.5))
      copied = false
    }
  }
}
