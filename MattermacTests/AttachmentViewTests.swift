import AppKit
import SwiftUI
import Testing

@testable import Mattermac
@testable import MattermacCore

@Test @MainActor func nativeComposerInterceptsImagesWithoutChangingMessageText() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let bytes = Data([1, 2, 3])
  board.setData(bytes, forType: .png)
  let editor = AttachmentTextView()
  editor.imagePasteboard = board
  #expect(editor.readablePasteboardTypes.contains(.png))
  editor.string = "Keep message text"
  var received: Data?
  editor.pasteImage = { received = $0 }
  editor.paste(nil)
  #expect(received == bytes)
  #expect(editor.string == "Keep message text")
  received = nil
  editor.isEditable = false
  editor.paste(nil)
  #expect(received == nil)
}

@Test @MainActor func attachmentComposerLaysOutNativeEditorInBothAppearances() async throws {
  let composition = MessageComposition(storage: nil)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 640, height: 400),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  for dark in [false, true] {
    let content = NSHostingView(
      rootView: MessageComposerView(composition: composition, channelID: "fixture")
        .environment(\.colorScheme, dark ? .dark : .light))
    content.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    window.contentView = content
    window.orderFront(nil)
    try await Task.sleep(for: .milliseconds(100))
    content.layoutSubtreeIfNeeded()
    func editor(in view: NSView) -> AttachmentTextView? {
      if let editor = view as? AttachmentTextView { return editor }
      return view.subviews.lazy.compactMap { editor(in: $0) }.first
    }
    let native = try #require(editor(in: content))
    #expect(native.frame.width > 100)
    #expect(native.textContainer?.widthTracksTextView == true)
    let bitmap = try #require(content.bitmapImageRepForCachingDisplay(in: content.bounds))
    content.cacheDisplay(in: content.bounds, to: bitmap)
    #expect(bitmap.pixelsWide > 0 && bitmap.pixelsHigh > 0)
    if ProcessInfo.processInfo.environment["MATTERMAC_ATTACHMENT_SNAPSHOT"] == "1" {
      let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent()
      try bitmap.representation(using: .png, properties: [:])?.write(
        to: root.appendingPathComponent("tmp/phase14/composer-\(dark ? "dark" : "light").png"))
    }
  }
}
