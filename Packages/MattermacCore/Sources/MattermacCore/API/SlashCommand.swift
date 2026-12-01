import Foundation

/// Body of `POST /api/v4/commands/execute`.
public struct ExecuteCommand: Encodable, Sendable, Equatable {
  public let command: String
  public let channelID: String
  public let teamID: String
  public let rootID: String

  public init(command: String, channelID: String, teamID: String, rootID: String = "") {
    self.command = command
    self.channelID = channelID
    self.teamID = teamID
    self.rootID = rootID
  }

  enum CodingKeys: String, CodingKey {
    case command
    case channelID = "channel_id"
    case teamID = "team_id"
    case rootID = "root_id"
  }
}

/// The parts of a command response this client presents. Channel posts arrive over the socket.
public struct CommandResponse: Decodable, Sendable, Equatable {
  public let responseType: String?
  public let text: String?
  public let gotoLocation: String?

  public init(responseType: String? = nil, text: String? = nil, gotoLocation: String? = nil) {
    self.responseType = responseType
    self.text = text
    self.gotoLocation = gotoLocation
  }

  enum CodingKeys: String, CodingKey {
    case responseType = "response_type"
    case text
    case gotoLocation = "goto_location"
  }

  /// Only web links are offered; other schemes could launch arbitrary local handlers.
  public var link: URL? {
    guard let gotoLocation, let url = URL(string: gotoLocation),
      ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host() != nil
    else { return nil }
    return url
  }
}

/// One server autocomplete suggestion. `complete` replaces the whole command input.
public struct CommandSuggestion: Decodable, Sendable, Hashable, Identifiable {
  public let complete: String
  public let suggestion: String
  public let hint: String
  public let description: String
  public var id: String { complete + "\u{0}" + suggestion }

  public init(complete: String, suggestion: String, hint: String = "", description: String = "") {
    self.complete = complete
    self.suggestion = suggestion
    self.hint = hint
    self.description = description
  }

  enum CodingKeys: String, CodingKey {
    case complete = "Complete"
    case suggestion = "Suggestion"
    case hint = "Hint"
    case description = "Description"
  }

  public init(from decoder: any Decoder) throws {
    let values = try decoder.container(keyedBy: CodingKeys.self)
    complete = try values.decodeIfPresent(String.self, forKey: .complete) ?? ""
    suggestion = try values.decodeIfPresent(String.self, forKey: .suggestion) ?? ""
    hint = try values.decodeIfPresent(String.self, forKey: .hint) ?? ""
    description = try values.decodeIfPresent(String.self, forKey: .description) ?? ""
  }

  /// Composer text after accepting: always slash-prefixed, ready for the next argument.
  public var insertion: String {
    let value = complete.isEmpty ? suggestion : complete
    return (value.hasPrefix("/") ? value : "/" + value) + " "
  }
}

public enum SlashCommand {
  /// Mattermost runs text starting with one slash; `//text` posts literally.
  public static func isCommand(_ text: String) -> Bool {
    text.hasPrefix("/") && !text.hasPrefix("//")
  }

  /// Suggestions cover the first line only, like the Mattermost web client.
  public static func wantsSuggestions(_ text: String) -> Bool {
    isCommand(text) && !text.contains(where: \.isNewline) && text.utf8.count <= 1_024
  }
}

extension MattermostAPIClient {
  /// Never replayed: a lost response can still mean the command ran.
  public func executeCommand(_ command: ExecuteCommand, token: SessionToken) async throws
    -> CommandResponse
  {
    guard !command.channelID.isEmpty, SlashCommand.isCommand(command.command) else {
      throw APIError.invalidConfiguration
    }
    return try decode(
      await send(
        .executeCommand, path: ["commands", "execute"], token: token, body: encode(command))
    )
  }

  public func commandSuggestions(
    teamID: String, channelID: String, rootID: String = "", input: String, token: SessionToken
  ) async throws -> [CommandSuggestion] {
    guard !teamID.isEmpty, !channelID.isEmpty, SlashCommand.wantsSuggestions(input) else {
      throw APIError.invalidConfiguration
    }
    let values: [CommandSuggestion]? = try decode(
      await send(
        .commandSuggestions, path: ["teams", teamID, "commands", "autocomplete_suggestions"],
        query: [
          URLQueryItem(name: "user_input", value: input),
          URLQueryItem(name: "channel_id", value: channelID),
          URLQueryItem(name: "root_id", value: rootID),
        ], token: token))
    guard (values?.count ?? 0) <= 500 else { throw APIError.decodingFailed }
    return Array((values ?? []).prefix(50))
  }
}
