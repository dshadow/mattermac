import CoreGraphics
import Foundation

/// Seconds since the last keyboard, mouse, or trackpad input in this login session, from any
/// app. Needs no permission prompt and works with the App Sandbox.
enum SystemIdleTime {
  @Sendable static func seconds() -> TimeInterval? {
    guard let anyInput = CGEventType(rawValue: ~0) else { return nil }
    let idle = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: anyInput)
    return idle.isFinite && idle >= 0 ? idle : nil
  }
}
