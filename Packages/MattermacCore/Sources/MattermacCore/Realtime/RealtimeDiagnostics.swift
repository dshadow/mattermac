import Foundation
import os

/// Privacy-safe connection diagnostics: phase, error kind, event name, and decoding key paths.
/// Never logs message text, tokens, URLs, or identifiers.
enum RealtimeDiagnostics {
  static let logger = Logger(subsystem: AppIdentity.bundleIdentifier, category: "Realtime")

  static func runFailed(phase: String, error: any Error, lastEvent: String?, uptime: TimeInterval) {
    logger.error(
      """
      Realtime run failed phase=\(phase, privacy: .public) \
      error=\(describe(error), privacy: .public) \
      lastEvent=\(lastEvent ?? "none", privacy: .public) \
      uptime=\(Int(uptime), privacy: .public)s
      """)
  }

  static func decodingFailed(_ context: String, error: any Error) {
    logger.error(
      """
      Decoding failed context=\(context, privacy: .public) \
      detail=\(describe(error), privacy: .public)
      """)
  }

  static func describe(_ error: any Error) -> String {
    switch error {
    case let error as WebSocketFailure: return "WebSocketFailure.\(error)"
    case let error as APIError: return "APIError.\(error)"
    case let error as PersistenceError: return "PersistenceError.\(error)"
    case let error as DecodingError: return describe(error)
    case is CancellationError: return "CancellationError"
    default: return String(reflecting: type(of: error))
    }
  }

  private static func describe(_ error: DecodingError) -> String {
    func path(_ context: DecodingError.Context) -> String {
      context.codingPath.map { key in
        if let index = key.intValue { return "[\(index)]" }
        // Dictionary keys may be server identifiers; keep only schema field names.
        let name = key.stringValue
        let isIdentifier =
          name.count == 26 && name.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
        return isIdentifier ? "<id>" : name
      }.joined(separator: ".")
    }
    switch error {
    case .typeMismatch(let type, let context):
      return "typeMismatch(\(type)) at \(path(context))"
    case .valueNotFound(let type, let context):
      return "valueNotFound(\(type)) at \(path(context))"
    case .keyNotFound(let key, let context):
      return "keyNotFound(\(key.stringValue)) at \(path(context))"
    case .dataCorrupted(let context):
      return "dataCorrupted at \(path(context))"
    @unknown default:
      return "unknown"
    }
  }
}
