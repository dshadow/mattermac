import Foundation
import Observation

/// Server-driven slash command suggestions for one composer.
/// Requests are debounced, superseded requests are cancelled and late answers are dropped.
@MainActor @Observable public final class CommandSuggestionSession {
  public struct Context: Equatable, Sendable {
    public let teamID: String
    public let channelID: String
    public let rootID: String

    public init(teamID: String, channelID: String, rootID: String = "") {
      self.teamID = teamID
      self.channelID = channelID
      self.rootID = rootID
    }
  }

  public typealias Fetch = @MainActor (Context, String) async throws -> [CommandSuggestion]

  public private(set) var suggestions: [CommandSuggestion] = []
  /// The composer text the current suggestions answer.
  public private(set) var input = ""
  private let delay: Duration
  private var fetch: Fetch?
  private var task: Task<Void, Never>?
  private var ticket = UUID()
  private var dismissed: String?
  private var cache: [String: [CommandSuggestion]] = [:]
  private var cacheOrder: [String] = []
  private static let cacheCapacity = 32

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
    cache = [:]
    cacheOrder = []
  }

  /// Hides suggestions until the text changes.
  public func dismiss() {
    dismissed = input.isEmpty ? nil : input
    clear()
  }

  public func update(_ text: String, context: Context?) {
    if text != dismissed { dismissed = nil }
    guard let fetch, let context, !context.teamID.isEmpty, !context.channelID.isEmpty,
      SlashCommand.wantsSuggestions(text), dismissed == nil
    else {
      clear()
      return
    }
    task?.cancel()
    let key = Self.key(text, context)
    if let cached = cache[key] {
      ticket = UUID()
      task = nil
      input = text
      suggestions = cached
      return
    }
    let current = UUID()
    ticket = current
    let delay = delay
    task = Task { [weak self] in
      do {
        if delay > .zero { try await Task.sleep(for: delay) }
        let values = try await fetch(context, text)
        guard let self, current == ticket, !Task.isCancelled else { return }
        remember(key, values)
        input = text
        suggestions = values
        task = nil
      } catch {
        // Suggestions are optional; a failure leaves the composer usable without them.
        guard let self, current == ticket, !Task.isCancelled else { return }
        input = text
        suggestions = []
        task = nil
      }
    }
  }

  private func clear() {
    ticket = UUID()
    task?.cancel()
    task = nil
    input = ""
    suggestions = []
  }

  private func remember(_ key: String, _ values: [CommandSuggestion]) {
    if cache[key] == nil {
      if cacheOrder.count >= Self.cacheCapacity { cache[cacheOrder.removeFirst()] = nil }
      cacheOrder.append(key)
    }
    cache[key] = values
  }

  private static func key(_ text: String, _ context: Context) -> String {
    [context.teamID, context.channelID, context.rootID, text].joined(separator: "\u{0}")
  }
}
