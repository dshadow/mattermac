import CoreGraphics
import Foundation
import ImageIO
import Testing

@testable import MattermacCore

private func attachmentDirectory() throws -> URL {
  var root = URL(fileURLWithPath: #filePath)
  for _ in 0..<5 { root.deleteLastPathComponent() }
  let url = root.appendingPathComponent("tmp/attachment-tests/" + UUID().uuidString)
  try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  return url
}

func syntheticAttachmentPNG() throws -> Data {
  let context = try #require(
    CGContext(
      data: nil, width: 2_000, height: 1_000,
      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
  context.setFillColor(CGColor(red: 0.1, green: 0.7, blue: 0.6, alpha: 1))
  context.fill(CGRect(x: 0, y: 0, width: 2_000, height: 1_000))
  let output = CFDataCreateMutable(nil, 0)!
  let destination = try #require(
    CGImageDestinationCreateWithData(output, "public.png" as CFString, 1, nil))
  CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
  try #require(CGImageDestinationFinalize(destination))
  return output as Data
}

private actor AttachmentHTTP: HTTPTransport {
  let limit: Int
  private(set) var requests: [URLRequest] = []
  init(limit: Int = 1_000_000) { self.limit = limit }
  func send(_ request: URLRequest) async throws -> HTTPResponse {
    requests.append(request)
    let body: Data
    var status = 200
    if request.url!.path.hasSuffix("/client") {
      body = Data(
        "{\"MaxFileSize\":\"\(limit)\",\"MaxPostSize\":\"16383\",\"EnableFileAttachments\":\"true\"}"
          .utf8)
    } else if request.httpMethod == "POST" {
      status = 403
      body = Data()
    } else if request.url!.path.hasSuffix("/info") {
      body = try JSONEncoder().encode(
        FileAttachment(
          id: "file", name: "fixture.png", size: 3,
          mimeType: "image/png"))
    } else {
      body = Data(#"{"order":[],"posts":{}}"#.utf8)
    }
    return HTTPResponse(
      data: body,
      response: HTTPURLResponse(
        url: request.url!, statusCode: status,
        httpVersion: nil, headerFields: nil)!)
  }
}

private actor AttachmentWire: AttachmentTransfer {
  let bytes: Data
  let pause: Bool
  private(set) var downloads: [URLRequest] = []
  private(set) var uploads: [URLRequest] = []
  init(bytes: Data, pause: Bool = false) {
    self.bytes = bytes
    self.pause = pause
  }
  func download(_ request: URLRequest, to url: URL, maximumBytes: Int64) async throws {
    downloads.append(request)
    if pause { try await Task.sleep(for: .seconds(60)) }
    guard bytes.count <= maximumBytes else { throw AttachmentFailure.tooLarge }
    try bytes.write(to: url)
  }
  func upload(
    _ request: URLRequest, from url: URL,
    progress: @escaping @Sendable (Double) -> Void
  ) async throws -> Data {
    uploads.append(request)
    progress(0.5)
    if pause { try await Task.sleep(for: .seconds(60)) }
    progress(1)
    return Data(
      #"{"file_infos":[{"id":"file","name":"fixture.txt","size":3,"mime_type":"text/plain"}]}"#.utf8
    )
  }
}

@MainActor private func attachmentStorage(_ root: URL) async throws -> (
  AccountPersistence, SessionCredential
) {
  let server = try MattermostServer("https://example.com/subpath")
  let credential = SessionCredential(
    server: server, userID: "me", token: try SessionToken("synthetic"))
  let storage = AccountPersistence(root: root)
  try await storage.reconcile(
    for: SessionAccount(serverAddress: credential.serverAddress, userID: "me"))
  return (storage, credential)
}

@Test @MainActor func attachmentDerivativesAreDownsampledCachedAndNeverFetchOriginal() async throws
{
  let root = try attachmentDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let (storage, credential) = try await attachmentStorage(root)
  let wire = AttachmentWire(bytes: try syntheticAttachmentPNG())
  let http = AttachmentHTTP()
  let session = AttachmentSession(storage: storage, transfer: wire)
  let client = try MattermostAPIClient(
    server: MattermostServer(credential.serverAddress), transport: http)
  session.start(client: client, token: try credential.token, expire: {})
  let info = try await session.info("file")
  let first = try await session.image(info)
  #expect(try await session.image(info) == first)
  let preview = try await session.image(info, preview: true)
  for (data, maximum) in [(first, 320), (preview, 1_600)] {
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let properties = try #require(
      CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    #expect((properties[kCGImagePropertyPixelWidth] as? Int ?? Int.max) <= maximum)
  }
  let requests = await wire.downloads
  #expect(
    requests.map { $0.url!.path } == [
      "/subpath/api/v4/files/file/thumbnail", "/subpath/api/v4/files/file/preview",
    ])
  #expect(
    requests.allSatisfy { $0.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic" })
  session.stop()
}

@Test @MainActor func attachmentUploadHonorsServerLimitAndStopCancelsTransfer() async throws {
  let root = try attachmentDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let source = root.appendingPathComponent("fixture.txt")
  try Data("abc".utf8).write(to: source)
  let (storage, credential) = try await attachmentStorage(root)
  let wire = AttachmentWire(bytes: Data(), pause: true)
  let session = AttachmentSession(storage: storage, transfer: wire)
  session.start(
    client: try MattermostAPIClient(
      server: MattermostServer(credential.serverAddress),
      transport: AttachmentHTTP(limit: 2)), token: try credential.token, expire: {})
  await #expect(throws: AttachmentFailure.tooLarge) {
    try await session.upload(source, channelID: "channel", progress: { _ in })
  }
  #expect(await wire.uploads.isEmpty)
  session.start(
    client: try MattermostAPIClient(
      server: MattermostServer(credential.serverAddress),
      transport: AttachmentHTTP()), token: try credential.token, expire: {})
  let task = Task { try await session.upload(source, channelID: "channel", progress: { _ in }) }
  for _ in 0..<1_000 {
    if await !wire.uploads.isEmpty { break }
    try await Task.sleep(for: .milliseconds(1))
  }
  try #require(await wire.uploads.count == 1)
  session.stop()
  await #expect(throws: (any Error).self) { try await task.value }
  let request = try #require(await wire.uploads.first)
  #expect(request.httpMethod == "POST")
  #expect(request.url!.path == "/subpath/api/v4/files")
  let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)!.queryItems!
  #expect(query.contains(URLQueryItem(name: "filename", value: "fixture.txt")))
}

