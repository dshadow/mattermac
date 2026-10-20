import CryptoKit
import Foundation

/// App-owned attachment/thumbnail bytes only. User exports never enter this directory.
/// Actor serializes atomic installs, access timestamps, eviction and final logout teardown.
public actor AppOwnedFileCache {
  public static let maximumBytes = 128 * 1_024 * 1_024
  private let directory: URL
  private var protected: Set<String> = []
  private var closed = false
  private var reservations: [URL: Int] = [:]
  init(directory: URL) { self.directory = directory }

  public func protect(_ id: String) throws {
    guard !closed else { throw PersistenceError.closed }
    protected.insert(id)
  }
  public func unprotect(_ id: String) { protected.remove(id) }

  public func put(_ data: Data, id: String) throws {
    guard !closed else { throw PersistenceError.closed }
    guard data.count <= Self.maximumBytes else { throw AttachmentFailure.tooLarge }
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try enforceQuota(reserving: data.count)
    let url = file(id)
    try data.write(to: url, options: .atomic)
    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    try enforceQuota()
  }

  /// Scratch files share account cleanup, private permissions and the same disk quota.
  public func temporaryURL(maximumBytes: Int = 0, extension suffix: String? = nil) throws -> URL {
    guard !closed else { throw PersistenceError.closed }
    try FileManager.default.createDirectory(
      at: directory, withIntermediateDirectories: true,
      attributes: [.posixPermissions: 0o700])
    try enforceQuota(reserving: maximumBytes)
    var url = directory.appendingPathComponent("transfer-" + UUID().uuidString)
    if let suffix { url.appendPathExtension(suffix) }
    reservations[url] = maximumBytes
    return url
  }

  public func stage(_ source: URL, maximumBytes: Int64) throws -> URL {
    guard !closed else { throw PersistenceError.closed }
    let values = try source.resourceValues(forKeys: [
      .isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey,
    ])
    guard values.isRegularFile == true, values.isSymbolicLink != true else {
      throw AttachmentFailure.invalidContent
    }
    let size = Int64(values.fileSize ?? -1)
    guard size >= 0, size <= maximumBytes, size <= Self.maximumBytes else {
      throw AttachmentFailure.tooLarge
    }
    let destination = try temporaryURL(maximumBytes: Int(size))
    do {
      try FileManager.default.copyItem(at: source, to: destination)
      try FileManager.default.setAttributes(
        [.posixPermissions: 0o600], ofItemAtPath: destination.path)
      let copied = try destination.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? -1
      guard copied == size else { throw AttachmentFailure.invalidContent }
      return destination
    } catch {
      removeTemporary(destination)
      throw error
    }
  }

  public func removeTemporary(_ url: URL) {
    guard
      url.deletingLastPathComponent().standardizedFileURL.path
        == directory.standardizedFileURL.path,
      url.lastPathComponent.hasPrefix("transfer-")
    else { return }
    try? FileManager.default.removeItem(at: url)
    reservations.removeValue(forKey: url)
  }

  private func enforceQuota(reserving bytes: Int = 0) throws {
    let entries = try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.fileSizeKey, .contentModificationDateKey]
    )
    .map { url in
      let values = try url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
      return (url, values.fileSize ?? 0, values.contentModificationDate ?? .distantPast)
    }.sorted { $0.2 < $1.2 }
    var total = entries.reduce(bytes + reservations.values.reduce(0, +)) {
      $0 + (reservations[$1.0] == nil ? $1.1 : 0)
    }
    let protectedNames = Set(protected.map { file($0).lastPathComponent })
    for (url, size, _) in entries where total > Self.maximumBytes {
      guard !protectedNames.contains(url.lastPathComponent),
        reservations[url] == nil
      else { continue }
      try FileManager.default.removeItem(at: url)
      total -= size
    }
    guard total <= Self.maximumBytes else { throw AttachmentFailure.tooLarge }
  }

  public func data(id: String, maximumBytes: Int = 32 * 1_024 * 1_024) throws -> Data? {
    guard !closed else { throw PersistenceError.closed }
    let url = file(id)
    guard FileManager.default.fileExists(atPath: url.path) else { return nil }
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard (attributes[.size] as? NSNumber)?.intValue ?? Int.max <= max(0, maximumBytes) else {
      throw PersistenceError.invalidData
    }
    let data = try Data(contentsOf: url)
    try FileManager.default.setAttributes([.modificationDate: Date()], ofItemAtPath: url.path)
    return data
  }

  public func evict(retentionDays: Int, now: Date = Date()) throws {
    guard !closed else { throw PersistenceError.closed }
    guard FileManager.default.fileExists(atPath: directory.path) else { return }
    let cutoff = now.addingTimeInterval(-Double(max(1, min(retentionDays, 365))) * 86_400)
    let protectedNames = Set(protected.map { file($0).lastPathComponent })
    for url in try FileManager.default.contentsOfDirectory(
      at: directory,
      includingPropertiesForKeys: [.contentModificationDateKey])
    {
      let modified =
        try url.resourceValues(forKeys: [.contentModificationDateKey])
        .contentModificationDate ?? .distantPast
      if !protectedNames.contains(url.lastPathComponent), reservations[url] == nil,
        url.lastPathComponent.hasPrefix("transfer-")
          || modified < cutoff
      {
        try FileManager.default.removeItem(at: url)
      }
    }
    try enforceQuota()
  }

  public func close() throws {
    closed = true
    protected = []
    reservations = [:]
    if FileManager.default.fileExists(atPath: directory.path) {
      try FileManager.default.removeItem(at: directory)
    }
  }

  private func file(_ id: String) -> URL {
    let hash = SHA256.hash(data: Data(id.utf8)).map { String(format: "%02x", $0) }.joined()
    return directory.appendingPathComponent(hash)
  }
}
