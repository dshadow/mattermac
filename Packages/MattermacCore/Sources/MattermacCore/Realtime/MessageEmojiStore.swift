import Foundation
import Observation

public struct MattermostEmoji: Decodable, Equatable, Sendable {
  public let id: String
  public let name: String
}

/// Only displayed emoji are requested. Account-scoped, memory-only, bounded to 256 images
/// and 4 MiB.
@MainActor @Observable public final class MessageEmojiStore {
  public private(set) var images: [String: Data] = [:]
  private var client: MattermostAPIClient?
  private var token: SessionToken?
  private var generation = UUID()
  private var order: [String] = []
  private var missing: [String] = []
  private var pending: Set<String> = []
  private var workers: [UUID: Task<Void, Never>] = [:]

  public init() {}

  public func start(client: MattermostAPIClient, token: SessionToken) {
    stop()
    self.client = client
    self.token = token
  }

  public func stop() {
    for worker in workers.values { worker.cancel() }
    workers = [:]
    generation = UUID()
    client = nil
    token = nil
    images = [:]
    order = []
    missing = []
    pending = []
  }

  public func load(_ names: [String]) async {
    // Shared cache fills outlive individual rows; scrolling one row away must not
    // cancel emoji needed by another visible row. Session stop still cancels all fills.
    guard workers.count < 64, !Task.isCancelled else { return }
    let id = UUID()
    let run = generation
    let worker = Task {
      guard generation == run, !Task.isCancelled else { return }
      await fetch(names)
    }
    workers[id] = worker
    await worker.value
    workers[id] = nil
  }

  private func fetch(_ names: [String]) async {
    guard let client, let token, pending.count < 64 else { return }
    let names = Array(Set(names)).sorted().filter {
      images[$0] == nil && !missing.contains($0) && !pending.contains($0)
    }.prefix(min(16, 64 - pending.count))
    guard !names.isEmpty else { return }
    let run = generation
    pending.formUnion(names)
    defer { if generation == run { pending.subtract(names) } }
    do {
      let values = try await client.emojis(names: Array(names), token: token)
      guard generation == run, !Task.isCancelled else { return }
      for name in names {
        guard let value = values.first(where: { $0.name == name }) else {
          missing.append(name)
          if missing.count > 128 { missing.removeFirst() }
          continue
        }
        let data = try await client.emojiImage(id: value.id, token: token)
        guard generation == run, !Task.isCancelled else { return }
        while images.count >= 256
          || images.values.reduce(0, { $0 + $1.count }) + data.count > 4_194_304
        {
          guard !order.isEmpty else { break }
          images[order.removeFirst()] = nil
        }
        images[name] = data
        order.append(name)
      }
    } catch {
      // Preserve aliases on unavailable/disabled servers. A new session retries negative results.
      guard generation == run, !Task.isCancelled else { return }
      missing.append(contentsOf: names)
      if missing.count > 128 { missing.removeFirst(missing.count - 128) }
    }
  }
}
