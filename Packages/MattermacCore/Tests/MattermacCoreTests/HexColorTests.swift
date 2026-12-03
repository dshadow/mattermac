import Testing

@testable import MattermacCore

@Test func hexRoundTripsAndNormalizes() throws {
  let color = try #require(HexColor(hex: " #0e1621 "))
  #expect(color == HexColor(red: 0x0E, green: 0x16, blue: 0x21))
  #expect(color.hex == "#0E1621")
  #expect(HexColor(hex: "E4E3EC")?.hex == "#E4E3EC")
  #expect(HexColor(red: 0, green: 0, blue: 5).hex == "#000005")
}

@Test func invalidHexIsRejected() {
  for text in ["", "#", "#12345", "#1234567", "#GG0000", "12 345", "#+12345", "１２３４５６"] {
    #expect(HexColor(hex: text) == nil, "\(text)")
  }
}

@Test func unitComponentsClampAndRound() {
  #expect(
    HexColor(unitRed: 1.2, unitGreen: -0.5, unitBlue: 0.5)
      == HexColor(red: 255, green: 0, blue: 128))
  #expect(
    HexColor(unitRed: .nan, unitGreen: .infinity, unitBlue: 1)
      == HexColor(red: 0, green: 0, blue: 255))
  #expect(HexColor(red: 255, green: 0, blue: 51).unitBlue == 0.2)
}

@Test func quoteSnippetCollapsesWhitespaceAndTruncates() {
  #expect(MessagePresentation.quoteSnippet("  hello\n\n  world\t!  ") == "hello world !")
  #expect(MessagePresentation.quoteSnippet("abcdef ghij", limit: 7) == "abcdef…")
  #expect(MessagePresentation.quoteSnippet("short", limit: 7) == "short")
  #expect(MessagePresentation.quoteSnippet("") == "")
}
