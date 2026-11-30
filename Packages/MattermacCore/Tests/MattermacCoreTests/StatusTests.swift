import Foundation
import Testing

@testable import MattermacCore

private actor StatusHTTP: HTTPTransport {
  private(set) var requests: [URLRequest] = []
  var failWrites = false
  var customProp: String? =
    #"{"emoji":"calendar","text":"In a meeting","duration":"one_hour","expires_at":"2099-01-01T10:00:00Z"}"#

  func failWrites(_ value: Bool) { failWrites = value }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    let path = request.url?.path ?? ""
    var body = Data("{}".utf8)
    var code = 200
    switch (request.httpMethod ?? "", path) {
    case ("GET", "/api/v4/users/me"):
      let props = customProp.map { ["customStatus": $0, "other": "x"] } ?? [:]
      body = try JSONSerialization.data(withJSONObject: [
        "id": "me", "username": "me", "props": props,
      ])
    case ("GET", "/api/v4/users/me/status"):
      body = Data(#"{"user_id":"me","status":"away","dnd_end_time":0}"#.utf8)
    case ("PUT", "/api/v4/users/me/status"):
      code = failWrites ? 500 : 200
      body = request.httpBody ?? Data()
    case ("PUT", "/api/v4/users/me/status/custom"), ("DELETE", "/api/v4/users/me/status/custom"):
      code = failWrites ? 500 : 200
      body = Data(#"{"status":"OK"}"#.utf8)
    default:
      code = 404
    }
    return HTTPResponse(
      data: body,
      response: HTTPURLResponse(
        url: request.url!, statusCode: code, httpVersion: nil,
        headerFields: ["Content-Type": "application/json"])!)
  }
}

@MainActor private func statusSession(_ http: StatusHTTP, now: Date = Date()) throws
  -> StatusSession
{
  let server = try MattermostServer("https://example.com")
  let session = StatusSession(now: { now })
  session.start(
    client: try MattermostAPIClient(server: server, transport: http, log: { _ in }),
    credential: SessionCredential(server: server, userID: "me", token: try SessionToken("test")),
    expire: {})
  return session
}

@MainActor private func eventually(_ condition: () -> Bool) async throws {
  for _ in 0..<1_000 {
    if condition() { return }
    try await Task.sleep(for: .milliseconds(2))
  }
  Issue.record("Condition not met")
}

@Test func customStatusDecodesServerPropAndRoundTrips() throws {
  let status = try #require(
    CustomStatus.fromProp(
      #"{"emoji":"house","text":"WFH","duration":"today","expires_at":"2025-10-26T21:59:59.999Z"}"#
    ))
  #expect(status.emoji == "house")
  #expect(status.duration == .today)
  #expect(abs((status.expiresAt?.timeIntervalSince1970 ?? 0) - 1_761_515_999.999) < 0.01)
  let forever = try #require(
    CustomStatus.fromProp(
      #"{"emoji":"x","text":"t","duration":"","expires_at":"0001-01-01T00:00:00Z"}"#))
  #expect(forever.expiresAt == nil)
  #expect(!forever.isExpired(now: .distantFuture))
  #expect(CustomStatus.fromProp(#"{"emoji":"","text":"  "}"#) == nil)
  #expect(CustomStatus.fromProp("not json") == nil)
  #expect(CustomStatus(emoji: "a", text: String(repeating: "x", count: 150)).text.count == 100)

  let ends = Date(timeIntervalSince1970: 1_800_000_000)
  let encoded =
    try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(
        CustomStatus(emoji: "calendar", text: "Meet", duration: .oneHour, expiresAt: ends)))
    as? [String: String]
  #expect(
    encoded == [
      "emoji": "calendar", "text": "Meet", "duration": "one_hour",
      "expires_at": "2027-01-15T08:00:00Z",
    ])
  let plain =
    try JSONSerialization.jsonObject(
      with: JSONEncoder().encode(CustomStatus(emoji: "a", text: "b", expiresAt: ends)))
    as? [String: String]
  #expect(plain == ["emoji": "a", "text": "b", "duration": ""])
}

