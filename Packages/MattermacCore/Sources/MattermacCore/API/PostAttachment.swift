import Foundation

/// A Mattermost message attachment (Slack-compatible) from `props.attachments`.
/// Decoding is lenient and bounded: malformed values become empty, never fail the post.
/// Image fields are intentionally not modelled; remote images are never fetched.
public struct PostAttachment: Codable, Sendable, Equatable {
  public struct Field: Codable, Sendable, Equatable {
    public var title: String
    public var value: String
    public var short: Bool

    public init(title: String, value: String, short: Bool = false) {
      self.title = title
      self.value = value
      self.short = short
    }

    enum CodingKeys: String, CodingKey { case title, value, short }

    public init(from decoder: Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      title = PostAttachment.text(container, .title)
      value = PostAttachment.text(container, .value)
      short =
        (try? container.decodeIfPresent(Bool.self, forKey: .short))
        ?? ((try? container.decodeIfPresent(String.self, forKey: .short)) == "true")
    }
  }

  public var fallback = ""
  public var color = ""
  public var pretext = ""
  public var authorName = ""
  public var authorLink = ""
  public var title = ""
  public var titleLink = ""
  public var text = ""
  public var fields: [Field] = []
  public var footer = ""

  public init(
    pretext: String = "", text: String = "", title: String = "", color: String = "",
    fields: [Field] = []
  ) {
    self.pretext = pretext
    self.text = text
    self.title = title
    self.color = color
    self.fields = fields
  }

  enum CodingKeys: String, CodingKey {
    case fallback, color, pretext, title, text, fields, footer
    case authorName = "author_name"
    case authorLink = "author_link"
    case titleLink = "title_link"
  }

  static let maximumCount = 20
  static let maximumFields = 50
  static let maximumLength = 16_384

  public init(from decoder: Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    fallback = Self.text(container, .fallback)
    color = String(Self.text(container, .color).prefix(32))
    pretext = Self.text(container, .pretext)
    authorName = Self.text(container, .authorName)
    authorLink = Self.text(container, .authorLink)
    title = Self.text(container, .title)
    titleLink = Self.text(container, .titleLink)
    text = Self.text(container, .text)
    footer = Self.text(container, .footer)
    fields = Array(
      ((try? container.decodeIfPresent(Lenient<Field>.self, forKey: .fields))?.values ?? [])
        .prefix(Self.maximumFields))
  }

  /// Strings, numbers and booleans render as text; anything else is treated as absent.
  static func text<Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, _ key: Key)
    -> String
  {
    let value: String
    if let string = try? container.decodeIfPresent(String.self, forKey: key) {
      value = string
    } else if let number = try? container.decodeIfPresent(Double.self, forKey: key) {
      value = number.rounded() == number ? String(Int64(number)) : String(number)
    } else if let flag = try? container.decodeIfPresent(Bool.self, forKey: key) {
      value = String(flag)
    } else {
      value = ""
    }
    return String(value.prefix(maximumLength))
  }

  /// Whether the card has anything to show besides a colour.
  public var hasContent: Bool {
    !(pretext.isEmpty && authorName.isEmpty && title.isEmpty && text.isEmpty
      && fields.isEmpty && footer.isEmpty && fallback.isEmpty)
  }
}

/// Decodes an array, skipping elements that fail instead of failing the whole array.
struct Lenient<Element: Decodable>: Decodable {
  let values: [Element]

  /// Accepts any JSON value so a malformed element is consumed and decoding advances.
  private struct Skip: Decodable {
    init(from decoder: Decoder) throws {}
  }

  init(from decoder: Decoder) throws {
    var container = try decoder.unkeyedContainer()
    var values: [Element] = []
    while !container.isAtEnd {
      if let value = try? container.decode(Element.self) {
        values.append(value)
      } else if (try? container.decode(Skip.self)) == nil {
        break
      }
    }
    self.values = values
  }
}
