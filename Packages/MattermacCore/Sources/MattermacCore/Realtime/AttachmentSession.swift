import Foundation
import ImageIO
import Observation

/// Account-scoped file access. Only thumbnail/preview derivatives enter the reusable cache.
@MainActor @Observable public final class AttachmentSession {
  private let storage: AccountPersistence?
  private let transfer: any AttachmentTransfer
  private var client: MattermostAPIClient?
  private var token: SessionToken?
  private var generation = UUID()
  private var expire: (@MainActor () -> Void)?
  private var activeDownloads = 0
  private var cancellations: [UUID: @Sendable () -> Void] = [:]

  public init(
    storage: AccountPersistence?, transfer: any AttachmentTransfer = URLSessionAttachmentTransfer()
  ) {
    self.storage = storage
    self.transfer = transfer
  }

  func start(
    client: MattermostAPIClient, token: SessionToken, expire: @escaping @MainActor () -> Void
  ) {
    stop()
    self.client = client
    self.token = token
    self.expire = expire
  }

  func stop() {
    for cancel in cancellations.values { cancel() }
    cancellations = [:]
    generation = UUID()
    client = nil
    token = nil
    expire = nil
  }

  public func clipboardImage(_ data: Data) async throws -> URL {
    guard data.count <= 32 * 1_024 * 1_024, let cache = storage?.files else {
      throw AttachmentFailure.tooLarge
    }
    let current = generation
    let url = try await cache.temporaryURL(maximumBytes: 72 * 1_024 * 1_024, extension: "png")
    do {
      try await Task.detached {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: 4_096,
            ] as CFDictionary),
          let destination = CGImageDestinationCreateWithURL(
            url as CFURL,
            "public.png" as CFString, 1, nil)
        else { throw AttachmentFailure.invalidContent }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
          throw AttachmentFailure.invalidContent
        }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
      }.value
      try check(current)
      return url
    } catch {
      await cache.removeTemporary(url)
      throw error
    }
  }

  public func removeClipboardImage(_ url: URL) async { await storage?.files?.removeTemporary(url) }

  public func info(_ id: String) async throws -> FileAttachment {
    guard let client, let token else { throw AuthenticationError.staleSession }
    let current = generation
    do {
      let result = try await client.fileInfo(id: id, token: token)
      try check(current)
      return result
    } catch {
      if current == generation, error as? APIError == .unauthorized { expire?() }
      throw error
    }
  }

  /// Preview uses the server derivative, never the full resolution original.
  public func image(_ info: FileAttachment, preview: Bool = false) async throws -> Data {
    guard info.isImage, let cache = storage?.files else { throw AttachmentFailure.invalidContent }
    let current = generation
    let variant = preview ? "preview" : "thumbnail"
    let key = "\(info.id)-\(variant)"
    if let bytes = try await cache.data(id: key, maximumBytes: 12 * 1_024 * 1_024) {
      try check(current)
      return bytes
    }
    let url = try await fetch(info, variant: variant, maximum: 8 * 1_024 * 1_024)
    do {
      let bytes = try await Task.detached {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
          let image = CGImageSourceCreateThumbnailAtIndex(
            source, 0,
            [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: preview ? 1_600 : 320,
              kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary),
          let output = CFDataCreateMutable(nil, 0),
          let destination = CGImageDestinationCreateWithData(
            output, "public.png" as CFString, 1, nil)
        else { throw AttachmentFailure.invalidContent }
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else {
          throw AttachmentFailure.invalidContent
        }
        return output as Data
      }.value
      try check(current)
      try await cache.put(bytes, id: key)
      await cache.removeTemporary(url)
      try check(current)
      return bytes
    } catch {
      await cache.removeTemporary(url)
      throw error
    }
  }

  public func export(_ info: FileAttachment, to destination: URL) async throws {
    let current = generation
    guard let cache = storage?.files else { throw PersistenceError.closed }
    let url = try await fetch(
      info, variant: nil,
      maximum: min(info.size, Int64(AppOwnedFileCache.maximumBytes)))
    do {
      try check(current)
      try await Task.detached {
        try AttachmentValidation.validate(url, info: info)
        // Quarantine follows user exports and warns before opening downloaded active content.
        let quarantine = [
          "LSQuarantineType": "LSQuarantineTypeOtherDownload",
          "LSQuarantineAgentName": "Mattermac",
        ]
        try (url as NSURL).setResourceValue(quarantine, forKey: .quarantinePropertiesKey)
        if FileManager.default.fileExists(atPath: destination.path) {
          _ = try FileManager.default.replaceItemAt(
            destination, withItemAt: url,
            options: .usingNewMetadataOnly)
        } else {
          try FileManager.default.copyItem(at: url, to: destination)
        }
      }.value
      await cache.removeTemporary(url)
      try check(current)
    } catch {
      await cache.removeTemporary(url)
      throw error
    }
  }

  private func fetch(_ info: FileAttachment, variant: String?, maximum: Int64) async throws -> URL {
    guard let client, let token, let cache = storage?.files else {
      throw AuthenticationError.staleSession
    }
    let current = generation
    // Bound simultaneously live buffers and scratch space; rows can retry when capacity frees.
    while activeDownloads >= 3 {
      try await Task.sleep(for: .milliseconds(50))
      try check(current)
    }
    activeDownloads += 1
    defer { activeDownloads -= 1 }
    let url = try await cache.temporaryURL(maximumBytes: Int(maximum))
    do {
      let request = try client.fileRequest(id: info.id, variant: variant, token: token)
      let transfer = self.transfer
      let task = Task { try await transfer.download(request, to: url, maximumBytes: maximum) }
      let id = UUID()
      cancellations[id] = { task.cancel() }
      defer { cancellations.removeValue(forKey: id) }
      try await withTaskCancellationHandler {
        try await task.value
      } onCancel: {
        task.cancel()
      }
      try check(current)
      return url
    } catch {
      await cache.removeTemporary(url)
      if current == generation, error as? APIError == .unauthorized { expire?() }
      throw error
    }
  }

  public func upload(
    _ source: URL, channelID: String, name: String? = nil,
    progress: @escaping @Sendable (Double) -> Void
  ) async throws -> FileAttachment {
    guard let client, let token, let cache = storage?.files else {
      throw AuthenticationError.staleSession
    }
    let current = generation
    do {
      let maximum = min(
        try await client.maximumFileSize(token: token),
        Int64(AppOwnedFileCache.maximumBytes))
      try check(current)
      let url = try await cache.stage(source, maximumBytes: maximum)
      do {
        try check(current)
        let request = try client.uploadRequest(
          channelID: channelID,
          name: name ?? source.lastPathComponent, token: token)
        let transfer = self.transfer
        let task = Task { try await transfer.upload(request, from: url, progress: progress) }
        let id = UUID()
        cancellations[id] = { task.cancel() }
        defer { cancellations.removeValue(forKey: id) }
        let data = try await withTaskCancellationHandler {
          try await task.value
        } onCancel: {
          task.cancel()
        }
        let result = try JSONDecoder().decode(UploadResult.self, from: data)
        try check(current)
        guard result.files.count == 1, let file = result.files.first,
          !file.id.isEmpty, file.size >= 0, file.size <= maximum
        else {
          throw AttachmentFailure.invalidContent
        }
        await cache.removeTemporary(url)
        return file
      } catch {
        await cache.removeTemporary(url)
        throw error
      }
    } catch {
      if current == generation, error as? APIError == .unauthorized { expire?() }
      throw error
    }
  }

  private func check(_ current: UUID) throws {
    try Task.checkCancellation()
    guard current == generation else { throw AuthenticationError.staleSession }
  }
}

private struct UploadResult: Decodable {
  let files: [FileAttachment]
  enum CodingKeys: String, CodingKey { case files = "file_infos" }
}
