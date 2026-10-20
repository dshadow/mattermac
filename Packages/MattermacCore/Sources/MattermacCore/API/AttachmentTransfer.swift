import Foundation

public protocol AttachmentTransfer: Sendable {
  func download(_ request: URLRequest, to url: URL, maximumBytes: Int64) async throws
  func upload(
    _ request: URLRequest, from url: URL,
    progress: @escaping @Sendable (Double) -> Void
  ) async throws -> Data
}

/// No shared cookies, credentials, disk URL cache, redirects or automatic mutation retries.
public final class URLSessionAttachmentTransfer: AttachmentTransfer {
  public init() {}

  private func session() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.urlCache = nil
    config.httpCookieStorage = nil
    config.urlCredentialStorage = nil
    config.httpShouldSetCookies = false
    config.timeoutIntervalForResource = 600
    return URLSession(configuration: config, delegate: TransferDelegate(), delegateQueue: nil)
  }

  public func download(_ request: URLRequest, to url: URL, maximumBytes: Int64) async throws {
    let session = session()
    defer { session.invalidateAndCancel() }
    let (bytes, response) = try await session.bytes(for: request)
    try Self.check(response)
    guard response.expectedContentLength <= maximumBytes else { throw AttachmentFailure.tooLarge }
    guard
      FileManager.default.createFile(
        atPath: url.path, contents: nil,
        attributes: [.posixPermissions: 0o600])
    else { throw AttachmentFailure.invalidContent }
    let handle = try FileHandle(forWritingTo: url)
    var succeeded = false
    defer {
      try? handle.close()
      if !succeeded { try? FileManager.default.removeItem(at: url) }
    }
    var buffer = Data()
    buffer.reserveCapacity(65_536)
    var count: Int64 = 0
    for try await byte in bytes {
      count += 1
      guard count <= maximumBytes else { throw AttachmentFailure.tooLarge }
      buffer.append(byte)
      if buffer.count == 65_536 {
        try Task.checkCancellation()
        try handle.write(contentsOf: buffer)
        buffer.removeAll(keepingCapacity: true)
      }
    }
    try Task.checkCancellation()
    try handle.write(contentsOf: buffer)
    succeeded = true
  }

  public func upload(
    _ request: URLRequest, from url: URL,
    progress: @escaping @Sendable (Double) -> Void
  ) async throws -> Data {
    let session = session()
    defer { session.invalidateAndCancel() }
    let (data, response) = try await session.upload(
      for: request, fromFile: url,
      delegate: TransferDelegate(progress: progress))
    try Task.checkCancellation()
    try Self.check(response)
    guard data.count <= 1_048_576 else { throw AttachmentFailure.invalidContent }
    return data
  }

  private static func check(_ response: URLResponse) throws {
    guard let response = response as? HTTPURLResponse else { throw APIError.invalidResponse }
    switch response.statusCode {
    case 200...299: return
    case 401: throw APIError.unauthorized
    case 403: throw APIError.forbidden
    case 413: throw AttachmentFailure.tooLarge
    default: throw APIError.http(status: response.statusCode, retryAfter: nil)
    }
  }
}

private final class TransferDelegate: NSObject, URLSessionTaskDelegate {
  let progress: @Sendable (Double) -> Void
  init(progress: @escaping @Sendable (Double) -> Void = { _ in }) { self.progress = progress }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) { completionHandler(nil) }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
    totalBytesSent: Int64, totalBytesExpectedToSend: Int64
  ) {
    if totalBytesExpectedToSend > 0 {
      progress(min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
  }
}
