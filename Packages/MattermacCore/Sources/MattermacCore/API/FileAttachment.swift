import Foundation
import ImageIO
import UniformTypeIdentifiers

public struct FileAttachment: Codable, Sendable, Equatable, Identifiable {
  public let id: String
  public let name: String
  public let size: Int64
  public let mimeType: String
  public var hasPreviewImage: Bool?

  public var contentType: String {
    mimeType.split(separator: ";", maxSplits: 1).first.map(String.init)?
      .trimmingCharacters(in: .whitespaces).lowercased() ?? "application/octet-stream"
  }
  public var isImage: Bool { contentType.hasPrefix("image/") }
  public var safeName: String {
    let leaf =
      name.replacingOccurrences(of: "\\", with: "/")
      .split(separator: "/").last.map(String.init) ?? "attachment"
    let cleaned = leaf.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) }
    let result = String(String.UnicodeScalarView(cleaned)).prefix(180)
    return result.isEmpty || result == "." || result == ".." ? "attachment" : String(result)
  }

  enum CodingKeys: String, CodingKey {
    case id, name, size
    case mimeType = "mime_type"
    case hasPreviewImage = "has_preview_image"
  }
}

public enum AttachmentFailure: Error, Sendable, Equatable {
  case invalidContent, tooLarge, uploadsDisabled, tooManyFiles
}

extension MattermostAPIClient {
  public func fileInfo(id: String, token: SessionToken) async throws -> FileAttachment {
    let info: FileAttachment = try decode(
      await send(.fileInfo, path: ["files", id, "info"], token: token))
    guard info.id == id, info.size >= 0, !info.name.isEmpty else {
      throw AttachmentFailure.invalidContent
    }
    return info
  }

  public func maximumFileSize(token: SessionToken) async throws -> Int64 {
    let config: [String: String] = try decode(
      await send(
        .fileConfiguration, path: ["config", "client"],
        query: [URLQueryItem(name: "format", value: "old")], token: token))
    guard config["EnableFileAttachments"] != "false" else {
      throw AttachmentFailure.uploadsDisabled
    }
    guard let raw = config["MaxFileSize"], let size = Int64(raw), size > 0 else {
      throw APIError.decodingFailed
    }
    return size
  }

  func fileRequest(id: String, variant: String?, token: SessionToken) throws -> URLRequest {
    var path = ["files", id]
    if let variant { path.append(variant) }
    var request = URLRequest(url: try server.url(path: path))
    request.setValue("Bearer " + token.value, forHTTPHeaderField: "Authorization")
    request.httpShouldHandleCookies = false
    return request
  }

  func uploadRequest(channelID: String, name: String, token: SessionToken) throws -> URLRequest {
    // Raw-body uploads are supported since Mattermost 4.8; supported servers are 11.x.
    var request = URLRequest(
      url: try server.url(
        path: ["files"],
        query: [
          URLQueryItem(name: "channel_id", value: channelID),
          URLQueryItem(name: "filename", value: name),
        ]))
    request.httpMethod = "POST"
    request.httpShouldHandleCookies = false
    request.setValue("Bearer " + token.value, forHTTPHeaderField: "Authorization")
    request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
    return request
  }
}

/// Validate bytes before export/open. Images are decoded only through bounded ImageIO thumbnails.
public enum AttachmentValidation {
  public static func validate(_ url: URL, info: FileAttachment) throws {
    let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard values.isRegularFile == true, Int64(values.fileSize ?? -1) == info.size else {
      throw AttachmentFailure.invalidContent
    }
    let handle = try FileHandle(forReadingFrom: url)
    defer { try? handle.close() }
    let header = try handle.read(upToCount: 4_096) ?? Data()
    let prefix = Array(header.prefix(4))
    let executable = [
      [0xcf, 0xfa, 0xed, 0xfe], [0xce, 0xfa, 0xed, 0xfe],
      [0xfe, 0xed, 0xfa, 0xcf], [0xca, 0xfe, 0xba, 0xbe], [0x7f, 0x45, 0x4c, 0x46],
    ]
    if executable.contains(prefix.map(Int.init)) || header.starts(with: [0x4d, 0x5a])
      || header.starts(with: [0x23, 0x21])
    {
      throw AttachmentFailure.invalidContent
    }
    if info.contentType == "application/pdf", !header.starts(with: Data("%PDF-".utf8)) {
      throw AttachmentFailure.invalidContent
    }
    if info.contentType.hasPrefix("text/"), header.contains(0),
      !header.starts(with: [0xff, 0xfe]), !header.starts(with: [0xfe, 0xff])
    {
      throw AttachmentFailure.invalidContent
    }
    if info.isImage {
      guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
        let type = CGImageSourceGetType(source),
        let expected = UTType(mimeType: info.contentType),
        let actual = UTType(type as String), actual.conforms(to: expected)
      else { throw AttachmentFailure.invalidContent }
    }
  }

  public static func canOpen(_ info: FileAttachment) -> Bool {
    let suffix = (info.safeName as NSString).pathExtension.lowercased()
    guard
      [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "tif", "tiff", "bmp",
        "pdf", "txt", "log", "csv", "md", "mp3", "m4a", "wav", "aiff", "flac",
        "mp4", "m4v", "mov", "webm",
      ].contains(suffix)
    else { return false }
    guard let type = UTType(filenameExtension: (info.safeName as NSString).pathExtension),
      let mime = UTType(mimeType: info.contentType),
      type.conforms(to: mime) || mime.conforms(to: type)
    else { return false }
    // Never hand executable/active content to Launch Services.
    return [UTType.image, .pdf, .plainText, .audio, .movie].contains {
      type.conforms(to: $0)
    }
      && !["svg", "svgz", "html", "htm", "sh", "command"].contains(
        (info.safeName as NSString).pathExtension.lowercased())
  }
}
