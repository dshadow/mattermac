import Foundation

public enum MessagePresentation {
  /// One-line preview of a quoted message: whitespace runs collapse to single spaces and
  /// text longer than `limit` characters ends with an ellipsis.
  public static func quoteSnippet(_ message: String, limit: Int = 160) -> String {
    let collapsed = message.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard collapsed.count > limit, limit > 0 else { return collapsed }
    return String(collapsed.prefix(limit)).trimmingCharacters(in: .whitespaces) + "…"
  }

  public static func groups(_ post: MattermostPost, after previous: MattermostPost?) -> Bool {
    guard let previous, !post.isSystem, !previous.isSystem,
      previous.userID == post.userID, previous.channelID == post.channelID,
      previous.overrideUsername == post.overrideUsername,
      previous.overrideIconURL == post.overrideIconURL,
      post.createAt >= previous.createAt, post.createAt - previous.createAt < 300_000
    else { return false }
    return Calendar.current.isDate(
      Date(timeIntervalSince1970: Double(post.createAt) / 1_000),
      inSameDayAs: Date(timeIntervalSince1970: Double(previous.createAt) / 1_000))
  }

  /// Title for a day separator above `post`, or nil when it shares a day with `previous`.
  /// "Today" for the current day; otherwise a localized date, with the year only when it differs.
  public static func dayTitle(
    _ post: MattermostPost, after previous: MattermostPost?, now: Date = Date(),
    calendar: Calendar = .current, locale: Locale = .current
  ) -> String? {
    let date = Date(timeIntervalSince1970: Double(post.createAt) / 1_000)
    if let previous,
      calendar.isDate(
        date, inSameDayAs: Date(timeIntervalSince1970: Double(previous.createAt) / 1_000))
    {
      return nil
    }
    if calendar.isDate(date, inSameDayAs: now) { return "Today" }
    var style = Date.FormatStyle(date: .omitted, time: .omitted, locale: locale, calendar: calendar)
      .weekday(.abbreviated).month(.abbreviated).day()
    if calendar.component(.year, from: date) != calendar.component(.year, from: now) {
      style = style.year()
    }
    style.timeZone = calendar.timeZone
    return date.formatted(style)
  }

  public static func allowsLink(_ url: URL) -> Bool {
    guard !url.absoluteString.unicodeScalars.contains(where: { $0.value < 32 }),
      url.user == nil, url.password == nil
    else { return false }
    switch url.scheme?.lowercased() {
    case "https", "http": return !(url.host ?? "").isEmpty
    case "mailto": return !url.path.isEmpty
    default: return false
    }
  }
}
