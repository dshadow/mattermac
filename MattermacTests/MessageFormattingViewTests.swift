import AppKit
import SwiftUI
import Testing

@testable import Mattermac
@testable import MattermacCore

private let formattingFixture = """
  # Native message formatting
  **Bold**, *italic*, ~~removed~~, `inline code`, @someone, @channel, ~town-square
  [Open example](https://example.com) · :smile: :thumbsup: :heart: · :fixture_custom: :unavailable_custom:

  > Quoted message with **emphasis**
  > and another line.

  1. First ordered item
  2. Second ordered item
    - Nested unordered item
  - Another item

  ```swift
  // Native syntax highlighting
  let greeting = "Hello"
  if true { print(greeting, 42) }
  ```

  | Name | Status |
  | --- | --- |
  | **Native renderer** | :white_check_mark: |
  | Code | `value | other` |

  ```unknown
  Literal code: @someone :smile: <script>example</script>
  ```
  """

/// Exercise actual SwiftUI task, layout and bitmap rendering in both appearances and narrow panes.
@Test @MainActor func nativeMessageFormattingLaysOutWithoutWebView() async throws {
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 18,
      pixelsHigh: 18, bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true,
      isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
  for x in 0..<18 {
    for y in 0..<18 {
      bitmap.setColor(NSColor(deviceRed: 0.1, green: 0.7, blue: 0.6, alpha: 1), atX: x, y: y)
    }
  }
  let data = try #require(bitmap.representation(using: .png, properties: [:]))
  #expect(bitmap.colorAt(x: 0, y: 0)?.alphaComponent == 1)
  if ProcessInfo.processInfo.environment["MATTERMAC_FORMATTING_SNAPSHOT"] == "1" {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
      .deletingLastPathComponent()
    try data.write(to: root.appending(path: "tmp/phase12/emoji-fixture.png"))
  }
  let emoji = MessageEmojiStore()
  emoji.start(
    client: try MattermostAPIClient(
      server: MattermostServer("https://example.com"),
      transport: FormattingEmojiHTTP(image: data), log: { _ in }),
    token: try SessionToken("synthetic"))
  await emoji.load(["fixture_custom"])
  #expect(emoji.images["fixture_custom"] == data)
  defer { emoji.stop() }
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 640, height: 1_200),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  for dark in [false, true] {
    for width in [320.0, 640.0] {
      let host = NSHostingView(
        rootView:
          MessageTextView(message: formattingFixture, emoji: emoji)
          .padding(16).frame(width: width, alignment: .leading)
          .background(dark ? Color.black : Color.white)
          .environment(\.colorScheme, dark ? .dark : .light))
      host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
      window.contentView = host
      window.setContentSize(NSSize(width: width, height: 1_200))
      window.orderFront(nil)
      let bitmap = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
      for _ in 0..<20 {
        try await Task.sleep(for: .milliseconds(100))
        host.layoutSubtreeIfNeeded()
        host.cacheDisplay(in: host.bounds, to: bitmap)
        if containsFixtureEmoji(bitmap) { break }
      }
      #expect(host.fittingSize.height > 300)
      #expect(bitmap.pixelsWide > 0)
      #expect(containsFixtureEmoji(bitmap))
      // Optional local evidence, never captures account content.
      if ProcessInfo.processInfo.environment["MATTERMAC_FORMATTING_SNAPSHOT"] == "1" {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
          .deletingLastPathComponent()
        let target = root.appending(
          path: "tmp/phase12/formatting-\(dark ? "dark" : "light")-\(Int(width)).png")
        try bitmap.representation(using: .png, properties: [:])?.write(to: target)
      }
    }
  }
}

/// The fixture is sRGB, but the cached bitmap stores display-profile values (for example P3), and
/// `colorAt` tags them with a generic space. Compare raw components with the fixture color
/// converted into the bitmap's own profile.
@MainActor private func containsFixtureEmoji(_ bitmap: NSBitmapImageRep) -> Bool {
  let fixture = NSColor(srgbRed: 0.1, green: 0.7, blue: 0.6, alpha: 1)
  guard let expected = fixture.usingColorSpace(bitmap.colorSpace) else { return false }
  var matches = 0
  for x in stride(from: 0, to: bitmap.pixelsWide, by: 6) {
    for y in stride(from: 0, to: bitmap.pixelsHigh, by: 6) {
      guard let color = bitmap.colorAt(x: x, y: y), color.numberOfComponents >= 3 else {
        continue
      }
      if abs(color.redComponent - expected.redComponent) < 0.06,
        abs(color.greenComponent - expected.greenComponent) < 0.06,
        abs(color.blueComponent - expected.blueComponent) < 0.06
      {
        matches += 1
        if matches >= 8 { return true }
      }
    }
  }
  return false
}

