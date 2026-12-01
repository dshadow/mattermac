import Foundation
import Testing

@testable import MattermacCore

private actor MentionTransport: HTTPTransport {
  var requests: [URLRequest] = []
  let body =
    #"{"users":[{"id":"1","username":"alice","first_name":"Alice","last_name":"Smith"},"#
    + #"{"id":"2","username":"gone","delete_at":5}],"#
    + #""out_of_channel":[{"id":"3","username":"alex"},{"id":"1","username":"alice"}]}"#

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    return HTTPResponse(
      data: Data(body.utf8),
      response: HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!)
  }
}

@Test func mentionQueryFollowsCaretAndWordBoundaries() {
  #expect(MentionQuery.find(in: "hi @al", caret: 6) == MentionQuery(range: 3..<6, term: "al"))
  #expect(MentionQuery.find(in: "@", caret: 1) == MentionQuery(range: 0..<1, term: ""))
  // Caret inside a name replaces the whole word but searches the typed prefix only.
  #expect(MentionQuery.find(in: "@alice!", caret: 3) == MentionQuery(range: 0..<6, term: "al"))
  #expect(MentionQuery.find(in: "(@bo", caret: 4)?.term == "bo")
  #expect(MentionQuery.find(in: "mail a@b.c", caret: 10) == nil)
  #expect(MentionQuery.find(in: "@al ", caret: 4) == nil)
  #expect(MentionQuery.find(in: "plain", caret: 5) == nil)
  #expect(MentionQuery.find(in: "@al", caret: 9) == nil)
  // UTF-16 offsets: an emoji before the mention counts as two units.
  #expect(MentionQuery.find(in: "😀 @x", caret: 5) == MentionQuery(range: 3..<5, term: "x"))
}

@Test func acceptingMentionReplacesWordAndPlacesCaretAfterSpace() throws {
  let query = try #require(MentionQuery.find(in: "hey @al there", caret: 7))
  let result = try #require(query.replacing(in: "hey @al there", with: "alice"))
  #expect(result.text == "hey @alice  there")
  #expect(result.caret == 11)
}

@Test func mentionSuggestionsListMembersFirstWithoutDuplicatesOrDeletedUsers() async throws {
  let transport = MentionTransport()
  let api = try MattermostAPIClient(
    server: try MattermostServer("https://example.com"), transport: transport, log: { _ in })
  let values = try await api.mentionSuggestions(
    term: "al", teamID: "team", channelID: "channel", token: SessionToken("t"))
  #expect(values.map(\.username) == ["alice", "alex", "all"])
  #expect(values[0].name == "Alice Smith" && values[0].detail.isEmpty)
  #expect(values[1].detail == "Not in channel")
  let request = try #require(await transport.requests.first)
  #expect(request.httpMethod == "GET")
  #expect(request.url?.path == "/api/v4/users/autocomplete")
  let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
  #expect(items.first { $0.name == "name" }?.value == "al")
  #expect(items.first { $0.name == "in_channel" }?.value == "channel")
  #expect(items.first { $0.name == "in_team" }?.value == "team")

  _ = try await api.mentionSuggestions(
    term: "", teamID: nil, channelID: "dm", token: SessionToken("t"))
  let direct = try #require(await transport.requests.last)
  let directItems =
    URLComponents(url: direct.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
  #expect(!directItems.contains { $0.name == "in_team" })
}

@Test @MainActor func mentionSessionDropsSupersededAnswersAndHonorsDismiss() async throws {
  let session = MentionSuggestionSession(delay: .zero)
  var calls: [String] = []
  session.start { term, _ in
    calls.append(term)
    if term == "a" { try await Task.sleep(for: .milliseconds(200)) }
    return [MentionSuggestion(username: term + "x")]
  }
  session.update("@a", caret: 2, channelID: "channel")
  try await Task.sleep(for: .milliseconds(20))
  session.update("@al", caret: 3, channelID: "channel")
  for _ in 0..<200 where session.suggestions.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
  #expect(session.suggestions.map(\.username) == ["alx"])
  #expect(session.input == "@al")
  try await Task.sleep(for: .milliseconds(250))
  #expect(session.suggestions.map(\.username) == ["alx"])

  // Text after the mention changes the input but not the term: no new request.
  session.update("@al hi", caret: 3, channelID: "channel")
  #expect(session.input == "@al hi")
  #expect(session.suggestions.map(\.username) == ["alx"])
  session.dismiss()
  session.update("@al hi", caret: 3, channelID: "channel")
  #expect(session.suggestions.isEmpty)
  session.update("@al hi", caret: 6, channelID: "channel")
  #expect(session.suggestions.isEmpty)
  #expect(calls == ["a", "al"])
}
