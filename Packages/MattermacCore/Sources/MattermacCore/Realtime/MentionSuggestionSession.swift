import Foundation
import Observation

/// `@username` suggestions for one composer, following the caret.
/// Requests are debounced, superseded requests are cancelled and late answers are dropped.
@MainActor @Observable public final class MentionSuggestionSession {
  public typealias Fetch =
    @MainActor (_ term: String, _ channelID: String) async throws
    -> [MentionSuggestion]

  public private(set) var suggestions: [MentionSuggestion] = []
  /// The query and composer text the current suggestions answer.
  public private(set) var query: MentionQuery?
  public private(set) var input = ""
  private let delay: Duration
  private var fetch: Fetch?
  private var task: Task<Void, Never>?
  private var ticket = UUID()
  private var dismissed: (text: String, query: MentionQuery)?
  private var requested: (term: String, channelID: String)?
  private var latest: (text: String, query: MentionQuery)?

  public init(delay: Duration = .milliseconds(150)) {
    self.delay = delay
  }

  func start(fetch: @escaping Fetch) {
    stop()
    self.fetch = fetch
  }

  func stop() {
    clear()
    fetch = nil
    dismissed = nil
  }

  /// Hides suggestions until the caret leaves this mention or its text changes.
  public func dismiss() {
    if let query { dismissed = (input, query) }
    clear()
  }

  public func update(_ text: String, caret: Int, channelID: String?) {
    let found = MentionQuery.find(in: text, caret: caret)
    if let dismissed, dismissed.text != text || dismissed.query != found { self.dismissed = nil }
    guard let fetch, let channelID, !channelID.isEmpty, let found, dismissed == nil else {
      clear()
      return
    }
    latest = (text, found)
    // Same term: keep the shown list and only move it to the new text and range.
    if let requested, requested.term == found.term, requested.channelID == channelID {
      guard task == nil else { return }
      query = latest?.query
      input = latest?.text ?? ""
      return
    }
    task?.cancel()
    let current = UUID()
    ticket = current
    requested = (found.term, channelID)
    let delay = delay
    task = Task { [weak self] in
      let values: [MentionSuggestion]
      do {
        if delay > .zero { try await Task.sleep(for: delay) }
        values = try await fetch(found.term, channelID)
      } catch {
        // Suggestions are optional; a failure leaves the composer usable without them.
        guard !(error is CancellationError) else { return }
        values = []
      }
      guard let self, current == ticket, !Task.isCancelled else { return }
      query = latest?.query
      input = latest?.text ?? ""
      suggestions = values
      task = nil
    }
  }

  private func clear() {
    ticket = UUID()
    task?.cancel()
    task = nil
    requested = nil
    latest = nil
    query = nil
    input = ""
    suggestions = []
  }
}
