import Foundation

struct MessageSearchRequest: Encodable {
  let terms: String
  let page: Int
  let perPage = 50
  let isOrSearch: Bool
  let timeZoneOffset: Int
  let includeDeletedChannels = false

  enum CodingKeys: String, CodingKey {
    case terms, page
    case perPage = "per_page"
    case isOrSearch = "is_or_search"
    case timeZoneOffset = "time_zone_offset"
    case includeDeletedChannels = "include_deleted_channels"
  }
}

extension MattermostAPIClient {
  /// Global search is available in the 11.7.11 server route table. Terms stay in POST bodies.
  public func searchPosts(
    terms: String, teamID: String? = nil, page: Int = 0, isOrSearch: Bool = false,
    timeZoneOffset: Int = TimeZone.current.secondsFromGMT(), token: SessionToken
  ) async throws -> ChannelPosts {
    guard !terms.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
      terms.count <= 4_096, (0...1_000).contains(page)
    else { throw APIError.invalidConfiguration }
    let body = MessageSearchRequest(
      terms: terms, page: page, isOrSearch: isOrSearch, timeZoneOffset: timeZoneOffset)
    let result: ChannelPosts = try decode(
      await send(
        .searchPosts,
        path: teamID.map { ["teams", $0, "posts", "search"] } ?? ["posts", "search"], token: token,
        body: JSONEncoder().encode(body)))
    // SQL search may ignore per_page and return its fixed-size window.
    guard result.posts.count <= 1_000, result.order.count <= 1_000 else {
      throw APIError.decodingFailed
    }
    return result
  }

  public func post(id: String, token: SessionToken) async throws -> MattermostPost {
    let post: MattermostPost = try decode(
      await send(.getPost, path: ["posts", id], token: token))
    guard post.id == id, post.deleteAt == 0 else { throw APIError.decodingFailed }
    return post
  }

  public func channel(id: String, token: SessionToken) async throws -> MattermostChannel {
    let channel: MattermostChannel = try decode(
      await send(.getChannel, path: ["channels", id], token: token))
    guard channel.id == id else { throw APIError.decodingFailed }
    return channel
  }

  public func postsAround(_ post: MattermostPost, token: SessionToken) async throws
    -> [MattermostPost]
  {
    var values = [post.id: post]
    for direction in ["before", "after"] {
      let page: ChannelPosts = try decode(
        await send(
          .channelPosts, path: ["channels", post.channelID, "posts"],
          query: [
            URLQueryItem(name: direction, value: post.id),
            URLQueryItem(name: "per_page", value: "25"),
            // Otherwise the page also carries every reply of each thread it touches.
            URLQueryItem(name: "skipFetchThreads", value: "true"),
          ], token: token))
      guard page.posts.count <= 50,
        page.posts.values.allSatisfy({ $0.channelID == post.channelID })
      else { throw APIError.decodingFailed }
      for value in page.posts.values where value.deleteAt == 0 { values[value.id] = value }
    }
    return values.values.sorted { ($0.createAt, $0.id) < ($1.createAt, $1.id) }
  }
}