@Test @MainActor func uploadedFileIDsSurviveDraftRestoreAndFailedAttachmentOnlySend() async throws {
  let root = try attachmentDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let source = root.appendingPathComponent("fixture.txt")
  try Data("abc".utf8).write(to: source)
  let (storage, credential) = try await attachmentStorage(root)
  let http = AttachmentHTTP()
  let client = try MattermostAPIClient(
    server: MattermostServer(credential.serverAddress), transport: http)
  let composer = MessageComposition(storage: storage, transfer: AttachmentWire(bytes: Data()))
  composer.start(client: client, credential: credential, publish: { _, _ in }, expire: {})
  await composer.selectChannel("channel")
  composer.upload([source])
  for _ in 0..<1_000 where composer.uploadProgress != nil {
    try await Task.sleep(for: .milliseconds(1))
  }
  #expect(composer.uploadNotice == nil)
  #expect(composer.fileIDs == ["file"])
  #expect(await composer.flushDraft())
  await composer.selectChannel("other")
  await composer.selectChannel("channel")
  #expect(composer.fileIDs == ["file"])
  await composer.send()
  #expect(composer.pending.first?.fileIDs == ["file"])
  #expect(composer.pending.first?.state == .failed)
  let sent = try #require(await http.requests.first { $0.httpMethod == "POST" })
  let json = try JSONSerialization.jsonObject(with: sent.httpBody!) as! [String: Any]
  #expect(json["file_ids"] as? [String] == ["file"])
  #expect(json["message"] as? String == "")
  composer.stop()
}

@Test func attachmentCacheReservesSpaceRejectsSymlinksAndCloses() async throws {
  let root = try attachmentDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let cache = AppOwnedFileCache(directory: root.appendingPathComponent("cache"))
  let first = try await cache.temporaryURL(maximumBytes: AppOwnedFileCache.maximumBytes)
  await #expect(throws: AttachmentFailure.tooLarge) {
    try await cache.temporaryURL(maximumBytes: 1)
  }
  await cache.removeTemporary(first)
  let second = try await cache.temporaryURL(maximumBytes: 1)
  await cache.removeTemporary(second)
  let source = root.appendingPathComponent("source.txt")
  try Data("abc".utf8).write(to: source)
  let link = root.appendingPathComponent("link.txt")
  try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
  await #expect(throws: AttachmentFailure.invalidContent) {
    try await cache.stage(link, maximumBytes: 100)
  }
  try await cache.close()
  await #expect(throws: PersistenceError.closed) { try await cache.temporaryURL() }
}

@Test func attachmentValidationRejectsSpoofedImagesAndExecutables() throws {
  let root = try attachmentDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let url = root.appendingPathComponent("fixture")
  try Data("MZ!".utf8).write(to: url)
  let image = FileAttachment(id: "file", name: "../../fixture.png", size: 3, mimeType: "image/png")
  #expect(image.safeName == "fixture.png")
  #expect(throws: AttachmentFailure.invalidContent) {
    try AttachmentValidation.validate(url, info: image)
  }
  #expect(
    !AttachmentValidation.canOpen(
      FileAttachment(
        id: "file", name: "fixture.command", size: 3,
        mimeType: "text/plain")))
  #expect(
    !AttachmentValidation.canOpen(
      FileAttachment(
        id: "file", name: "fixture.py", size: 3,
        mimeType: "text/plain")))
  #expect(
    AttachmentValidation.canOpen(
      FileAttachment(
        id: "file", name: "fixture.txt", size: 3,
        mimeType: "text/plain")))
}

@Test @MainActor func attachmentExportValidatesBeforeReplacingAndRetainsUserCopyAfterStop()
  async throws
{
  let root = try attachmentDirectory()
  defer { try? FileManager.default.removeItem(at: root) }
  let (storage, credential) = try await attachmentStorage(root)
  let session = AttachmentSession(
    storage: storage, transfer: AttachmentWire(bytes: Data("abc".utf8)))
  session.start(
    client: try MattermostAPIClient(
      server: MattermostServer(credential.serverAddress),
      transport: AttachmentHTTP()), token: try credential.token, expire: {})
  let destination = root.appendingPathComponent("exported.txt")
  try Data("Keep this".utf8).write(to: destination)
  let invalid = FileAttachment(id: "file", name: "spoof.png", size: 3, mimeType: "image/png")
  await #expect(throws: AttachmentFailure.invalidContent) {
    try await session.export(invalid, to: destination)
  }
  #expect(try String(contentsOf: destination, encoding: .utf8) == "Keep this")
  let valid = FileAttachment(
    id: "file", name: "fixture.txt", size: 3, mimeType: "text/plain; charset=utf-8")
  #expect(AttachmentValidation.canOpen(valid))
  try await session.export(valid, to: destination)
  session.stop()
  try await storage.clear(
    for: SessionAccount(serverAddress: credential.serverAddress, userID: "me"))
  #expect(try String(contentsOf: destination, encoding: .utf8) == "abc")
}
