import Foundation
import Testing

@testable import MattermacCore

@Test func markdownBlockLayoutsAndFenceLanguages() {
  let blocks = MessageBlock.parse(
    """
    # Title
    > quoted **bold**
    > second line

    3. third
      - nested
    paragraph

    ````Swift
    ```
    let x = 1
    ````
    ~~~unknown
    literal @name :smile:
    ~~~
    """)
  #expect(
    blocks.map(\.kind) == [
      .heading(1), .quote, .list(marker: "3.", depth: 0), .list(marker: "•", depth: 1),
      .paragraph, .code, .code,
    ])
  #expect(blocks[1].text == "quoted **bold**\nsecond line")
  #expect(blocks[5].text == "```\nlet x = 1")
  #expect(blocks[5].language == "swift")
  #expect(blocks[6].language == "unknown")
  #expect(MessageBlock.parse("```json\n{\"value\":1}")[0].isCode)
  #expect(MessageBlock.parse("text\r\n\r\nmore").map(\.text) == ["text", "more"])
}

@Test func markdownTablesPreserveEscapesAndCodePipes() {
  let blocks = MessageBlock.parse(
    """
    | Name | Value |
    | :--- | ---: |
    | **label** | `a|b` |
    | escaped \\| pipe | :smile: |
    after
    """)
  #expect(blocks[0].kind == .table)
  #expect(
    blocks[0].rows == [
      ["Name", "Value"], ["**label**", "`a|b`"], ["escaped | pipe", ":smile:"],
    ])
  #expect(blocks[1].text == "after")
  #expect(MessageBlock.parse("a | b\n-- | ---")[0].kind == .paragraph)
}

@Test func inlineMarkdownPreservesFormattingAndLiteralCode() {
  let value = MessageInline.parse(
    "**bold** *italic* ~~gone~~ `@literal :smile:` @someone ~town-square :smile: :+1:")
  let plain = String(value.characters)
  #expect(plain == "bold italic gone @literal :smile: @someone ~town-square 😄 👍")
  for (word, intent) in [
    ("bold", InlinePresentationIntent.stronglyEmphasized), ("italic", .emphasized),
    ("gone", .strikethrough), ("@literal :smile:", .code), ("@someone", .stronglyEmphasized),
    ("~town-square", .stronglyEmphasized),
  ] {
    let range = value.range(of: word)!
    #expect(value[range].runs.first?.inlinePresentationIntent?.contains(intent) == true)
  }
  #expect(MessageInline.emoji.count > 1800)
  let references = MessageInline.parse("ordinary @someone ordinary ~town-square ordinary")
  let ordinary = references.range(of: "ordinary")!
  #expect(references[ordinary].inlinePresentationIntent?.contains(.stronglyEmphasized) != true)
  #expect(
    MessageInline.customEmojiNames(
      in: MessageInline.parse(
        ":custom_mark: `:literal:` [:label:](https://example.com) :custom_mark:"
      )) == ["custom_mark"])
}

@Test func linksRejectUnsafeSchemesAndNeverBecomeEmojiRequests() {
  let value = MessageInline.parse(
    "[bad](javascript:alert) [file](file:///tmp/example) https://example.com/:smile: [good](https://example.com) `https://literal.example.com`"
  )
  let links = value.runs.compactMap(\.link)
  #expect(links.count == 2)
  #expect(links.allSatisfy(MessagePresentation.allowsLink))
  #expect(String(value.characters).contains("https://example.com/:smile:"))
  #expect(MessageInline.customEmojiNames(in: value).isEmpty)
  #expect(!MessagePresentation.allowsLink(URL(string: "https://user:password@example.com")!))
  #expect(!MessagePresentation.allowsLink(URL(string: "https:relative")!))
}

@Test func malformedAndOversizeMarkdownHaveBoundedLiteralFallbacks() {
  for text in [
    "**open [broken](", "![alt](https://example.com/image.png)",
    "<script>alert('test')</script>", String(repeating: "- item\n", count: 600),
  ] {
    #expect(!MessageBlock.parse(text).isEmpty)
    #expect(
      MessageInline.parse(text).runs.allSatisfy {
        $0.link.map(MessagePresentation.allowsLink) ?? true
      })
  }
  let large = String(repeating: "`*", count: 70_000)
  #expect(MessageBlock.parse(large).count == 1)
  #expect(MessageBlock.parse(large)[0].text == large)
  #expect(String(MessageInline.parse(large).characters) == large)
}

@Test func highlightingPreservesEveryCharacterAndRespectsLanguages() {
  for (language, source) in [
    ("swift", "let value = \"// not comment\" // comment\nreturn 42"),
    ("python", "def f():\n  return 'text' # comment"),
    ("sql", "SELECT x FROM t -- comment"),
    ("json", "{\"key\": true, \"n\": 42}"),
  ] {
    let tokens = MessageHighlight.parse(source, language: language)
    #expect(tokens.map(\.text).joined() == source)
    #expect(tokens.contains { $0.style == .keyword })
    if language != "json" { #expect(tokens.contains { $0.style == .comment }) }
  }
  let unknown = MessageHighlight.parse("let value = 1", language: "unsupported")
  #expect(unknown.count == 1)
  #expect(unknown.first?.style == .plain)
}

@Test func skinToneEmojiNamesResolveToModifiedGlyphs() {
  #expect(MessageInline.glyph(named: "ok_hand_light_skin_tone") == "👌🏻")
  #expect(MessageInline.glyph(named: "+1_medium_light_skin_tone") == "👍🏼")
  #expect(MessageInline.glyph(named: "wave_dark_skin_tone") == "👋🏿")
  #expect(MessageInline.glyph(named: "point_up_medium_skin_tone") == "☝🏽")
  #expect(MessageInline.glyph(named: "rocket_light_skin_tone") == nil)
  #expect(MessageInline.glyph(named: "unknown_light_skin_tone") == nil)
  #expect(
    String(MessageInline.parse("nice :ok_hand_medium_dark_skin_tone:").characters)
      == "nice 👌🏾")
}

@Test func emojiCategoriesFollowMattermostOrderAndResolve() throws {
  let categories = MessageInline.emojiCategories
  try #require(categories.count == 9)
  #expect(
    categories.map(\.name) == [
      "Smileys & Emotion", "People & Body", "Animals & Nature", "Food & Drink", "Activities",
      "Travel & Places", "Objects", "Symbols", "Flags",
    ])
  let names = categories.flatMap(\.emoji)
  #expect(names.count == Set(names).count)
  #expect(names.count > 1800)
  #expect(names.allSatisfy { MessageInline.emoji[$0] != nil })
  #expect(categories.first?.emoji.first == "grinning")
  #expect(categories[1].emoji.contains("+1"))
}

@Test func mattermostPrimaryEmojiNamesResolve() {
  // Mattermost stores reactions under its own primary names, not gemoji's first alias.
  #expect(MessageInline.glyph(named: "rolling_on_the_floor_laughing") == "🤣")
  #expect(MessageInline.glyph(named: "rofl") == "🤣")
  #expect(MessageInline.glyph(named: "thinking_face") == "🤔")
  #expect(MessageInline.glyph(named: "hugging_face") == "🤗")
  #expect(MessageInline.glyph(named: "umbrella") == "☂️")
  #expect(MessageInline.glyph(named: "woman-running_light_skin_tone") == "🏃🏻‍♀️")
}
