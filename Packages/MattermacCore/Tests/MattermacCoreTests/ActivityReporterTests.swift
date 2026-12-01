import Foundation
import Testing

@testable import MattermacCore

private func decode(_ data: Data?) throws -> [String: Any] {
  let data = try #require(data)
  return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
}

@Test func activeUserReportsActivityAfterAuthenticationSequence() throws {
  var reporter = ActivityReporter()
  let message = try decode(reporter.message(idle: 3, now: Date(timeIntervalSince1970: 0)))
  #expect(message["action"] as? String == "user_update_active_status")
  #expect(message["seq"] as? Int == 2)
  let data = try #require(message["data"] as? [String: Any])
  #expect(data["user_is_active"] as? Bool == true)
  #expect(data["manual"] as? Bool == false)
}

@Test func idleOrUnknownUserDoesNotReportActivity() {
  var reporter = ActivityReporter()
  let now = Date(timeIntervalSince1970: 0)
  #expect(reporter.message(idle: ActivityReporter.idleThreshold, now: now) == nil)
  #expect(reporter.message(idle: nil, now: now) == nil)
}

@Test func activityReportsAreThrottled() throws {
  var reporter = ActivityReporter()
  let start = Date(timeIntervalSince1970: 0)
  #expect(reporter.message(idle: 0, now: start) != nil)
  #expect(reporter.message(idle: 0, now: start.addingTimeInterval(59)) == nil)
  let next = try decode(reporter.message(idle: 0, now: start.addingTimeInterval(60)))
  #expect(next["seq"] as? Int == 3)
}

@Test func returningUserReportsImmediatelyAfterIdlePeriod() {
  var reporter = ActivityReporter()
  let start = Date(timeIntervalSince1970: 0)
  #expect(reporter.message(idle: 0, now: start) != nil)
  #expect(reporter.message(idle: 600, now: start.addingTimeInterval(120)) == nil)
  #expect(reporter.message(idle: 1, now: start.addingTimeInterval(125)) != nil)
}
