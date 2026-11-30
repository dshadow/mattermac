import Foundation

/// The four Mattermost availability values the signed-in user can choose.
public enum UserAvailability: String, CaseIterable, Sendable, Identifiable {
  case online, away, dnd, offline
  public var id: String { rawValue }
}

/// Server presence for one user. `dnd_end_time` is Unix seconds, 0 when DND does not expire.
public struct UserStatusRecord: Codable, Sendable, Equatable {
  public let userID: String
  public let status: String
  public var dndEndTime: Int64?

  enum CodingKeys: String, CodingKey {
    case userID = "user_id"
    case status
    case dndEndTime = "dnd_end_time"
  }

  public init(userID: String, status: String, dndEndTime: Int64? = nil) {
    self.userID = userID
    self.status = status
    self.dndEndTime = dndEndTime
  }

  public var dndEnds: Date? {
    guard status == UserAvailability.dnd.rawValue, let dndEndTime, dndEndTime > 0 else {
      return nil
    }
    return Date(timeIntervalSince1970: TimeInterval(dndEndTime))
  }
}

/// Mattermost custom status as stored in the user's `customStatus` prop.
public struct CustomStatus: Codable, Sendable, Equatable {
  public static let textLimit = 100

  public var emoji: String
  public var text: String
  public var duration: CustomStatusDuration
  public var expiresAt: Date?

  enum CodingKeys: String, CodingKey {
    case emoji, text, duration
    case expiresAt = "expires_at"
  }

  public init(
    emoji: String, text: String, duration: CustomStatusDuration = .dontClear,
    expiresAt: Date? = nil
  ) {
    self.emoji = emoji
    self.text = String(text.prefix(Self.textLimit))
    self.duration = duration
    self.expiresAt = duration == .dontClear ? nil : expiresAt
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    emoji = (try? container.decodeIfPresent(String.self, forKey: .emoji)) ?? ""
    text = String(
      ((try? container.decodeIfPresent(String.self, forKey: .text)) ?? "").prefix(Self.textLimit))
    duration =
      (try? container.decodeIfPresent(String.self, forKey: .duration))
      .flatMap(CustomStatusDuration.init(rawValue:)) ?? .dontClear
    let raw = (try? container.decodeIfPresent(String.self, forKey: .expiresAt)) ?? ""
    // Go's zero time ("0001-01-01T00:00:00Z") means the status never expires.
    expiresAt = Self.parseDate(raw).flatMap { $0.timeIntervalSince1970 > 0 ? $0 : nil }
    if duration == .dontClear { expiresAt = nil }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    try container.encode(emoji, forKey: .emoji)
    try container.encode(text, forKey: .text)
    try container.encode(duration.rawValue, forKey: .duration)
    if duration != .dontClear, let expiresAt {
      try container.encode(expiresAt.ISO8601Format(), forKey: .expiresAt)
    }
  }

  public var isEmpty: Bool {
    emoji.isEmpty && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
  }

  public func isExpired(now: Date = Date()) -> Bool {
    guard duration != .dontClear, let expiresAt else { return false }
    return expiresAt <= now
  }

  /// Tooltip text: "On vacation · Until tomorrow 9:00 AM". Falls back to the emoji name when
  /// there is no text; statuses that never clear have no expiry part.
  public func summary(
    now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
  ) -> String {
    let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
    var parts = [trimmed.isEmpty ? (emoji.isEmpty ? "Custom status" : ":\(emoji):") : trimmed]
    if let expiresAt {
      parts.append(StatusExpiryText.until(expiresAt, now: now, calendar: calendar, locale: locale))
    }
    return parts.joined(separator: " · ")
  }

  /// Decodes the JSON string the server keeps in `props.customStatus`.
  public static func fromProp(_ value: String?) -> CustomStatus? {
    guard let value, !value.isEmpty, value.utf8.count <= 4_096,
      let status = try? JSONDecoder().decode(CustomStatus.self, from: Data(value.utf8)),
      !status.isEmpty
    else { return nil }
    return status
  }

  private static func parseDate(_ raw: String) -> Date? {
    guard !raw.isEmpty else { return nil }
    if let date = try? Date(raw, strategy: .iso8601) { return date }
    return try? Date(
      raw, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true))
  }

}

