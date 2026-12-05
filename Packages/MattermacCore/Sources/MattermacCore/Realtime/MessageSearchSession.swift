import Foundation
import Observation

/// Search and focused context are bounded, memory-only snapshots; never history imports.
@MainActor @Observable public final class MessageSearchSession {
  public private(set) var results: [MattermostPost] = []
  public private(set) var page = 0
  public private(set) var hasNext = false
  public private(set) var isSearching = false
  public private(set) var isOpening = false
  public private(set) var message: String?
  public private(set) var submittedTerms = ""
  public private(set) var context: [MattermostPost] = []
  public private(set) var focusedPostID: String?
  public private(set) var contextChannelID: String?
  private var isOrSearch = false
  public private(set) var scope = MessageSearchScope.everywhere(teamID: nil)
  private var client: MattermostAPIClient?
  private var credential: SessionCredential?
  private var publish: (@MainActor (MattermostChannel) -> Void)?
  private var expire: (@MainActor () -> Void)?
  private var requestID = UUID()
  private var openingID = UUID()
  private var generation = UUID()
  private var openingChanges: [String: (post: MattermostPost, deleted: Bool)] = [:]

  public init() {}

  func start(
    client: MattermostAPIClient, credential: SessionCredential,
    publish: @escaping @MainActor (MattermostChannel) -> Void,
    expire: @escaping @MainActor () -> Void
  ) {
    stop()
    self.client = client
    self.credential = credential
    self.publish = publish
    self.expire = expire
  }

  public func clearSearch() {
    requestID = UUID()
    openingID = UUID()
    results = []
    submittedTerms = ""
    scope = .everywhere(teamID: nil)
    isOrSearch = false
    page = 0
    hasNext = false
    isSearching = false
    isOpening = false
    openingChanges = [:]
    message = nil
  }

  public func closeContext() {
    openingID = UUID()
    isOpening = false
    openingChanges = [:]
    context = []
    focusedPostID = nil
    contextChannelID = nil
  }

  func stop() {
    generation = UUID()
    clearSearch()
    closeContext()
    client = nil
    credential = nil
    publish = nil
    expire = nil
  }

  public func search(_ terms: String, teamID: String? = nil, isOrSearch: Bool = false) async {
    await search(terms, scope: .everywhere(teamID: teamID), isOrSearch: isOrSearch)
  }

  public func search(_ terms: String, scope: MessageSearchScope, isOrSearch: Bool = false) async {
    clearSearch()
    submittedTerms = terms
    self.isOrSearch = isOrSearch
    self.scope = scope
    await load(page: 0)
  }

  public func nextPage() async {
    guard hasNext, !isSearching else { return }
    await load(page: page + 1)
  }

  public func previousPage() async {
    guard page > 0, !isSearching else { return }
    await load(page: page - 1)
  }

  private func load(page requestedPage: Int) async {
    guard let client, let credential else { return }
    let current = generation
    let request = UUID()
    requestID = request
    isSearching = true
    message = nil
    defer { if requestID == request { isSearching = false } }
    do {
      let response = try await client.searchPosts(
        terms: scope.terms(for: submittedTerms), teamID: scope.teamID, page: requestedPage,
        isOrSearch: isOrSearch, token: credential.token)
      guard current == generation, requestID == request, !Task.isCancelled else { return }
      var ids: Set<String> = []
      let incoming = response.orderedPosts.filter {
        $0.deleteAt == 0 && scope.contains($0) && ids.insert($0.id).inserted
      }
      if requestedPage > page, Set(incoming.map(\.id)) == Set(results.map(\.id)) {
        hasNext = false
        message = "This server returned the same page. Refine your search to find more messages."
        return
      }
      results = incoming
      page = requestedPage
      hasNext = response.order.count >= 50 && page < 1_000
    } catch {
      guard current == generation, requestID == request, !Task.isCancelled else { return }
      handle(error, fallback: "Search failed. Check server search syntax or try again.")
    }
  }

  public func open(_ result: MattermostPost) async -> Bool { await open(postID: result.id) != nil }

  /// Revalidates a post by ID, selects its channel, and focuses it in bounded context.
  @discardableResult public func open(postID: String) async -> MattermostPost? {
    guard !isOpening, let client, let credential else { return nil }
    let current = generation
    let request = UUID()
    openingID = request
    isOpening = true
    openingChanges = [:]
    message = nil
    defer {
      if openingID == request {
        isOpening = false
        openingChanges = [:]
      }
    }
    do {
      let post = try await client.post(id: postID, token: credential.token)
      let channel = try await client.channel(id: post.channelID, token: credential.token)
      let posts = try await client.postsAround(post, token: credential.token)
      guard current == generation, openingID == request, !Task.isCancelled else { return nil }
      var accepted = Dictionary(uniqueKeysWithValues: posts.map { ($0.id, $0) })
      for (id, change) in openingChanges where accepted[id] != nil {
        if change.deleted {
          accepted[id] = nil
        } else if change.post.updateAt >= (accepted[id]?.updateAt ?? 0) {
          accepted[id] = change.post
        }
      }
      publish?(channel)
      context = accepted.values.sorted { ($0.createAt, $0.id) < ($1.createAt, $1.id) }
      focusedPostID = post.id
      contextChannelID = post.channelID
      return post
    } catch {
      guard current == generation, openingID == request, !Task.isCancelled else { return nil }
      handle(error, fallback: "Message is unavailable or could not be opened. Try again.")
      return nil
    }
  }

  /// Apply accepted live edits/deletions without growing the focused history window.
  func observe(_ post: MattermostPost, deleted: Bool) {
    if isOpening {
      guard openingChanges.count < 200 || openingChanges[post.id] != nil else {
        closeContext()
        message = "Conversation changed rapidly. Open the result again."
        return
      }
      let acceptsChange =
        openingChanges[post.id].map {
          !$0.deleted && (deleted || post.updateAt >= $0.post.updateAt)
        } ?? true
      if acceptsChange {
        openingChanges[post.id] = (post, deleted)
      }
    }
    for index in results.indices where results[index].id == post.id {
      if post.updateAt >= results[index].updateAt { results[index] = post }
    }
    results.removeAll { $0.id == post.id && deleted }
    if let index = context.firstIndex(where: { $0.id == post.id }),
      post.updateAt >= context[index].updateAt
    {
      context[index] = post
    }
    context.removeAll { $0.id == post.id && deleted }
  }

  private func handle(_ error: any Error, fallback: String) {
    if error as? APIError == .unauthorized {
      expire?()
    } else if error as? APIError == .forbidden {
      message = "Your server does not permit access to these messages."
    } else {
      message = fallback
    }
  }
}
