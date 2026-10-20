import Foundation

/// Deliberately excludes server messages, response bodies, URLs, and underlying errors.
public enum APIError: Error, Sendable, Equatable {
  case invalidServerURL
  case invalidIdentifier
  case invalidPagination
  case invalidConfiguration
  case invalidCredentials
  case missingSessionToken
  case invalidResponse
  case encodingFailed
  case decodingFailed
  case unauthorized
  case forbidden
  case rateLimited(retryAfter: TimeInterval?)
  case http(status: Int, retryAfter: TimeInterval?)
  case timedOut
  case offline
  case network(code: Int)
  case transportFailed
}

extension APIError {
  /// Fixed local copy only. Never interpolate a server body or an underlying NSError.
  public var recoveryMessage: String {
    switch self {
    case .unauthorized: "Your session expired. Sign in again to continue."
    case .forbidden: "Access is no longer available. Channel permissions will be refreshed."
    case .rateLimited: "The server is limiting requests. Wait before trying again."
    case .http(let status, _) where status >= 500:
      "The server is temporarily unavailable. Try again later."
    case .offline: "No network connection. Try again when connected."
    case .timedOut: "The server did not respond in time. Try again when connected."
    case .network(let code) where Self.isCertificateFailure(code):
      "A secure connection could not be verified. Check the server certificate and Mac clock."
    case .network(let code)
    where [URLError.cannotFindHost.rawValue, URLError.dnsLookupFailed.rawValue]
      .contains(code):
      "The server name could not be resolved. Check the address, network, or DNS settings."
    case .invalidResponse, .decodingFailed:
      "The server returned an unreadable response. Reconnect or contact your administrator."
    default: "Could not connect to the server. Check your connection and try again."
    }
  }

  static func isCertificateFailure(_ code: Int) -> Bool {
    [
      URLError.secureConnectionFailed, .serverCertificateHasBadDate,
      .serverCertificateUntrusted, .serverCertificateHasUnknownRoot,
      .serverCertificateNotYetValid, .clientCertificateRejected, .clientCertificateRequired,
    ].contains { $0.rawValue == code }
  }

  var retryMinimum: TimeInterval? {
    switch self {
    case .rateLimited(let delay), .http(_, let delay):
      guard let delay, delay.isFinite, delay >= 0 else { return nil }
      return delay
    default: return nil
    }
  }
}