@Test @MainActor func nativeReactionsRenderCountsOwnStateCustomEmojiAndPicker() async throws {
  let bitmap = try #require(
    NSBitmapImageRep(
      bitmapDataPlanes: nil, pixelsWide: 18, pixelsHigh: 18, bitsPerSample: 8,
      samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
      bytesPerRow: 0, bitsPerPixel: 0))
  for x in 0..<18 {
    for y in 0..<18 {
      bitmap.setColor(NSColor(deviceRed: 0.1, green: 0.7, blue: 0.6, alpha: 1), atX: x, y: y)
    }
  }
  let data = try #require(bitmap.representation(using: .png, properties: [:]))
  let client = try MattermostAPIClient(
    server: MattermostServer("https://example.com"),
    transport: FormattingEmojiHTTP(image: data), log: { _ in })
  let emoji = MessageEmojiStore()
  emoji.start(client: client, token: try SessionToken("synthetic"))
  await emoji.load(["fixture_custom"])
  let session = ReactionSession()
  session.start(
    client: client,
    credential: SessionCredential(
      server: try MattermostServer("https://example.com"),
      userID: "me", token: try SessionToken("synthetic")),
    publish: { _, _, _ in }, expire: {})
  defer {
    session.stop()
    emoji.stop()
  }
  let post = MattermostPost(
    id: "post", userID: "peer", channelID: "channel", rootID: "", message: "Native reactions",
    createAt: 1, updateAt: 1, deleteAt: 0, hasReactions: true)
  let reactions: Set<MattermostReaction> = [
    MattermostReaction(userID: "me", postID: "post", emojiName: "+1"),
    MattermostReaction(userID: "peer", postID: "post", emojiName: "+1"),
    MattermostReaction(userID: "peer", postID: "post", emojiName: "heart"),
    MattermostReaction(userID: "me", postID: "post", emojiName: "fixture_custom"),
  ]
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 360, height: 560),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  for dark in [false, true] {
    let host = NSHostingView(
      rootView:
        VStack(alignment: .leading, spacing: 16) {
          MessageRowView(
            post: post, grouped: false, author: nil, avatar: nil,
            reactions: reactions, emoji: emoji, reactionSession: session, reactionsEnabled: true)
          Divider()
          ReactionPickerView(session: session, emoji: emoji, select: { _ in })
        }
        .padding(12).frame(width: 360)
        .background(dark ? Color.black : Color.white)
        .environment(\.colorScheme, dark ? .dark : .light))
    host.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = host
    window.orderFront(nil)
    let result = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
    for _ in 0..<20 {
      try await Task.sleep(for: .milliseconds(100))
      host.layoutSubtreeIfNeeded()
      host.cacheDisplay(in: host.bounds, to: result)
      if containsFixtureEmoji(result) { break }
    }
    #expect(containsFixtureEmoji(result))
    if ProcessInfo.processInfo.environment["MATTERMAC_REACTIONS_SNAPSHOT"] == "1" {
      let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent()
      try result.representation(using: .png, properties: [:])?.write(
        to: root.appending(path: "tmp/phase13/reactions-\(dark ? "dark" : "light").png"))
    }
  }
}

private struct FormattingEmojiHTTP: HTTPTransport {
  let image: Data

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    let names = request.url!.path.hasSuffix("/names")
    let data =
      names
      ? Data(#"[{"id":"aaaaaaaaaaaaaaaaaaaaaaaaaa","name":"fixture_custom"}]"#.utf8) : image
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(
        url: request.url!, statusCode: 200,
        httpVersion: nil, headerFields: ["Content-Type": names ? "application/json" : "image/png"])!
    )
  }
}
