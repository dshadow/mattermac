import Foundation
import Testing

@testable import MattermacCore

private actor PreferenceTransport: HTTPTransport {
  private(set) var requests: [URLRequest] = []
  var saved: [[String: String]]
  var failsWrites: Bool

  init(saved: [[String: String]] = [], failsWrites: Bool = false) {
    self.saved = saved
    self.failsWrites = failsWrites
  }

  func setFailsWrites(_ value: Bool) { failsWrites = value }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    var status = 200
    var data = Data("{}".utf8)
    if request.httpMethod == "PUT" {
      if failsWrites {
        status = 503
      } else {
        // The server upserts by category and name.
        for value in try JSONDecoder().decode([[String: String]].self, from: request.httpBody!) {
          saved.removeAll { $0["category"] == value["category"] && $0["name"] == value["name"] }
          saved.append(value)
        }
      }
    } else {
      data = try JSONSerialization.data(withJSONObject: saved)
    }
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil,
        headerFields: ["Content-Type": "application/json"])!)
  }
}

private func toneDefaults() -> UserDefaults {
  let name = "EmojiSkinToneTests-\(UUID().uuidString)"
  let defaults = UserDefaults(suiteName: name)!
  defaults.removePersistentDomain(forName: name)
  return defaults
}

private func toneEntry(_ value: String, user: String = "me") -> [String: String] {
  ["user_id": user, "category": "emoji", "name": "emoji_skintone", "value": value]
}

@MainActor private func startedPreferences(
  _ http: PreferenceTransport, defaults: UserDefaults = toneDefaults()
) throws -> EmojiPreferences {
  let preference = EmojiPreferences(defaults: defaults)
  let client = try MattermostAPIClient(
    server: MattermostServer("https://example.com"), transport: http, log: { _ in })
  preference.start(client: client, userID: "me", token: try SessionToken("synthetic"))
  return preference
}

@Test func skinTonePreferenceValuesMatchMattermost() {
  #expect(EmojiSkinTone.standard.preferenceValue == "default")
  #expect(EmojiSkinTone.light.preferenceValue == "1F3FB")
  #expect(EmojiSkinTone.dark.preferenceValue == "1F3FF")
  #expect(EmojiSkinTone(preferenceValue: "1f3fd") == .medium)
  #expect(EmojiSkinTone(preferenceValue: "bogus") == .standard)
}

@Test @MainActor func loadAdoptsServerToneAndCachesIt() async throws {
  let defaults = toneDefaults()
  let http = PreferenceTransport(saved: [toneEntry("1F3FE")])
  let preference = try startedPreferences(http, defaults: defaults)
  await preference.load()
  #expect(preference.tone == .mediumDark)
  #expect(EmojiPreferences(defaults: defaults).tone == .mediumDark)
  let request = try #require(await http.requests.first)
  #expect(request.httpMethod == "GET")
  #expect(request.url?.path == "/api/v4/users/me/preferences")
}

@Test @MainActor func selectSavesMattermostPreference() async throws {
  let http = PreferenceTransport()
  let preference = try startedPreferences(http)
  await preference.select(.light)
  #expect(preference.tone == .light)
  let request = try #require(await http.requests.last)
  #expect(request.httpMethod == "PUT")
  #expect(request.url?.path == "/api/v4/users/me/preferences")
  #expect(await http.saved == [toneEntry("1F3FB")])
}

@Test @MainActor func failedSaveIsRetriedOnNextLoadInsteadOfReverting() async throws {
  let http = PreferenceTransport(saved: [toneEntry("1F3FF")], failsWrites: true)
  let preference = try startedPreferences(http)
  await preference.select(.medium)
  #expect(preference.tone == .medium)
  await http.setFailsWrites(false)
  await preference.load()
  #expect(preference.tone == .medium)
  #expect(await http.saved == [toneEntry("1F3FD")])
}

@Test @MainActor func localToneIsUploadedWhenAccountHasNone() async throws {
  let defaults = toneDefaults()
  defaults.set(EmojiSkinTone.dark.rawValue, forKey: "emojiSkinTone")
  let http = PreferenceTransport()
  let preference = try startedPreferences(http, defaults: defaults)
  await preference.load()
  #expect(preference.tone == .dark)
  #expect(await http.saved == [toneEntry("1F3FF")])
}

