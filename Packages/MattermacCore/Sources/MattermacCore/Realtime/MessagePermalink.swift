import Foundation

/// Mattermost message permalinks: `<server>/<team>/pl/<post id>`.
public enum MessagePermalink {
  /// Link to a post on `server`, or nil for a malformed team name or post ID.
  public static func url(server: URL, teamName: String, postID: String) -> URL? {
    guard isTeamName(teamName), isPostID(postID),
      var components = URLComponents(url: server, resolvingAgainstBaseURL: false)
    else { return nil }
    var prefix = components.percentEncodedPath
    while prefix.hasSuffix("/") { prefix.removeLast() }
    components.percentEncodedPath = "\(prefix)/\(teamName)/pl/\(postID)"
    components.query = nil
    components.fragment = nil
    return components.url
  }

  /// Post ID of a permalink on `server`, or nil for other origins and paths.
  public static func postID(in url: URL, server: URL) -> String? {
    guard let link = URLComponents(url: url, resolvingAgainstBaseURL: false),
      let base = URLComponents(url: server, resolvingAgainstBaseURL: false),
      link.scheme?.lowercased() == base.scheme?.lowercased(),
      let host = link.host?.lowercased(), host == base.host?.lowercased(),
      effectivePort(link) == effectivePort(base),
      link.user == nil, link.password == nil
    else { return nil }
    var prefix = base.percentEncodedPath
    while prefix.hasSuffix("/") { prefix.removeLast() }
    let path = link.percentEncodedPath
    guard path.hasPrefix(prefix + "/") else { return nil }
    var segments = path.dropFirst(prefix.count + 1).split(
      separator: "/", omittingEmptySubsequences: false
    )
    .map(String.init)
    // Tolerate one trailing slash.
    if segments.count == 4, segments[3].isEmpty { segments.removeLast() }
    guard segments.count == 3, isTeamName(segments[0]), segments[1] == "pl",
      isPostID(segments[2])
    else { return nil }
    return segments[2]
  }

  static func isPostID(_ value: String) -> Bool {
    value.count == 26
      && value.unicodeScalars.allSatisfy { ("a"..."z").contains($0) || ("0"..."9").contains($0) }
  }

  static func isTeamName(_ value: String) -> Bool {
    (1...64).contains(value.count)
      && value.unicodeScalars.allSatisfy {
        ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "-" || $0 == "_"
      }
  }

  private static func effectivePort(_ components: URLComponents) -> Int? {
    if let port = components.port { return port }
    switch components.scheme?.lowercased() {
    case "https": return 443
    case "http": return 80
    default: return nil
    }
  }
}
