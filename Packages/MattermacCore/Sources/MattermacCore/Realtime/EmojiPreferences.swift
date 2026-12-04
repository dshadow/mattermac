import Foundation
import Observation

/// One entry of Mattermost's `recent_emojis` preference.
public struct RecentEmoji: Codable, Equatable, Sendable {
  public let name: String
  public var usageCount: Int
}

/// The account's emoji skin tone and recently used emoji, shared with the official clients
/// through the server preferences `emoji`/`emoji_skintone` and `recent_emojis`/<user id>.
/// Local copies keep the last values while offline; changes that could not be saved are
/// retried on the next load.
@MainActor @Observable public final class EmojiPreferences {
  nonisolated static let toneCategory = "emoji"
  nonisolated static let toneName = "emoji_skintone"
  nonisolated static let recentCategory = "recent_emojis"
  nonisolated static let toneKey = "emojiSkinTone"
  nonisolated static let recentKeyPrefix = "recentEmoji."
  /// Matches the official web client.
  public nonisolated static let recentLimit = 27

  public private(set) var tone: EmojiSkinTone
  /// Base emoji names (without skin tone), most used first, ties broken by most recent use.
  public var recent: [String] {
    usage.enumerated()
      .sorted { ($0.element.usageCount, $0.offset) > ($1.element.usageCount, $1.offset) }
      .map(\.element.name)
  }
  /// Oldest use first, so the last element is the most recent.
  private var usage: [RecentEmoji] = []
  private let defaults: UserDefaults
  private var client: MattermostAPIClient?
  private var token: SessionToken?
  private var userID = ""
  private var generation = UUID()
  private var toneUnsaved: EmojiSkinTone?
  private var recentUnsaved = false
  /// Bumped on every local change so an older load cannot overwrite a newer one.
  private var revision = 0

  public init(defaults: UserDefaults = .standard) {
    self.defaults = defaults
    tone = EmojiSkinTone(rawValue: defaults.string(forKey: Self.toneKey) ?? "") ?? .standard
  }

  public func start(client: MattermostAPIClient, userID: String, token: SessionToken) {
    stop()
    self.client = client
    self.userID = userID
    self.token = token
    // Recent emoji are per account, so their local copy is too.
    usage =
      defaults.data(forKey: Self.recentKeyPrefix + userID)
      .flatMap { try? JSONDecoder().decode([RecentEmoji].self, from: $0) } ?? []
  }

  /// Ends server access and forgets the account's recent emoji; the tone stays for display.
  public func stop() {
    generation = UUID()
    client = nil
    token = nil
    userID = ""
    usage = []
    toneUnsaved = nil
    recentUnsaved = false
  }

  /// Reads both preferences, or uploads changes made while the server was unreachable.
  public func load() async {
    guard let client, let token, !userID.isEmpty else { return }
    if toneUnsaved != nil || recentUnsaved {
      await save()
      return
    }
    let run = generation
    let start = revision
    let saved: EmojiPreferenceValues
    do { saved = try await client.emojiPreferences(userID: userID, token: token) } catch {
      return
    }
    guard generation == run, revision == start else { return }
    if let recent = saved.recent { storeRecent(recent) }
    if let value = saved.tone {
      storeTone(value)
    } else if tone != .standard {
      // The account never chose a tone; keep the one picked on this Mac.
      await select(tone)
    }
  }

  public func select(_ tone: EmojiSkinTone) async {
    revision += 1
    storeTone(tone)
    toneUnsaved = tone
    await save()
  }

  /// Records one use of an emoji picked from the picker.
  public func recordUse(_ name: String) async {
    guard !userID.isEmpty, !name.isEmpty else { return }
    let base = EmojiSkinTone.base(of: name)
    var values = usage
    let count = values.firstIndex { $0.name == base }.map { values.remove(at: $0).usageCount } ?? 0
    values.append(RecentEmoji(name: base, usageCount: count + 1))
    // Evict the least used, then oldest, never the emoji just picked.
    while values.count > Self.recentLimit,
      let index = values.indices.dropLast().min(by: {
        values[$0].usageCount < values[$1].usageCount
      })
    {
      values.remove(at: index)
    }
    revision += 1
    storeRecent(values)
    recentUnsaved = true
    await save()
  }

  /// Applies `preferences_changed`/`preferences_deleted` events from another client.
  func observe(_ preferences: [ConversationPreference], deleted: Bool) {
    let own = preferences.filter { $0.userID == userID && !userID.isEmpty }
    if let match = own.last(where: { $0.category == Self.toneCategory && $0.name == Self.toneName })
    {
      revision += 1
      toneUnsaved = nil
      storeTone(deleted ? .standard : EmojiSkinTone(preferenceValue: match.value))
    }
    if let match = own.last(where: { $0.category == Self.recentCategory && $0.name == userID }) {
      revision += 1
      recentUnsaved = false
      storeRecent(deleted ? [] : RecentEmoji.decodeList(match.value) ?? usage)
    }
  }

