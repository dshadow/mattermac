import AppKit
import MattermacCore
import Network

/// App-wide hooks, independent of window count and scene activation.
@MainActor final class RealtimeLifecycle: NSObject, NSApplicationDelegate {
  let notifications = NativeNotifications()
  private var realtime: RealtimeSession?
  private var monitor: NWPathMonitor?
  private var observers: [NSObjectProtocol] = []

  func start(_ realtime: RealtimeSession?) {
    guard monitor == nil, let realtime else { return }
    self.realtime = realtime
    notifications.attach(realtime)
    let center = NSWorkspace.shared.notificationCenter
    observers.append(
      center.addObserver(forName: NSWorkspace.willSleepNotification, object: nil, queue: .main) {
        [weak self] _ in
        Task { @MainActor in self?.realtime?.suspend() }
      })
    observers.append(
      center.addObserver(forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) {
        [weak self] _ in
        Task { @MainActor in self?.realtime?.resume() }
      })
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] path in
      let available = path.status == .satisfied
      Task { @MainActor in
        // Address/route changes can occur without changing the interface type or index.
        self?.realtime?.networkChanged(available: available)
      }
    }
    self.monitor = monitor
    monitor.start(queue: DispatchQueue(label: "Mattermac.NetworkPath"))
  }

  func applicationWillTerminate(_ notification: Notification) {
    realtime?.stop()
    monitor?.cancel()
    for observer in observers { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
    observers = []
  }

  func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
    // Keep receiving notifications until explicit Quit, including with a single Window scene.
    false
  }

  func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
    guard let realtime else { return .terminateNow }
    Task { @MainActor in
      let channelSaved = await realtime.composition.flushDraft()
      let threadSaved = await realtime.thread.composition.flushDraft()
      if channelSaved && threadSaved {
        sender.reply(toApplicationShouldTerminate: true)
      } else {
        let alert = NSAlert()
        alert.messageText = "Draft could not be saved"
        alert.informativeText =
          "Keep Mattermac open, free disk space, and retry saving. If your session expired, sign in to the same account to recover the draft."
        alert.addButton(withTitle: "Keep Open")
        alert.runModal()
        sender.reply(toApplicationShouldTerminate: false)
      }
    }
    return .terminateLater
  }
}
