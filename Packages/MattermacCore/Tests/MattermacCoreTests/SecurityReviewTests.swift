import Foundation
import Testing

@testable import MattermacCore

/// Phase 19 acceptance locks: credentials stay out of logs, preferences and cache payloads.
@Test func sessionSecretsStayRedactedAndKeychainPayloadOmitsPasswords() throws {
  let token = try SessionToken("phase19-session-token")
  let credentials = try LoginCredentials(
    loginID: "reviewer@example.com", password: "phase19-password", mfaCode: "123456")
  let credential = SessionCredential(
    server: try MattermostServer("https://chat.example.com"), userID: "user-review",
    token: token)

  for value in [
    String(describing: token), String(reflecting: token), String(describing: credentials),
    String(reflecting: credentials), String(describing: credential),
    String(reflecting: credential),
  ] {
    #expect(!value.contains("phase19-session-token"))
    #expect(!value.contains("phase19-password"))
    #expect(!value.contains("123456"))
    #expect(value.contains("<redacted>"))
  }
  #expect(Mirror(reflecting: token).children.isEmpty)
  #expect(Mirror(reflecting: credentials).children.isEmpty)
  #expect(Mirror(reflecting: credential).children.isEmpty)

  let encoded = try JSONEncoder().encode(credential)
  let object = try #require(
    JSONSerialization.jsonObject(with: encoded) as? [String: String])
  #expect(Set(object.keys) == ["serverAddress", "userID", "secret"])
  #expect(object["secret"] == "phase19-session-token")
  #expect(object.values.allSatisfy { !$0.contains("phase19-password") })
  #expect(object.values.allSatisfy { !$0.contains("123456") })
}

@Test @MainActor func preferencesAndRecoveryCopyNeverCarryCredentialsOrServerBodies() async {
  let suiteName = "SecurityReview-\(UUID().uuidString)"
  let suite = UserDefaults(suiteName: suiteName)!
  defer { suite.removePersistentDomain(forName: suiteName) }
  let root = FileManager.default.temporaryDirectory
    .appendingPathComponent(suiteName, isDirectory: true)
  defer { try? FileManager.default.removeItem(at: root) }
  let persistence = AccountPersistence(root: root, preferences: suite)
  await persistence.updateRetention(days: 45, activeChannelID: nil)
  #expect(suite.integer(forKey: "cacheRetentionDays") == 45)
  #expect(suite.object(forKey: "sessionToken") == nil)
  #expect(suite.object(forKey: "password") == nil)

  let secretBody = "token=leaked-secret password=leaked"
  #expect(!APIError.unauthorized.recoveryMessage.contains("token"))
  #expect(!APIError.forbidden.recoveryMessage.contains(secretBody))
  #expect(!APIError.http(status: 500, retryAfter: nil).recoveryMessage.contains(secretBody))
  #expect(
    APIError.network(code: URLError.serverCertificateUntrusted.rawValue).recoveryMessage
      .contains("certificate"))
}

@Test func untrustedURLsAndServersAreRejected() throws {
  let rejected = [
    "javascript:alert(1)", "data:text/html,hi", "file:///etc/passwd",
    "https://user:password@example.com/path", "https:", "mailto:", "ftp://example.com",
  ]
  for address in rejected {
    #expect(!MessagePresentation.allowsLink(URL(string: address)!))
  }
  #expect(MessagePresentation.allowsLink(URL(string: "https://example.com/a")!))
  #expect(MessagePresentation.allowsLink(URL(string: "http://example.com")!))
  #expect(MessagePresentation.allowsLink(URL(string: "mailto:user@example.com")!))

  #expect(throws: APIError.invalidServerURL) {
    try MattermostServer("http://example.com")
  }
  #expect(throws: APIError.invalidServerURL) {
    try MattermostServer("https://user:pass@example.com")
  }
  #expect(throws: APIError.invalidServerURL) {
    try MattermostServer("https://example.com?token=1")
  }
  let loopback = try MattermostServer("http://127.0.0.1:8065", allowInsecureLocalhost: true)
  #expect(loopback.baseURL.scheme == "http")
  #expect(try loopback.webSocketURL().scheme == "ws")
  #expect(try MattermostServer("https://chat.example.com").webSocketURL().scheme == "wss")
}

@Test func downloadsRejectActiveContentAndAccountFilesStayPrivate() async throws {
  let directory = FileManager.default.temporaryDirectory
    .appendingPathComponent("SecurityReview-\(UUID().uuidString)", isDirectory: true)
  defer { try? FileManager.default.removeItem(at: directory) }
  let cache = AppOwnedFileCache(directory: directory)
  let file = try await cache.temporaryURL(maximumBytes: 64)
  try Data("%PDF-1.4".utf8).write(to: file)
  try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)

  let directoryMode =
    try FileManager.default.attributesOfItem(atPath: directory.path)[.posixPermissions]
    as? NSNumber
  let fileMode =
    try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? NSNumber
  #expect(directoryMode?.intValue == 0o700)
  #expect(fileMode?.intValue == 0o600)

  let html = FileAttachment(
    id: "html", name: "note.html", size: 12, mimeType: "text/html", hasPreviewImage: false)
  let script = FileAttachment(
    id: "script", name: "run.sh", size: 12, mimeType: "text/x-shellscript",
    hasPreviewImage: false)
  let pdf = FileAttachment(
    id: "pdf", name: "doc.pdf", size: 8, mimeType: "application/pdf", hasPreviewImage: false)
  #expect(!AttachmentValidation.canOpen(html))
  #expect(!AttachmentValidation.canOpen(script))
  #expect(AttachmentValidation.canOpen(pdf))

  let executable = directory.appendingPathComponent("payload")
  try Data([0xcf, 0xfa, 0xed, 0xfe, 0, 0, 0, 0]).write(to: executable)
  let macho = FileAttachment(
    id: "bin", name: "tool.bin", size: 8, mimeType: "application/octet-stream",
    hasPreviewImage: false)
  #expect(throws: AttachmentFailure.invalidContent) {
    try AttachmentValidation.validate(executable, info: macho)
  }
}