@Test func statusDurationsMatchMattermostChoices() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(identifier: "Europe/Kyiv"))
  calendar.firstWeekday = 1
  // Wednesday 2025-10-29 14:00 in Kyiv.
  let now = try #require(
    calendar.date(from: DateComponents(year: 2025, month: 10, day: 29, hour: 14)))
  let components: (Date?) -> DateComponents? = { date in
    date.map { calendar.dateComponents([.day, .hour, .minute, .second], from: $0) }
  }
  #expect(CustomStatusDuration.dontClear.expiry(now: now) == nil)
  #expect(CustomStatusDuration.thirtyMinutes.expiry(now: now) == now.addingTimeInterval(1_800))
  #expect(CustomStatusDuration.fourHours.expiry(now: now) == now.addingTimeInterval(14_400))
  #expect(
    components(CustomStatusDuration.today.expiry(now: now, calendar: calendar))
      == DateComponents(day: 29, hour: 23, minute: 59, second: 59))
  #expect(
    components(CustomStatusDuration.thisWeek.expiry(now: now, calendar: calendar))
      == DateComponents(day: 1, hour: 23, minute: 59, second: 59))
  #expect(CustomStatusDuration.dateAndTime.expiry(now: now, custom: now) == nil)
  #expect(
    CustomStatusDuration.dateAndTime.expiry(now: now, custom: now.addingTimeInterval(60))
      == now.addingTimeInterval(60))
  #expect(
    components(DoNotDisturbDuration.tomorrow.expiry(now: now, calendar: calendar))
      == DateComponents(day: 30, hour: 9, minute: 0, second: 0))
  #expect(DoNotDisturbDuration.twoHours.expiry(now: now) == now.addingTimeInterval(7_200))

  let locale = Locale(identifier: "en_US")
  #expect(
    StatusExpiryText.until(
      now.addingTimeInterval(1_800), now: now, calendar: calendar, locale: locale
    )
    .hasPrefix("Until 2:30"))
  #expect(
    StatusExpiryText.until(
      now.addingTimeInterval(86_400), now: now, calendar: calendar, locale: locale
    ).hasPrefix("Until tomorrow 2:00"))
  #expect(
    StatusExpiryText.until(
      now.addingTimeInterval(3 * 86_400), now: now, calendar: calendar, locale: locale
    ).contains("Sat"))
}

@Test @MainActor func statusSessionLoadsSetsAndClearsOwnStatus() async throws {
  let http = StatusHTTP()
  let session = try statusSession(http)
  defer { session.stop() }
  session.refresh()
  try await eventually { session.availability == .away && session.customStatus != nil }
  #expect(session.visibleCustomStatus?.text == "In a meeting")
  #expect(session.dndEnds == nil)

  let ends = Date(timeIntervalSince1970: 4_000_000_000)
  await session.setAvailability(.dnd, dndEnds: ends)
  #expect(session.availability == .dnd)
  #expect(session.dndEnds == ends)
  let put = try #require(await http.requests.last)
  let putBody = try #require(put.httpBody)
  let sent = try #require(JSONSerialization.jsonObject(with: putBody) as? [String: Any])
  #expect(sent["status"] as? String == "dnd")
  #expect(sent["dnd_end_time"] as? Int == 4_000_000_000)
  #expect(put.value(forHTTPHeaderField: "Authorization") == "Bearer test")

  await session.setAvailability(.online, dndEnds: ends)
  #expect(session.availability == .online)
  #expect(session.dndEnds == nil)
  let online = try #require(await http.requests.last?.httpBody)
  #expect(
    (try JSONSerialization.jsonObject(with: online) as? [String: Any])?["dnd_end_time"] == nil)

  // Socket presence from another client updates only the signed-in user.
  session.observe(userID: "peer", status: "offline")
  #expect(session.availability == .online)
  session.observe(userID: "me", status: "away")
  #expect(session.availability == .away)

  let custom = CustomStatus(
    emoji: "palm_tree", text: "Vacation", duration: .thisWeek, expiresAt: ends)
  await session.setCustomStatus(custom)
  #expect(session.customStatus == custom)
  #expect(await http.requests.last?.httpMethod == "PUT")
  await session.clearCustomStatus()
  #expect(session.customStatus == nil)
  #expect(await http.requests.last?.httpMethod == "DELETE")

  await http.failWrites(true)
  await session.setCustomStatus(custom)
  #expect(session.customStatus == nil)
  #expect(session.notice != nil)
  #expect(!session.isSaving)
}

@Test @MainActor func expiredCustomStatusIsHiddenAndNeverSent() async throws {
  let http = StatusHTTP()
  let now = Date(timeIntervalSince1970: 4_200_000_000)
  let session = try statusSession(http, now: now)
  defer { session.stop() }
  session.refresh()
  try await eventually { session.availability == .away }
  // The server prop expires in 2099, before `now`.
  #expect(session.customStatus == nil)
  let before = await http.requests.count
  await session.setCustomStatus(
    CustomStatus(
      emoji: "a", text: "b", duration: .oneHour, expiresAt: now.addingTimeInterval(-1)))
  #expect(await http.requests.count == before)
}

@Test func customStatusSummaryIncludesExpiry() throws {
  var calendar = Calendar(identifier: .gregorian)
  calendar.timeZone = try #require(TimeZone(identifier: "UTC"))
  let locale = Locale(identifier: "en_US")
  let now = try #require(
    calendar.date(from: DateComponents(year: 2025, month: 10, day: 29, hour: 14)))
  let meeting = CustomStatus(
    emoji: "calendar", text: "In a meeting", duration: .oneHour,
    expiresAt: now.addingTimeInterval(3_600))
  #expect(
    meeting.summary(now: now, calendar: calendar, locale: locale)
      .hasPrefix("In a meeting · Until 3:00"))
  let vacation = CustomStatus(
    emoji: "palm_tree", text: "", duration: .dateAndTime,
    expiresAt: now.addingTimeInterval(86_400))
  #expect(
    vacation.summary(now: now, calendar: calendar, locale: locale)
      .hasPrefix(":palm_tree: · Until tomorrow 2:00"))
  let forever = CustomStatus(emoji: "coffee", text: "Break")
  #expect(forever.summary(now: now, calendar: calendar, locale: locale) == "Break")
}
