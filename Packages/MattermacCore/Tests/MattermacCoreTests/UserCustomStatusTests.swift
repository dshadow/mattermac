import Foundation
import Testing

@testable import MattermacCore

private func decodeUser(props: String) throws -> MattermostUser {
  let json = #"{"id":"peer","username":"peer","props":"# + props + "}"
  return try JSONDecoder().decode(MattermostUser.self, from: Data(json.utf8))
}

@Test func peerCustomStatusDecodesFromProps() throws {
  let user = try decodeUser(
    props: #"{"customStatus":"{\"emoji\":\"palm_tree\",\"text\":\"On vacation\"}"}"#)
  #expect(user.customStatus?.emoji == "palm_tree")
  #expect(user.visibleCustomStatus()?.text == "On vacation")
}

@Test func malformedOrMissingCustomStatusNeverFailsUser() throws {
  #expect(try decodeUser(props: #"{"customStatus":"not json"}"#).customStatus == nil)
  #expect(try decodeUser(props: #"{"customStatus":42,"other":{"x":1}}"#).customStatus == nil)
  #expect(try decodeUser(props: #""weird""#).customStatus == nil)
  let bare = try JSONDecoder().decode(
    MattermostUser.self, from: Data(#"{"id":"peer","username":"peer"}"#.utf8))
  #expect(bare.customStatus == nil)
}

@Test func expiredPeerCustomStatusIsHidden() throws {
  let user = try decodeUser(
    props: #"""
      {"customStatus":"{\"emoji\":\"calendar\",\"text\":\"Meeting\",\"duration\":\"one_hour\",\"expires_at\":\"2020-01-01T00:00:00Z\"}"}
      """#)
  #expect(user.customStatus != nil)
  #expect(user.visibleCustomStatus() == nil)
}

@Test func userCustomStatusSurvivesCodableRoundTrip() throws {
  let user = try decodeUser(
    props: #"{"customStatus":"{\"emoji\":\"coffee\",\"text\":\"Break\"}"}"#)
  let copy = try JSONDecoder().decode(
    MattermostUser.self, from: JSONEncoder().encode(user))
  #expect(copy == user)
  #expect(copy.customStatus?.emoji == "coffee")
}