/// Mattermost "Clear after" choices, using the server's duration identifiers.
public enum CustomStatusDuration: String, CaseIterable, Sendable, Identifiable {
  case dontClear = ""
  case thirtyMinutes = "thirty_minutes"
  case oneHour = "one_hour"
  case fourHours = "four_hours"
  case today
  case thisWeek = "this_week"
  case dateAndTime = "date_and_time"

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .dontClear: "Don’t clear"
    case .thirtyMinutes: "30 minutes"
    case .oneHour: "1 hour"
    case .fourHours: "4 hours"
    case .today: "Today"
    case .thisWeek: "This week"
    case .dateAndTime: "Choose date and time"
    }
  }

  /// Expiry for this choice; `custom` is used only by `.dateAndTime`.
  public func expiry(
    now: Date = Date(), custom: Date? = nil, calendar: Calendar = .current
  ) -> Date? {
    switch self {
    case .dontClear: nil
    case .thirtyMinutes: now.addingTimeInterval(30 * 60)
    case .oneHour: now.addingTimeInterval(60 * 60)
    case .fourHours: now.addingTimeInterval(4 * 60 * 60)
    case .today:
      calendar.dateInterval(of: .day, for: now).map { $0.end.addingTimeInterval(-1) }
    case .thisWeek:
      calendar.dateInterval(of: .weekOfYear, for: now).map { $0.end.addingTimeInterval(-1) }
    case .dateAndTime: custom.flatMap { $0 > now ? $0 : nil }
    }
  }
}

/// Do Not Disturb durations offered by Mattermost.
public enum DoNotDisturbDuration: String, CaseIterable, Sendable, Identifiable {
  case dontClear, thirtyMinutes, oneHour, twoHours, tomorrow

  public var id: String { rawValue }

  public var title: String {
    switch self {
    case .dontClear: "Don’t clear"
    case .thirtyMinutes: "30 mins"
    case .oneHour: "1 hour"
    case .twoHours: "2 hours"
    case .tomorrow: "Tomorrow"
    }
  }

  /// Tomorrow means 9:00 local time the next day, matching the Mattermost web app.
  public func expiry(now: Date = Date(), calendar: Calendar = .current) -> Date? {
    switch self {
    case .dontClear: nil
    case .thirtyMinutes: now.addingTimeInterval(30 * 60)
    case .oneHour: now.addingTimeInterval(60 * 60)
    case .twoHours: now.addingTimeInterval(2 * 60 * 60)
    case .tomorrow:
      calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now))
        .flatMap { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: $0) }
    }
  }
}

/// Mattermost's default custom status suggestions.
public struct CustomStatusSuggestion: Sendable, Identifiable, Equatable {
  public let emoji: String
  public let text: String
  public let duration: CustomStatusDuration
  public var id: String { text }

  public static let defaults: [Self] = [
    Self(emoji: "calendar", text: "In a meeting", duration: .oneHour),
    Self(emoji: "hamburger", text: "Out for lunch", duration: .thirtyMinutes),
    Self(emoji: "sneezing_face", text: "Out sick", duration: .today),
    Self(emoji: "house", text: "Working from home", duration: .today),
    Self(emoji: "palm_tree", text: "On a vacation", duration: .thisWeek),
  ]
}

/// Only the custom-status prop of `users/me`; other props may be any JSON type.
struct UserStatusProfile: Decodable {
  let id: String
  let customStatus: CustomStatus?

  enum CodingKeys: String, CodingKey { case id, props }
  struct PropsKeys: CodingKey {
    var stringValue: String
    var intValue: Int? { nil }
    init?(stringValue: String) { self.stringValue = stringValue }
    init?(intValue: Int) { nil }
    static let customStatus = PropsKeys(stringValue: "customStatus")!
  }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    id = try container.decode(String.self, forKey: .id)
    let props = try? container.nestedContainer(keyedBy: PropsKeys.self, forKey: .props)
    customStatus = CustomStatus.fromProp(
      (try? props?.decodeIfPresent(String.self, forKey: .customStatus)) ?? nil)
  }
}

public enum StatusExpiryText {
  /// "Until 3:30 PM", "Until tomorrow 9:00 AM" or "Until Mon, Dec 1, 3:30 PM".
  public static func until(
    _ date: Date, now: Date = Date(), calendar: Calendar = .current, locale: Locale = .current
  ) -> String {
    var time = Date.FormatStyle(date: .omitted, time: .shortened, locale: locale)
    time.timeZone = calendar.timeZone
    time.calendar = calendar
    if calendar.isDate(date, inSameDayAs: now) { return "Until \(date.formatted(time))" }
    if let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
      calendar.isDate(date, inSameDayAs: tomorrow)
    {
      return "Until tomorrow \(date.formatted(time))"
    }
    var full = Date.FormatStyle(locale: locale).weekday(.abbreviated).month(.abbreviated)
      .day().hour().minute()
    full.timeZone = calendar.timeZone
    full.calendar = calendar
    return "Until \(date.formatted(full))"
  }
}
