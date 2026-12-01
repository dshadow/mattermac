import Foundation

/// The `@term` being typed at the caret. Offsets are UTF-16, matching AppKit text selection.
public struct MentionQuery: Equatable, Sendable {
  /// Replaced on accept: from `@` through the end of the word under the caret.
  public let range: Range<Int>
  public let term: String

  public static let maximumTermLength = 64

  public static func find(in text: String, caret: Int) -> MentionQuery? {
    let units = Array(text.utf16)
    guard (0...units.count).contains(caret) else { return nil }
    var start = caret
    while start > 0, isNameUnit(units[start - 1]) { start -= 1 }
    guard start > 0, units[start - 1] == 64 else { return nil }  // "@"
    let at = start - 1
    // "@" must begin a word so addresses like a@b.c never trigger suggestions.
    if at > 0, !isBoundary(units[at - 1]) { return nil }
    var end = caret
    while end < units.count, isNameUnit(units[end]) { end += 1 }
    guard caret - start <= maximumTermLength else { return nil }
    let term = String(decoding: units[start..<caret], as: UTF16.self)
    return MentionQuery(range: at..<end, term: term)
  }

  /// Text with the query replaced, and the caret just after the inserted mention.
  public func replacing(in text: String, with username: String) -> (text: String, caret: Int)? {
    let value = text as NSString
    guard range.upperBound <= value.length else { return nil }
    let insertion = "@" + username + " "
    let result = value.replacingCharacters(
      in: NSRange(location: range.lowerBound, length: range.count), with: insertion)
    return (result, range.lowerBound + (insertion as NSString).length)
  }

  // Mattermost usernames: lowercase letters, digits, ".", "-" and "_".
  private static func isNameUnit(_ unit: UInt16) -> Bool {
    (48...57).contains(unit) || (65...90).contains(unit) || (97...122).contains(unit)
      || [45, 46, 95].contains(unit)
  }

  private static func isBoundary(_ unit: UInt16) -> Bool {
    // Whitespace and opening punctuation: space, tab, newlines, ( [ { " ' and the non-breaking space.
    [9, 10, 13, 32, 34, 39, 40, 91, 123, 160].contains(unit)
  }
}

public struct MentionSuggestion: Identifiable, Hashable, Sendable {
  public let username: String
  /// Full name or nickname when it differs from the username; empty otherwise.
  public let name: String
  public let detail: String
  public var id: String { username }

  public init(username: String, name: String = "", detail: String = "") {
    self.username = username
    self.name = name
    self.detail = detail
  }

  init(user: MattermostUser, member: Bool) {
    let name = user.displayName
    self.init(
      username: user.username, name: name == user.username ? "" : name,
      detail: member ? "" : "Not in channel")
  }

  static let special: [MentionSuggestion] = [
    MentionSuggestion(username: "here", detail: "Notifies everyone online in this channel"),
    MentionSuggestion(username: "channel", detail: "Notifies everyone in this channel"),
    MentionSuggestion(username: "all", detail: "Notifies everyone in this channel"),
  ]

  /// Channel members first, then other team members, then matching channel-wide mentions.
  static func merge(_ result: UserAutocomplete, term: String) -> [MentionSuggestion] {
    var seen = Set<String>()
    var values: [MentionSuggestion] = []
    for (user, member) in result.users.map({ ($0, true) })
      + (result.outOfChannel ?? []).map({ ($0, false) })
    where (user.deleteAt ?? 0) == 0 && !user.username.isEmpty && seen.insert(user.username).inserted
    {
      values.append(MentionSuggestion(user: user, member: member))
    }
    let lowered = term.lowercased()
    values += special.filter { $0.username.hasPrefix(lowered) && !seen.contains($0.username) }
    return Array(values.prefix(25))
  }
}

struct UserAutocomplete: Decodable, Sendable {
  let users: [MattermostUser]
  let outOfChannel: [MattermostUser]?

  enum CodingKeys: String, CodingKey {
    case users
    case outOfChannel = "out_of_channel"
  }
}

extension MattermostAPIClient {
  /// Users matching a mention prefix; an empty term lists recent channel members.
  public func mentionSuggestions(
    term: String, teamID: String?, channelID: String, token: SessionToken
  ) async throws -> [MentionSuggestion] {
    guard !channelID.isEmpty, term.utf16.count <= MentionQuery.maximumTermLength else {
      throw APIError.invalidConfiguration
    }
    var query = [
      URLQueryItem(name: "in_channel", value: channelID),
      URLQueryItem(name: "name", value: term),
      URLQueryItem(name: "limit", value: "25"),
    ]
    if let teamID, !teamID.isEmpty { query.append(URLQueryItem(name: "in_team", value: teamID)) }
    let result: UserAutocomplete = try decode(
      await send(.autocompleteUsers, path: ["users", "autocomplete"], query: query, token: token))
    guard result.users.count + (result.outOfChannel?.count ?? 0) <= 200 else {
      throw APIError.decodingFailed
    }
    return MentionSuggestion.merge(result, term: term)
  }
}
