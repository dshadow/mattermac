import Foundation

/// A visible latest-message window. Session/recovery/arrival changes invalidate pending reads.
public struct ReadReceipt: Hashable, Sendable {
  let runID: UUID
  let channelID: String
  let checkpoint: UUID
  let arrivalRevision: UInt64
}
