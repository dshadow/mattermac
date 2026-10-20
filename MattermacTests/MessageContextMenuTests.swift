import AppKit
import SwiftUI
import Testing

@testable import Mattermac
@testable import MattermacCore

@Test @MainActor func messageContextMenuOpensAcrossRow() async throws {
  let post = MattermostPost(
    id: "menu-post", userID: "peer", channelID: "channel", rootID: "",
    message: "Context menu message", createAt: 1, updateAt: 1, deleteAt: 0,
    hasReactions: false)
  let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 500, height: 150),
    styleMask: [.titled], backing: .buffered, defer: false)
  window.isReleasedWhenClosed = false
  defer { window.close() }
  let host = NSHostingView(
    rootView: MessageRowView(
      post: post, grouped: false, author: nil, avatar: nil, reactions: []
    )
    .contextMenu {
      Button("Copy message") {}
      Button("Open thread") {}
    }
    .frame(width: 500, height: 150, alignment: .topLeading))
  window.contentView = host
  window.makeKeyAndOrderFront(nil)
  try await Task.sleep(for: .milliseconds(200))
  host.layoutSubtreeIfNeeded()
  for point in [NSPoint(x: 70, y: 43), NSPoint(x: 450, y: 43)] {
    let location = host.convert(point, to: nil)
    let event = try #require(
      NSEvent.mouseEvent(
        with: .rightMouseDown, location: location, modifierFlags: [],
        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
        context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
    let hit = try #require(host.hitTest(point))
    let menu = hit.menu(for: event)
    #expect(menu?.items.contains { $0.title == "Copy message" } == true)
    #expect(menu?.items.contains { $0.title == "Open thread" } == true)
  }
}
