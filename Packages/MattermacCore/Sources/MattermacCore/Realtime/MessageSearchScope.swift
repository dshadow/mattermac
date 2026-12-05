import Foundation

/// Where a message search looks. Channel and thread scopes add a server `in:` filter and
/// drop any result outside the scope, because servers may widen `in:` matches.
public enum MessageSearchScope: Sendable, Hashable, Identifiable {
  public var id: Self { self }

  /// All teams, or one team when `teamID` is set.
  case everywhere(teamID: String?)
  case channel(MattermostChannel)
  case thread(rootID: String, channel: MattermostChannel)

  public var teamID: String? {
    switch self {
    case .everywhere(let teamID): teamID
    case .channel(let channel), .thread(_, let channel):
      channel.teamID.isEmpty ? nil : channel.teamID
    }
  }

  /// Search terms sent to the server for `terms` typed by the user.
  public func terms(for terms: String) -> String {
    switch self {
    case .everywhere: terms
    case .channel(let channel), .thread(_, let channel):
      channel.name.isEmpty ? terms : "\(terms) in:\(channel.name)"
    }
  }

  public func contains(_ post: MattermostPost) -> Bool {
    switch self {
    case .everywhere: true
    case .channel(let channel): post.channelID == channel.id
    case .thread(let rootID, let channel):
      post.channelID == channel.id && post.threadID == rootID
    }
  }
}

extension MattermostChannel: Hashable {
  public func hash(into hasher: inout Hasher) { hasher.combine(id) }
}
