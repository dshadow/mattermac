import AppKit
import Testing

@testable import Mattermac
@testable import MattermacCore

@Test @MainActor func notificationClicksValidateAccountAndOpenConversationAndThread() throws {
  let realtime = RealtimeSession()
  let native = NativeNotifications()
  native.attach(realtime)
  realtime.notifications.start(userID: "me")
  realtime.synchronization.setChannels([
    MattermostChannel(
      id: "channel", teamID: "team", name: "test", displayName: "Test", type: "O")
  ])
  var opened = 0
  native.openWindow = { opened += 1 }
  native.openConversation(account: "stale", channel: "channel", root: "root")
  #expect(opened == 0)
  let account = try #require(realtime.notifications.accountID).uuidString
  native.openConversation(account: account, channel: "missing", root: nil)
  #expect(opened == 0)
  native.openConversation(account: account, channel: "channel", root: "root")
  #expect(opened == 1)
  #expect(realtime.synchronization.selectedChannelID == "channel")
  #expect(realtime.thread.channelID == "channel")
  #expect(realtime.thread.rootID == "root")
  realtime.stop()
  native.openConversation(account: account, channel: "channel", root: "root")
  #expect(opened == 1)
}
