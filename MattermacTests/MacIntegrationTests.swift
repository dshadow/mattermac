import AppKit
import MattermacCore
import SwiftUI
import Testing

@testable import Mattermac

@Test(arguments: [false, true])
@MainActor func editModalUsesComposerShortcuts(sendWithEnter: Bool) async throws {
  let suite = "MessageEditShortcutTests.\(UUID().uuidString)"
  let defaults = try #require(UserDefaults(suiteName: suite))
  defer { defaults.removePersistentDomain(forName: suite) }
  defaults.set(sendWithEnter, forKey: "sendWithEnter")
  let post = MattermostPost(
    id: "edit-post", userID: "self", channelID: "channel", rootID: "",
    message: "Original message", createAt: 1, updateAt: 1, deleteAt: 0,
    hasReactions: false)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 500, height: 300),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  let host = NSHostingView(
    rootView: MessageEditView(composition: MessageComposition(storage: nil), post: post)
      .defaultAppStorage(defaults))
  window.contentView = host
  window.orderFront(nil)
  try await Task.sleep(for: .milliseconds(100))
  host.layoutSubtreeIfNeeded()
  func findEditor(in view: NSView) -> AttachmentTextView? {
    if let editor = view as? AttachmentTextView { return editor }
    return view.subviews.lazy.compactMap { findEditor(in: $0) }.first
  }
  let editor = try #require(findEditor(in: host))
  #expect(editor.string == post.message)
  #expect(editor.sendWithEnter == sendWithEnter)
  var saves = 0
  editor.submit = { saves += 1 }
  for modifiers: NSEvent.ModifierFlags in [[], .command, .shift] {
    let event = try #require(
      NSEvent.keyEvent(
        with: .keyDown, location: .zero, modifierFlags: modifiers, timestamp: 0,
        windowNumber: window.windowNumber, context: nil, characters: "\r",
        charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
    let previousSaves = saves
    editor.keyDown(with: event)
    let shouldSave = modifiers == .command || (modifiers.isEmpty && sendWithEnter)
    #expect(saves == previousSaves + (shouldSave ? 1 : 0))
  }
}

@Test(arguments: [false, true])
@MainActor func returnShortcutRequiresOptIn(sendWithEnter: Bool) throws {
  let editor = AttachmentTextView()
  #expect(!editor.sendWithEnter)
  editor.sendWithEnter = sendWithEnter
  var sends = 0
  editor.submit = { sends += 1 }
  let event = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0,
      windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
      isARepeat: false, keyCode: 36))
  editor.keyDown(with: event)
  #expect(sends == (sendWithEnter ? 1 : 0))
  if !sendWithEnter { #expect(editor.string == "\n") }
}

@Test(arguments: [false, true])
@MainActor func shiftReturnDoesNotSend(sendWithEnter: Bool) throws {
  let editor = AttachmentTextView()
  editor.sendWithEnter = sendWithEnter
  var sends = 0
  editor.submit = { sends += 1 }
  let event = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.shift], timestamp: 0,
      windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
      isARepeat: false, keyCode: 36))
  editor.keyDown(with: event)
  #expect(sends == 0)
  #expect(editor.string == "\n")
}

@Test(arguments: [false, true])
@MainActor func commandReturnSendsOnlyFromReceivingComposer(sendWithEnter: Bool) throws {
  let channel = AttachmentTextView()
  let thread = AttachmentTextView()
  channel.sendWithEnter = sendWithEnter
  thread.sendWithEnter = sendWithEnter
  var channelSends = 0
  var threadSends = 0
  channel.submit = { channelSends += 1 }
  thread.submit = { threadSends += 1 }
  let event = try #require(
    NSEvent.keyEvent(
      with: .keyDown, location: .zero, modifierFlags: [.command], timestamp: 0,
      windowNumber: 0, context: nil, characters: "\r", charactersIgnoringModifiers: "\r",
      isARepeat: false, keyCode: 36))
  thread.keyDown(with: event)
  #expect(threadSends == 1)
  #expect(channelSends == 0)
  channel.keyDown(with: event)
  #expect(channelSends == 1)
  thread.isEditable = false
  thread.keyDown(with: event)
  #expect(threadSends == 1)
  channel.setMarkedText(
    "composing", selectedRange: NSRange(location: 9, length: 0),
    replacementRange: NSRange(location: NSNotFound, length: 0))
  #expect(channel.hasMarkedText())
  channel.keyDown(with: event)
  #expect(channelSends == 1)
}

@Test @MainActor func nativeEditorCopiesSelectionAndPastesPlainText() throws {
  let board = NSPasteboard.withUniqueName()
  defer { board.releaseGlobally() }
  let editor = AttachmentTextView()
  editor.isRichText = false
  editor.string = "before selected after"
  editor.setSelectedRange(NSRange(location: 7, length: 8))
  // AppKit can advertise its legacy plain-text type rather than the modern UTI.
  let plainText = try #require(
    editor.writablePasteboardTypes.first {
      $0 == .string || $0.rawValue == "NSStringPboardType"
    })
  board.declareTypes([plainText], owner: nil)
  #expect(editor.writeSelection(to: board, type: plainText))
  #expect(board.string(forType: plainText) == "selected")
  board.clearContents()
  board.setString("pasted\ntext", forType: .string)
  #expect(editor.readSelection(from: board, type: .string))
  #expect(editor.string == "before pasted\ntext after")
  #expect(editor.isSelectable)
}

@Test @MainActor func closingMainWindowKeepsRealtimeApplicationRunning() {
  #expect(
    !RealtimeLifecycle().applicationShouldTerminateAfterLastWindowClosed(NSApplication.shared))
}