  private func save() async {
    guard let client, let token, !userID.isEmpty else { return }
    let run = generation
    let tone = toneUnsaved
    let recent = recentUnsaved ? usage : nil
    guard tone != nil || recent != nil else { return }
    do {
      try await client.setEmojiPreferences(
        EmojiPreferenceValues(tone: tone, recent: recent), userID: userID, token: token)
      guard generation == run else { return }
      if toneUnsaved == tone { toneUnsaved = nil }
      if recentUnsaved, usage == recent { recentUnsaved = false }
    } catch {
      // Stays unsaved; the next load retries.
    }
  }

  private func storeTone(_ value: EmojiSkinTone) {
    tone = value
    defaults.set(value.rawValue, forKey: Self.toneKey)
  }

  private func storeRecent(_ values: [RecentEmoji]) {
    usage = Array(values.suffix(Self.recentLimit))
    guard !userID.isEmpty else { return }
    defaults.set(try? JSONEncoder().encode(usage), forKey: Self.recentKeyPrefix + userID)
  }
}

/// Emoji preferences read from or written to the server; nil means absent or unchanged.
public struct EmojiPreferenceValues: Equatable, Sendable {
  public var tone: EmojiSkinTone?
  public var recent: [RecentEmoji]?
}

extension RecentEmoji {
  /// Accepts the current `[{name, usageCount}]` format and the older plain name array.
  static func decodeList(_ value: String) -> [RecentEmoji]? {
    let data = Data(value.utf8)
    if let values = try? JSONDecoder().decode([RecentEmoji].self, from: data) {
      return values.filter { !$0.name.isEmpty && $0.usageCount > 0 }
    }
    return (try? JSONDecoder().decode([String].self, from: data))?
      .filter { !$0.isEmpty }.map { RecentEmoji(name: $0, usageCount: 1) }
  }
}

extension EmojiSkinTone {
  /// Mattermost stores the modifier's code point, or `default`.
  public var preferenceValue: String {
    guard let modifier else { return "default" }
    return String(modifier.value, radix: 16, uppercase: true)
  }

  public init(preferenceValue: String) {
    self = Self.allCases.first { $0.preferenceValue == preferenceValue.uppercased() } ?? .standard
  }

  /// The name without any skin-tone suffix.
  public static func base(of name: String) -> String {
    guard let tone = allCases.first(where: { $0 != .standard && name.hasSuffix($0.rawValue) })
    else { return name }
    return String(name.dropLast(tone.rawValue.count))
  }
}

extension MattermostAPIClient {
  public func emojiPreferences(userID: String, token: SessionToken) async throws
    -> EmojiPreferenceValues
  {
    guard !userID.isEmpty else { throw APIError.invalidConfiguration }
    let preferences: [ConversationPreference] = try decode(
      await send(.preferences, path: ["users", userID, "preferences"], token: token))
    let tone = preferences.last {
      $0.category == EmojiPreferences.toneCategory && $0.name == EmojiPreferences.toneName
    }
    let recent = preferences.last {
      $0.category == EmojiPreferences.recentCategory && $0.name == userID
    }
    return EmojiPreferenceValues(
      tone: tone.map { EmojiSkinTone(preferenceValue: $0.value) },
      recent: recent.flatMap { RecentEmoji.decodeList($0.value) })
  }

  /// Writes the given values in one request; nil fields are left untouched on the server.
  public func setEmojiPreferences(
    _ values: EmojiPreferenceValues, userID: String, token: SessionToken
  ) async throws {
    guard !userID.isEmpty else { throw APIError.invalidConfiguration }
    var preferences: [ConversationPreference] = []
    if let tone = values.tone {
      preferences.append(
        ConversationPreference(
          userID: userID, category: EmojiPreferences.toneCategory,
          name: EmojiPreferences.toneName, value: tone.preferenceValue))
    }
    if let recent = values.recent {
      let value = String(decoding: try JSONEncoder().encode(recent), as: UTF8.self)
      preferences.append(
        ConversationPreference(
          userID: userID, category: EmojiPreferences.recentCategory, name: userID, value: value))
    }
    guard !preferences.isEmpty else { return }
    _ = try await send(
      .savePreferences, path: ["users", userID, "preferences"], token: token,
      body: encode(preferences))
  }
}
