import Foundation

/// One emoji picker group, using the primary gemoji alias for each glyph in Unicode order.
public struct EmojiCategory: Decodable, Equatable, Sendable {
  public let name: String
  public let emoji: [String]
}

public enum MessageInline {
  /// Standard emoji groups in Mattermost picker order.
  public static let emojiCategories: [EmojiCategory] = {
    guard let url = Bundle.module.url(forResource: "emoji-categories", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      let values = try? JSONDecoder().decode([EmojiCategory].self, from: data)
    else { return [] }
    return values
  }()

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

  // Mattermost skin-tone suffixes; longer suffixes first so "medium_light" wins over "light".
  private static let skinTones: [(suffix: String, modifier: Unicode.Scalar)] = [
    ("_medium_light_skin_tone", "\u{1F3FC}"),
    ("_medium_dark_skin_tone", "\u{1F3FE}"),
    ("_light_skin_tone", "\u{1F3FB}"),
    ("_medium_skin_tone", "\u{1F3FD}"),
    ("_dark_skin_tone", "\u{1F3FF}"),
  ]

  /// Resolves a Mattermost emoji name, including skin-tone variants such as
  /// `ok_hand_light_skin_tone`, to its Unicode glyph.
  public static func glyph(named name: String) -> String? {
    if let value = emoji[name] { return value }
    guard let tone = skinTones.first(where: { name.hasSuffix($0.suffix) }),
      let base = emoji[String(name.dropLast(tone.suffix.count))]
    else { return nil }
    var scalars = Array(base.unicodeScalars)
    guard let index = scalars.firstIndex(where: \.properties.isEmojiModifierBase) else {
      return nil
    }
    // The modifier replaces any presentation selector that follows the base.
    if index + 1 < scalars.count, scalars[index + 1] == "\u{FE0F}" {
      scalars.remove(at: index + 1)
    }
    scalars.insert(tone.modifier, at: index + 1)
    var result = ""
    result.unicodeScalars.append(contentsOf: scalars)
    return result
  }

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
        let replacement = glyph(named: String(plain[range].dropFirst().dropLast()))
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