@Test @MainActor func socketPreferenceEventsUpdateTone() async throws {
  let preference = try startedPreferences(PreferenceTransport())
  let embedded = String(
    decoding: try JSONSerialization.data(withJSONObject: [toneEntry("1F3FC")]), as: UTF8.self)
  let event = try WebSocketEvent.decode(
    JSONSerialization.data(withJSONObject: [
      "event": "preferences_changed", "seq": 1, "data": ["preferences": embedded],
    ]))
  preference.observe(event.changedPreferences, deleted: false)
  #expect(preference.tone == .mediumLight)
  preference.observe([], deleted: false)
  #expect(preference.tone == .mediumLight)
  let other = try JSONDecoder().decode(
    [ConversationPreference].self,
    from: JSONSerialization.data(withJSONObject: [toneEntry("1F3FF", user: "someone")]))
  preference.observe(other, deleted: false)
  #expect(preference.tone == .mediumLight)
  preference.observe(event.changedPreferences, deleted: true)
  #expect(preference.tone == .standard)
}

private func recentEntry(_ json: String, user: String = "me") -> [String: String] {
  ["user_id": user, "category": "recent_emojis", "name": user, "value": json]
}

private func savedRecent(_ http: PreferenceTransport) async throws -> [RecentEmoji] {
  let entry = try #require(await http.saved.first { $0["category"] == "recent_emojis" })
  #expect(entry["name"] == "me")
  return try JSONDecoder().decode([RecentEmoji].self, from: Data(entry["value"]!.utf8))
}

@Test @MainActor func recordUseRanksByCountThenRecencyAndSavesMattermostFormat() async throws {
  let http = PreferenceTransport()
  let preferences = try startedPreferences(http)
  await preferences.recordUse("smile")
  await preferences.recordUse("+1_dark_skin_tone")
  await preferences.recordUse("tada")
  await preferences.recordUse("+1")
  // Stored without tone so the current tone applies when shown.
  #expect(preferences.recent == ["+1", "tada", "smile"])
  #expect(
    try await savedRecent(http) == [
      RecentEmoji(name: "smile", usageCount: 1), RecentEmoji(name: "tada", usageCount: 1),
      RecentEmoji(name: "+1", usageCount: 2),
    ])
}

@Test @MainActor func recentEmojiAreBoundedAndKeepNewestPick() async throws {
  let preferences = try startedPreferences(PreferenceTransport())
  await preferences.recordUse("heart")
  await preferences.recordUse("heart")
  for index in 0..<EmojiPreferences.recentLimit {
    await preferences.recordUse("e\(index)")
  }
  #expect(preferences.recent.count == EmojiPreferences.recentLimit)
  #expect(preferences.recent.first == "heart")
  #expect(preferences.recent.contains("e\(EmojiPreferences.recentLimit - 1)"))
  #expect(!preferences.recent.contains("e0"))
}

@Test @MainActor func loadReadsRecentEmojiInBothServerFormats() async throws {
  let current = try startedPreferences(
    PreferenceTransport(saved: [
      recentEntry(#"[{"name":"wave","usageCount":1},{"name":"fire","usageCount":4}]"#)
    ]))
  await current.load()
  #expect(current.recent == ["fire", "wave"])
  let legacy = try startedPreferences(PreferenceTransport(saved: [recentEntry(#"["a","b"]"#)]))
  await legacy.load()
  #expect(legacy.recent == ["b", "a"])
}

@Test @MainActor func recentEmojiStayPerAccountAndClearOnStop() async throws {
  let defaults = toneDefaults()
  let preferences = try startedPreferences(PreferenceTransport(), defaults: defaults)
  await preferences.recordUse("smile")
  preferences.stop()
  #expect(preferences.recent.isEmpty)
  let client = try MattermostAPIClient(
    server: MattermostServer("https://example.com"), transport: PreferenceTransport(),
    log: { _ in })
  preferences.start(client: client, userID: "other", token: try SessionToken("synthetic"))
  #expect(preferences.recent.isEmpty)
  preferences.start(client: client, userID: "me", token: try SessionToken("synthetic"))
  #expect(preferences.recent == ["smile"])
}

@Test @MainActor func failedRecentSaveRetriesOnNextLoad() async throws {
  let http = PreferenceTransport(
    saved: [recentEntry(#"[{"name":"old","usageCount":9}]"#)], failsWrites: true)
  let preferences = try startedPreferences(http)
  await preferences.recordUse("new")
  await http.setFailsWrites(false)
  await preferences.load()
  #expect(preferences.recent == ["new"])
  #expect(try await savedRecent(http) == [RecentEmoji(name: "new", usageCount: 1)])
}

@Test @MainActor func socketRecentEmojiEventsReplaceList() async throws {
  let preferences = try startedPreferences(PreferenceTransport())
  let entries = try JSONDecoder().decode(
    [ConversationPreference].self,
    from: JSONSerialization.data(withJSONObject: [
      recentEntry(#"[{"name":"eyes","usageCount":2}]"#)
    ]))
  preferences.observe(entries, deleted: false)
  #expect(preferences.recent == ["eyes"])
  preferences.observe(entries, deleted: true)
  #expect(preferences.recent.isEmpty)
}
