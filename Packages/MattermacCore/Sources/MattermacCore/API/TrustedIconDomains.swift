import Foundation

/// User-approved domains whose integration icons may load from outside the Mattermost server.
/// Matching is exact-or-subdomain, HTTPS on the default port only. No credentials are ever sent.
public enum TrustedIconDomains {
  /// Lowercased domain with at least two labels, or nil for wildcards, IPs and invalid input.
  public static func normalize(_ raw: String) -> String? {
    var value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    if value.hasPrefix("*.") { value.removeFirst(2) }
    while value.hasPrefix(".") { value.removeFirst() }
    while value.hasSuffix(".") { value.removeLast() }
    let labels = value.split(separator: ".", omittingEmptySubsequences: false)
    guard value.utf8.count <= 253, labels.count >= 2,
      labels.allSatisfy({ label in
        (1...63).contains(label.count) && !label.hasPrefix("-") && !label.hasSuffix("-")
          && label.utf8.allSatisfy {
            (97...122).contains($0) || (48...57).contains($0) || $0 == 45
          }
      }),
      // A numeric final label means an IP address, not a domain.
      labels.last.map({ !$0.utf8.allSatisfy { (48...57).contains($0) } }) == true
    else { return nil }
    return value
  }

  /// Splits user input on commas, spaces and newlines; keeps valid, unique domains in order.
  public static func parse(_ text: String) -> [String] {
    var seen: Set<String> = []
    return text.split(whereSeparator: { $0 == "," || $0.isWhitespace })
      .compactMap { normalize(String($0)) }
      .filter { seen.insert($0).inserted }
  }

  /// Stored list text with `raw` appended, or nil when `raw` is not a valid domain.
  /// An already listed domain leaves the list unchanged.
  public static func adding(_ raw: String, to text: String) -> String? {
    guard let domain = normalize(raw) else { return nil }
    return parse(text + "," + domain).joined(separator: ", ")
  }

  /// Stored list text without `domain`.
  public static func removing(_ domain: String, from text: String) -> String {
    parse(text).filter { $0 != domain }.joined(separator: ", ")
  }

  public static func matches(_ url: URL, domains: [String]) -> Bool {
    guard url.scheme?.lowercased() == "https", url.user == nil, url.password == nil,
      url.port == nil || url.port == 443,
      let host = url.host?.lowercased(), normalize(host) == host
    else { return false }
    return domains.contains { host == $0 || host.hasSuffix("." + $0) }
  }

  /// The server's parent domain (`mattermost.example.com` → `example.com`) as a suggestion only.
  /// The user must confirm it, because a public suffix such as `co.uk` cannot be detected here.
  public static func suggestion(forServer address: String) -> String? {
    guard let host = URL(string: address)?.host.flatMap(normalize) else { return nil }
    let labels = host.split(separator: ".")
    guard labels.count >= 3 else { return host }
    return labels.dropFirst().joined(separator: ".")
  }
}

extension TrustedIconDomains {
  /// Fetches an icon from a trusted external host: no token, cookies, cache or redirects.
  public static func fetch(_ url: URL, transport: any HTTPTransport) async throws -> Data {
    var request = URLRequest(
      url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
    request.httpMethod = "GET"
    request.httpShouldHandleCookies = false
    request.setValue("image/png,image/gif,image/jpeg,image/webp", forHTTPHeaderField: "Accept")
    let response = try await transport.send(request)
    guard response.response.statusCode == 200, response.data.count <= 262_144,
      ["image/png", "image/gif", "image/jpeg", "image/webp"].contains(
        response.response.mimeType?.lowercased() ?? "")
    else { throw APIError.invalidResponse }
    return response.data
  }
}
