import Foundation

public enum MessagePresentation {
  public static func groups(_ post: MattermostPost, after previous: MattermostPost?) -> Bool {
    guard let previous, !post.isSystem, !previous.isSystem,
      previous.userID == post.userID, previous.channelID == post.channelID,
      post.createAt >= previous.createAt, post.createAt - previous.createAt < 300_000
    else { return false }
    return Calendar.current.isDate(
      Date(timeIntervalSince1970: Double(post.createAt) / 1_000),
      inSameDayAs: Date(timeIntervalSince1970: Double(previous.createAt) / 1_000))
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
