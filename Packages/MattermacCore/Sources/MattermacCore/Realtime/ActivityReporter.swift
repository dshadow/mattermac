import Foundation

/// Keeps the server from setting the user Away while the app runs in the background but the
/// user is at the Mac. Reports only recent input activity, at most once per interval, so a
/// user who walks away still goes Away on the server's own timeout.
struct ActivityReporter {
  /// Matches the server's default `UserStatusAwayTimeout`.
  static let idleThreshold: TimeInterval = 300
  static let interval: TimeInterval = 60
  private var lastReport: Date?
  // Sequence 1 is reserved for the authentication challenge on the same socket.
  private var nextSequence: Int64 = 2

  /// The action to send for this sample, or `nil`. `idle` is seconds since the last user input;
  /// `nil` means unknown and never reports.
  mutating func message(idle: TimeInterval?, now: Date) -> Data? {
    guard let idle, idle >= 0, idle < Self.idleThreshold else { return nil }
    if let lastReport, now.timeIntervalSince(lastReport) < Self.interval { return nil }
    guard
      let data = try? JSONEncoder().encode(
        UserActivityAction(seq: nextSequence, data: .init(userIsActive: true, manual: false)))
    else { return nil }
    lastReport = now
    nextSequence += 1
    return data
  }
}

struct UserActivityAction: Encodable {
  let seq: Int64
  let action = "user_update_active_status"
  let data: Activity
  struct Activity: Encodable {
    let userIsActive: Bool
    let manual: Bool
    enum CodingKeys: String, CodingKey {
      case userIsActive = "user_is_active"
      case manual
    }
  }
}
