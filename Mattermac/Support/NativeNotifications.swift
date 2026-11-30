import AppKit
import MattermacCore
import Observation
import UserNotifications

@MainActor @Observable final class NativeNotifications: NSObject, UNUserNotificationCenterDelegate {
  private(set) var permissionMessage = "Enable notifications for mentions and direct messages."
  @ObservationIgnored private weak var realtime: RealtimeSession?
  @ObservationIgnored private let center = UNUserNotificationCenter.current()
  @ObservationIgnored private var accountID: UUID?
  @ObservationIgnored private var deliveryTask: Task<Void, Never>?
  @ObservationIgnored var openWindow: (() -> Void)?

  override init() {
    super.init()
    center.delegate = self
  }

  func attach(_ realtime: RealtimeSession?) {
    self.realtime = realtime
    realtime?.notifications.deliver = { [weak self] notification in self?.send(notification) }
    realtime?.notifications.conversationVisible = { [weak realtime] channel, _ in
      NSApp.isActive && NSApp.keyWindow?.isVisible == true
        && realtime?.notifications.isVisible(channelID: channel) == true
    }
    observeSession()
  }

  private func observeSession() {
    withObservationTracking {
      synchronize()
    } onChange: { [weak self] in
      Task { @MainActor in self?.observeSession() }
    }
  }

  func synchronize() {
    let next = realtime?.notifications.accountID
    if accountID != next {
      accountID = next
      deliveryTask?.cancel()
      center.removeAllPendingNotificationRequests()
      center.removeAllDeliveredNotifications()
    }
    let count = realtime?.notifications.badgeCount ?? 0
    // Mattermost desktop style: a count for mentions and direct messages, a dot for other unread.
    let unread = realtime?.notifications.hasUnread ?? false
    NSApp.dockTile.badgeLabel = count > 0 ? String(count) : unread ? "•" : nil
  }

  func requestPermission() async {
    do {
      let granted = try await center.requestAuthorization(options: [.alert, .sound, .badge])
      permissionMessage =
        granted
        ? "Notifications enabled. macOS Focus and notification settings control delivery."
        : "Notifications disabled. Enable Mattermac in System Settings → Notifications."
    } catch {
      permissionMessage = "Could not request notification permission. Try again."
    }
  }

  private func send(_ notification: ConversationNotification) {
    guard let account = realtime?.notifications.accountID else { return }
    let content = UNMutableNotificationContent()
    content.title = "Mattermac"
    content.body = notification.mentioned ? "You were mentioned." : "New message."
    if notification.sound { content.sound = .default }
    content.userInfo = [
      "account": account.uuidString, "channel": notification.channelID,
      "root": notification.rootID,
    ]
    let request = UNNotificationRequest(
      identifier: account.uuidString + ":" + notification.id, content: content, trigger: nil)
    // Serialize submissions so account cleanup can wait for any in-flight OS add call.
    let previous = deliveryTask
    deliveryTask = Task { [weak self] in
      await previous?.value
      guard let self, !Task.isCancelled, realtime?.notifications.accountID == account else {
        return
      }
      do {
        try await center.add(request)
        if realtime?.notifications.accountID != account {
          center.removePendingNotificationRequests(withIdentifiers: [request.identifier])
          center.removeDeliveredNotifications(withIdentifiers: [request.identifier])
        }
      } catch {
        permissionMessage = "Notification delivery failed. Check System Settings → Notifications."
      }
    }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, willPresent notification: UNNotification
  ) async -> UNNotificationPresentationOptions {
    let account = notification.request.content.userInfo["account"] as? String
    let channel = notification.request.content.userInfo["channel"] as? String
    let root = notification.request.content.userInfo["root"] as? String ?? ""
    return await MainActor.run {
      guard account == self.realtime?.notifications.accountID?.uuidString else { return [] }
      if let channel,
        self.realtime?.notifications.conversationVisible?(channel, root) == true
      {
        return []
      }
      return [.banner, .list, .sound]
    }
  }

  nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse
  ) async {
    guard response.actionIdentifier == UNNotificationDefaultActionIdentifier else { return }
    let info = response.notification.request.content.userInfo
    let account = info["account"] as? String
    let channel = info["channel"] as? String
    let root = info["root"] as? String
    await MainActor.run {
      self.openConversation(account: account, channel: channel, root: root)
    }
  }

  func openConversation(account: String?, channel: String?, root: String?) {
    guard let realtime, let account,
      account == realtime.notifications.accountID?.uuidString, let channel,
      realtime.synchronization.channels.contains(where: { $0.id == channel })
    else { return }
    realtime.selectChannel(channel)
    if let root, !root.isEmpty {
      realtime.thread.open(
        MattermostPost(
          id: root, userID: "", channelID: channel, rootID: "", message: "",
          createAt: 0, updateAt: 0, deleteAt: 0, hasReactions: nil))
    }
    openWindow?()
    NSApp.activate(ignoringOtherApps: true)
  }
}
