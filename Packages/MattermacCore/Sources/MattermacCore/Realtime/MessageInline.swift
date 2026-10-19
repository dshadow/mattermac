import Foundation

public enum MessageInline {
  public static let emoji: [String: String] = {
    guard let url = Bundle.module.url(forResource: "emoji", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      var values = try? JSONDecoder().decode([String: String].self, from: data)
    else { return [:] }
    // Mattermost aliases in addition to the bundled gemoji names.
    values["thumbsup"] = "👍"
    values["thumbsdown"] = "👎"
    values["simple_smile"] = "🙂"
    for (index, scalar) in (0x1F3FB...0x1F3FF).enumerated() {
      values["skin-tone-\(index + 2)"] = UnicodeScalar(scalar).map(String.init)
    }
    return values
  }()

  private static let aliasExpression = try? NSRegularExpression(
    pattern: #":[a-zA-Z0-9_+\-]{1,64}:"#)
  private static let referenceExpression = try? NSRegularExpression(
    pattern: #"(?<![\w@/#])(?:@[\w.-]+|~[a-z0-9][a-z0-9_-]*)"#)
  private static let detector = try? NSDataDetector(
    types: NSTextCheckingResult.CheckingType.link.rawValue)

  /// No image loading, HTML execution, or custom URL schemes. Call off the rendering path.
  public static func parse(_ source: String) -> AttributedString {
    guard source.utf8.count <= 131_072 else { return AttributedString(source) }
    var result =
      (try? AttributedString(
        markdown: source,
        options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
      ?? AttributedString(source)
    for run in result.runs {
      if let link = run.link, !MessagePresentation.allowsLink(link) {
        result[run.range].link = nil
      }
    }
    let plain = String(result.characters)
    if let detector {
      for match in detector.matches(
        in: plain, range: NSRange(plain.startIndex..., in: plain))
      {
        if let url = match.url, MessagePresentation.allowsLink(url),
          let range = Range(match.range, in: plain), let target = Range(range, in: result),
          isProse(result[target])
        {
          result[target].link = url
        }
      }
    }
    // Replace from the end so earlier indices stay valid. Code and URL labels stay literal.
    for match in matches(aliasExpression, plain).reversed() {
      guard let range = Range(match.range, in: plain),
        let target = Range(range, in: result), isProse(result[target]),
        let replacement = emoji[String(plain[range].dropFirst().dropLast())]
      else { continue }
      var value = AttributedString(replacement)
      value.mergeAttributes(result[target].runs.first?.attributes ?? AttributeContainer())
      result.replaceSubrange(target, with: value)
    }
    let expanded = String(result.characters)
    for match in matches(referenceExpression, expanded) {
      guard let range = Range(match.range, in: expanded), let target = Range(range, in: result),
        isProse(result[target])
      else { continue }
      // Preserve surrounding emphasis while making references stand out.
      for run in result[target].runs {
        var intent = run.inlinePresentationIntent ?? []
        intent.insert(.stronglyEmphasized)
        let lower = max(run.range.lowerBound, target.lowerBound)
        let upper = min(run.range.upperBound, target.upperBound)
        result[lower..<upper].inlinePresentationIntent = intent
      }
    }
    return result
  }

  public static func customEmojiNames(in text: AttributedString) -> [String] {
    guard text.characters.count <= 131_072 else { return [] }
    let plain = String(text.characters)
    return Array(
      Set(
        matches(aliasExpression, plain).compactMap { match in
          guard let range = Range(match.range, in: plain), let target = Range(range, in: text),
            isProse(text[target])
          else { return nil }
          let name = String(plain[range].dropFirst().dropLast())
          return emoji[name] == nil ? name : nil
        })
    ).sorted()
  }

  private static func isProse(_ text: AttributedSubstring) -> Bool {
    text.runs.allSatisfy { $0.link == nil && $0.inlinePresentationIntent?.contains(.code) != true }
  }

  private static func matches(_ expression: NSRegularExpression?, _ text: String)
    -> [NSTextCheckingResult]
  {
    expression?.matches(in: text, range: NSRange(text.startIndex..., in: text)) ?? []
  }
}
