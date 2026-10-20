import Foundation

extension MattermostAPIClient {
  /// Bound both concurrent requests and the combined snapshot for a visible page.
  func recoverReactions(_ page: ChannelPosts, token: SessionToken) async throws
    -> [MattermostReaction]
  {
    let ids = page.posts.values.filter { $0.deleteAt == 0 && $0.hasReactions == true }.map(\.id)
    return try await withThrowingTaskGroup(of: [MattermostReaction].self) { group in
      var iterator = ids.makeIterator()
      for _ in 0..<min(4, ids.count) {
        if let id = iterator.next() {
          group.addTask { try await self.postReactions(postID: id, token: token) }
        }
      }
      var reactions: [MattermostReaction] = []
      while let batch = try await group.next() {
        reactions.append(contentsOf: batch)
        guard reactions.count <= 2_000 else { throw WebSocketFailure.capacityExceeded }
        if let id = iterator.next() {
          group.addTask { try await self.postReactions(postID: id, token: token) }
        }
      }
      return reactions
    }
  }
}
