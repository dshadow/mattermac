import Foundation
import Testing

@testable import MattermacCore

private func overridePost(_ props: String, id: String = "post", userID: String = "hook")
  throws -> MattermostPost
{
  try JSONDecoder().decode(
    MattermostPost.self,
    from: Data(
      #"{"id":"\#(id)","user_id":"\#(userID)","channel_id":"channel","root_id":"","message":"Synthetic","create_at":1,"update_at":1,"delete_at":0,"props":\#(props)}"#
        .utf8))
}

@Test func integrationOverridesApplyOnlyToWebhookAndBotPosts() throws {
  let webhook = try overridePost(
    #"{"from_webhook":"true","override_username":" Deploy Bot ","override_icon_url":"/api/v4/users/hook/image"}"#
  )
  #expect(webhook.overrideUsername == "Deploy Bot")
  #expect(webhook.overrideIconURL == "/api/v4/users/hook/image")
  let bot = try overridePost(#"{"from_bot":true,"override_username":"Helper"}"#)
  #expect(bot.overrideUsername == "Helper")
  #expect(bot.overrideIconURL == nil)
  // Ordinary user posts cannot impersonate others through props.
  let user = try overridePost(#"{"override_username":"Admin","override_icon_url":"/x.png"}"#)
  #expect(user.overrideUsername == nil && user.overrideIconURL == nil)
  let blank = try overridePost(#"{"from_webhook":"true","override_username":"  "}"#)
  #expect(blank.overrideUsername == nil)
}

@Test func malformedPropsNeverFailPostDecoding() throws {
  let post = try overridePost(
    #"{"from_webhook":1,"override_username":42,"attachments":[{"text":"x"}],"mattermac_client_id":"id"}"#
  )
  #expect(post.props?.clientID == "id")
  #expect(post.overrideUsername == nil)
  #expect(post.isFromIntegration == false)
  let encoded = try JSONEncoder().encode(
    try overridePost(#"{"from_webhook":"true","override_username":"Deploy"}"#))
  let restored = try JSONDecoder().decode(MattermostPost.self, from: encoded)
  #expect(restored.overrideUsername == "Deploy")
}

@Test func postIconPathsStayOnTheSameServer() throws {
  let server = try MattermostServer("https://example.com/subpath")
  #expect(server.apiPath(for: "/subpath/api/v4/users/hook/image") == ["users", "hook", "image"])
  #expect(
    server.apiPath(for: "https://example.com/subpath/api/v4/emoji/abc/image?_=1")
      == ["emoji", "abc", "image"])
  for reference in [
    "https://other.example/subpath/api/v4/users/hook/image",
    "http://example.com/subpath/api/v4/users/hook/image",
    "https://example.com:8443/subpath/api/v4/users/hook/image",
    "https://example.com/api/v4/users/hook/image",
    "https://example.com/subpath/static/icon.png",
    "/subpath/api/v4/users/../image",
    "//other.example/subpath/api/v4/users/hook/image",
    "/subpath/api/v4/users/hook/image\n",
  ] {
    #expect(server.apiPath(for: reference) == nil, "\(reference)")
  }
}

private struct IconHTTP: HTTPTransport {
  func send(_ request: URLRequest) async throws -> HTTPResponse {
    HTTPResponse(
      data: Data(repeating: 0, count: 16),
      response: HTTPURLResponse(
        url: request.url!, statusCode: 200, httpVersion: nil,
        headerFields: ["Content-Type": "image/png"])!)
  }
}

@Test func postIconClientRejectsOtherOriginsBeforeSending() async throws {
  let client = try MattermostAPIClient(
    server: MattermostServer("https://example.com/subpath"), transport: IconHTTP(),
    log: { _ in })
  let token = try SessionToken("synthetic")
  #expect(
    try await client.postIcon(reference: "/subpath/api/v4/users/hook/image", token: token).count
      == 16)
  await #expect(throws: APIError.invalidConfiguration) {
    try await client.postIcon(reference: "https://tracker.example/pixel.png", token: token)
  }
}

@Test func differentIntegrationIdentitiesDoNotGroup() throws {
  let first = try overridePost(#"{"from_webhook":"true","override_username":"Deploy"}"#)
  let same = try overridePost(
    #"{"from_webhook":"true","override_username":"Deploy"}"#, id: "second")
  let other = try overridePost(
    #"{"from_webhook":"true","override_username":"Alerts"}"#, id: "third")
  #expect(MessagePresentation.groups(same, after: first))
  #expect(!MessagePresentation.groups(other, after: first))
}

@Test func realWebhookPayloadUsesOverrideName() throws {
  let post = try JSONDecoder().decode(
    MattermostPost.self,
    from: Data(
      #"""
      {"id":"zyyrytyeeid9jbt9drej63t8dy","create_at":1795613739578,"update_at":1795613739578,
      "edit_at":0,"delete_at":0,"is_pinned":false,"user_id":"81ien11pibyubj8wtxqyh4eg1r",
      "channel_id":"7g3yhn68m7n3ze44j8hmd41dqo","root_id":"","original_id":"",
      "message":"Synthetic","type":"","props":{"from_webhook":"true",
      "override_icon_url":"https://example.org/icon.png","override_username":"deploy-notify",
      "webhook_display_name":"prod deployments"},"hashtags":"","file_ids":[],
      "pending_post_id":"","reply_count":0,"last_reply_at":0,"participants":null,"metadata":{}}
      """#.utf8))
  #expect(post.overrideUsername == "deploy-notify")
  #expect(post.overrideIconURL == "https://example.org/icon.png")
  let server = try MattermostServer("https://example.com")
  #expect(server.apiPath(for: post.overrideIconURL!) == nil)
}

@Test func slackAttachmentsDecodeFromRealWebhookPayload() throws {
  let post = try JSONDecoder().decode(
    MattermostPost.self,
    from: Data(
      #"""
      {"id":"xnbnzqfa4jrdfefkfozjbu34ir","create_at":1795514444327,"update_at":1795514444327,
      "edit_at":0,"delete_at":0,"user_id":"81ien11pibyubj8wtxqyh4eg1r",
      "channel_id":"7g3yhn68m7n3ze44j8hmd41dqo","root_id":"","message":"",
      "type":"slack_attachment","props":{"attachments":[{"id":0,"fallback":"","color":"good",
      "pretext":"A new deployment for **Example** has been finished.","author_name":"",
      "author_link":"","author_icon":"","title":"","title_link":"",
      "text":"Subproject: **synthetic-backend** (ID: 8050)","fields":null,"image_url":"",
      "thumb_url":"","footer":"","footer_icon":"","ts":null}],"from_webhook":"true",
      "override_icon_url":"https://example.org/gitlab.png","override_username":"gitlab",
      "webhook_display_name":"gitlab deployments"}}
      """#.utf8))
  let cards = post.messageAttachments
  #expect(cards.count == 1)
  #expect(cards.first?.color == "good")
  #expect(cards.first?.pretext == "A new deployment for **Example** has been finished.")
  #expect(cards.first?.text == "Subproject: **synthetic-backend** (ID: 8050)")
  #expect(cards.first?.fields.isEmpty == true)
  #expect(post.overrideUsername == "gitlab")
  // Cached copies keep attachments after an encode/decode round trip.
  let restored = try JSONDecoder().decode(MattermostPost.self, from: JSONEncoder().encode(post))
  #expect(restored.messageAttachments == cards)
}

@Test func malformedAttachmentsAreSkippedNotFatal() throws {
  let post = try overridePost(
    #"""
    {"attachments":[42,"text",{"title":7,"text":true,"fields":[{"title":"Env","value":3,"short":"true"},5,{"title":"Long","value":"x","short":false}]},{"color":"#abc"},{}]}
    """#)
  let cards = post.messageAttachments
  #expect(cards.count == 1)
  #expect(cards.first?.title == "7")
  #expect(cards.first?.text == "true")
  #expect(cards.first?.fields.map(\.value) == ["3", "x"])
  #expect(cards.first?.fields.map(\.short) == [true, false])
  let notArray = try overridePost(#"{"attachments":{"text":"x"}}"#)
  #expect(notArray.messageAttachments.isEmpty)
}

@Test func trustedIconDomainsNormalizeMatchAndSuggest() throws {
  #expect(
    TrustedIconDomains.parse(
      " Example.COM, *.cdn.example.net\nexample.com localhost 10.0.0.1 a..b ")
      == ["example.com", "cdn.example.net"])
  let domains = ["example.com"]
  for allowed in [
    "https://example.com/a.png", "https://images.example.com/a.png",
    "https://a.b.example.com:443/a.png",
  ] {
    #expect(TrustedIconDomains.matches(URL(string: allowed)!, domains: domains), "\(allowed)")
  }
  for refused in [
    "http://images.example.com/a.png", "https://example.com.evil.test/a.png",
    "https://notexample.com/a.png", "https://images.example.com:8443/a.png",
    "https://user@images.example.com/a.png", "https://images.example.co/a.png",
  ] {
    #expect(!TrustedIconDomains.matches(URL(string: refused)!, domains: domains), "\(refused)")
  }
  #expect(
    TrustedIconDomains.suggestion(forServer: "https://mattermost.example.com") == "example.com")
  #expect(TrustedIconDomains.suggestion(forServer: "https://example.com/chat") == "example.com")
  #expect(TrustedIconDomains.suggestion(forServer: "https://127.0.0.1") == nil)
}

@Test func trustedIconDomainsAddAndRemoveListRows() {
  #expect(TrustedIconDomains.adding(" *.Example.COM ", to: "") == "example.com")
  #expect(TrustedIconDomains.adding("cdn.net", to: "example.com") == "example.com, cdn.net")
  let duplicate = TrustedIconDomains.adding("example.com", to: "example.com, cdn.net")
  #expect(duplicate == "example.com, cdn.net")
  #expect(TrustedIconDomains.adding("10.0.0.1", to: "example.com") == nil)
  #expect(TrustedIconDomains.adding("", to: "example.com") == nil)
  #expect(TrustedIconDomains.removing("example.com", from: "example.com, cdn.net") == "cdn.net")
  #expect(TrustedIconDomains.removing("cdn.net", from: "cdn.net") == "")
}
