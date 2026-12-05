import Foundation
import Testing

@testable import MattermacCore

private let server = URL(string: "https://chat.example.com")!
private let postID = "zzaps4wj8jbd8m1yy9ypydhnew"

@Test func permalinkBuildsTeamPostURL() {
  let url = MessagePermalink.url(server: server, teamName: "dev-team", postID: postID)
  #expect(url?.absoluteString == "https://chat.example.com/dev-team/pl/\(postID)")
  let nested = URL(string: "https://example.com/chat/")!
  #expect(
    MessagePermalink.url(server: nested, teamName: "dev", postID: postID)?.absoluteString
      == "https://example.com/chat/dev/pl/\(postID)")
}

@Test func permalinkRejectsMalformedParts() {
  #expect(MessagePermalink.url(server: server, teamName: "", postID: postID) == nil)
  #expect(MessagePermalink.url(server: server, teamName: "a/b", postID: postID) == nil)
  #expect(MessagePermalink.url(server: server, teamName: "dev", postID: "short") == nil)
}

@Test func permalinkParsesSameServerLinks() {
  let link = URL(string: "https://Chat.Example.com/dev/pl/\(postID)")!
  #expect(MessagePermalink.postID(in: link, server: server) == postID)
  let slash = URL(string: "https://chat.example.com:443/dev/pl/\(postID)/?x=1#y")!
  #expect(MessagePermalink.postID(in: slash, server: server) == postID)
  let nested = URL(string: "https://example.com/chat")!
  let nestedLink = URL(string: "https://example.com/chat/dev/pl/\(postID)")!
  #expect(MessagePermalink.postID(in: nestedLink, server: nested) == postID)
}

@Test func permalinkIgnoresOtherOriginsAndPaths() {
  let urls = [
    "https://evil.example.com/dev/pl/\(postID)",
    "http://chat.example.com/dev/pl/\(postID)",
    "https://chat.example.com:8443/dev/pl/\(postID)",
    "https://user@chat.example.com/dev/pl/\(postID)",
    "https://chat.example.com/dev/channels/town-square",
    "https://chat.example.com/dev/pl/NOTANID",
    "https://chat.example.com/a/dev/pl/\(postID)",
    "https://chat.example.com/dev/pl/\(postID)/extra",
  ]
  for string in urls {
    #expect(MessagePermalink.postID(in: URL(string: string)!, server: server) == nil)
  }
}
