import Foundation
import Testing

@testable import MattermacCore

private actor CommandTransport: HTTPTransport {
  enum Mode { case success, reject, timeout }
  var mode: Mode = .success
  var requests: [URLRequest] = []
  var suggestions = #"[{"Complete":"away","Suggestion":"away","Hint":"","Description":"Away"}]"#
  func setMode(_ value: Mode) { mode = value }

  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    let path = request.url!.path
    var status = 200
    let data: Data
    if path.hasSuffix("/config/client") {
      data = Data(#"{"MaxPostSize":"100"}"#.utf8)
    } else if path.hasSuffix("/commands/execute") {
      switch mode {
      case .timeout: throw URLError(.timedOut)
      case .reject:
        status = 404
        data = Data()
      case .success:
        data = Data(
          #"{"response_type":"ephemeral","text":"You are now away","goto_location":""}"#.utf8)
      }
    } else if path.hasSuffix("/autocomplete_suggestions") {
      data = Data(suggestions.utf8)
    } else if request.httpMethod == "POST", path.hasSuffix("/posts") {
      let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
      var post = MattermostPost(
        id: "post", userID: "user", channelID: body["channel_id"] as! String, rootID: "",
        message: body["message"] as! String, createAt: 100, updateAt: 100, deleteAt: 0,
        hasReactions: false)
      let props = body["props"] as? [String: String]
      post.props = PostCorrelation(clientID: props?["mattermac_client_id"])
      data = try JSONEncoder().encode(post)
      status = 201
    } else {
      data = Data(#"{"order":[],"posts":{}}"#.utf8)
    }
    return HTTPResponse(
      data: data,
      response: HTTPURLResponse(
        url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!)
  }
}

@MainActor private struct CommandFixture {
  let root: URL
  let account: SessionAccount
  let storage: AccountPersistence
  let transport = CommandTransport()
  let composer: MessageComposition
  let api: MattermostAPIClient

  init(team: String? = "team") async throws {
    var base = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { base.deleteLastPathComponent() }
    root = base.appendingPathComponent("tmp/command-tests/\(UUID().uuidString)")
    let server = try MattermostServer("https://example.com/subpath")
    let credential = SessionCredential(
      server: server, userID: "user", token: try SessionToken("test"))
    account = SessionAccount(serverAddress: credential.serverAddress, userID: "user")
    storage = AccountPersistence(root: root)
    try await storage.reconcile(for: account)
    api = try MattermostAPIClient(
      server: server, transport: transport, sleep: { _ in }, log: { _ in })
    composer = MessageComposition(storage: storage)
    composer.commandTeam = { _ in team }
    composer.start(client: api, credential: credential, publish: { _, _ in }, expire: {})
    await composer.selectChannel("channel")
  }

  func requests(_ suffix: String) async -> [URLRequest] {
    await transport.requests.filter { $0.url!.path.hasSuffix(suffix) }
  }
}

@Test func slashCommandDetectionKeepsDoubleSlashLiteral() {
  #expect(SlashCommand.isCommand("/away"))
  #expect(!SlashCommand.isCommand("//away"))
  #expect(!SlashCommand.isCommand(" /away"))
  #expect(SlashCommand.wantsSuggestions("/jira create"))
  #expect(!SlashCommand.wantsSuggestions("/echo one\ntwo"))
  #expect(!SlashCommand.wantsSuggestions("hello"))
}

@Test func suggestionInsertionIsSlashPrefixedWithTrailingSpace() throws {
  let data = Data(
    #"[{"Complete":"jira create","Suggestion":"create"},{"Suggestion":"/away"}]"#.utf8)
  let values = try JSONDecoder().decode([CommandSuggestion].self, from: data)
  #expect(values.map(\.insertion) == ["/jira create ", "/away "])
  #expect(values[0].hint.isEmpty && values[0].description.isEmpty)
}

@Test func commandResponseLinksAreWebOnly() {
  #expect(CommandResponse(gotoLocation: "https://example.com/x").link != nil)
  #expect(CommandResponse(gotoLocation: "file:///etc/passwd").link == nil)
  #expect(CommandResponse(gotoLocation: "javascript:alert(1)").link == nil)
  #expect(CommandResponse(gotoLocation: "").link == nil)
}

@Test func suggestionRequestCarriesInputChannelAndThread() async throws {
  let transport = CommandTransport()
  let api = try MattermostAPIClient(
    server: try MattermostServer("https://example.com"), transport: transport, log: { _ in })
  let values = try await api.commandSuggestions(
    teamID: "team", channelID: "channel", rootID: "root", input: "/aw", token: SessionToken("t"))
  #expect(values.map(\.complete) == ["away"])
  let request = try #require(await transport.requests.first)
  #expect(request.httpMethod == "GET")
  #expect(request.url?.path == "/api/v4/teams/team/commands/autocomplete_suggestions")
  let items = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
  #expect(items.first { $0.name == "user_input" }?.value == "/aw")
  #expect(items.first { $0.name == "channel_id" }?.value == "channel")
  #expect(items.first { $0.name == "root_id" }?.value == "root")
  await #expect(throws: APIError.invalidConfiguration) {
    try await api.commandSuggestions(
      teamID: "team", channelID: "channel", input: "hello", token: SessionToken("t"))
  }
  #expect(await transport.requests.count == 1)
}

@Test @MainActor func suggestionSessionDropsSupersededAnswers() async throws {
  let session = CommandSuggestionSession(delay: .zero)
  let context = CommandSuggestionSession.Context(teamID: "team", channelID: "channel")
  var calls: [String] = []
  session.start { _, input in
    calls.append(input)
    if input == "/a" { try await Task.sleep(for: .milliseconds(200)) }
    return [CommandSuggestion(complete: input + "x", suggestion: input)]
  }
  session.update("/a", context: context)
  try await Task.sleep(for: .milliseconds(20))
  session.update("/aw", context: context)
  for _ in 0..<200 where session.suggestions.isEmpty { try await Task.sleep(for: .milliseconds(2)) }
  #expect(session.input == "/aw")
  #expect(session.suggestions.map(\.complete) == ["/awx"])
  try await Task.sleep(for: .milliseconds(250))
  #expect(session.suggestions.map(\.complete) == ["/awx"])

  session.update("hello", context: context)
  #expect(session.suggestions.isEmpty)
  session.update("/aw", context: context)
  #expect(session.suggestions.map(\.complete) == ["/awx"])  // cached, no new request
  session.dismiss()
  session.update("/aw", context: context)
  #expect(session.suggestions.isEmpty)
  #expect(calls == ["/a", "/aw"])
}

@Test @MainActor func slashCommandExecutesInsteadOfPosting() async throws {
  let f = try await CommandFixture()
  f.composer.updateText("/away ")
  await f.composer.send()
  let requests = await f.requests("/commands/execute")
  try #require(requests.count == 1)
  #expect(requests[0].httpMethod == "POST")
  let body = try JSONDecoder().decode([String: String].self, from: requests[0].httpBody!)
  #expect(body == ["command": "/away", "channel_id": "channel", "team_id": "team", "root_id": ""])
  #expect(await f.requests("/posts").isEmpty)
  #expect(f.composer.text.isEmpty)
  #expect(f.composer.pending.isEmpty)
  #expect(f.composer.commandResponse?.text == "You are now away")
  #expect(f.composer.commandResponse?.link == nil)
  f.composer.dismissCommandResponse()
  #expect(f.composer.commandResponse == nil)
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func doubleSlashPostsLiterally() async throws {
  let f = try await CommandFixture()
  f.composer.updateText("//not a command")
  await f.composer.send()
  #expect(await f.requests("/commands/execute").isEmpty)
  #expect(await f.requests("/posts").count == 1)
  try await f.storage.clear(for: f.account)
}

@Test(arguments: [true, false]) @MainActor
func failedCommandsKeepTextAndAreNeverRetried(timeout: Bool) async throws {
  let f = try await CommandFixture()
  await f.transport.setMode(timeout ? .timeout : .reject)
  f.composer.updateText("/away")
  await f.composer.send()
  #expect(await f.requests("/commands/execute").count == 1)
  #expect(f.composer.text == "/away")
  #expect(f.composer.commandResponse == nil)
  #expect(f.composer.notice?.contains(timeout ? "may have run" : "rejected") == true)
  #expect(f.composer.pending.isEmpty)
  try await f.storage.clear(for: f.account)
}

@Test @MainActor func commandsWithoutTeamDoNotReachServer() async throws {
  let f = try await CommandFixture(team: nil)
  f.composer.updateText("/away")
  await f.composer.send()
  #expect(await f.requests("/commands/execute").isEmpty)
  #expect(f.composer.text == "/away")
  #expect(f.composer.notice != nil)
  try await f.storage.clear(for: f.account)
}
