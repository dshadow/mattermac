import Testing

@testable import MattermacCore

@Test func emojiInsertionPadsShortcodeAtCaret() {
  #expect(EmojiInsertion.insert("smile", into: "", selection: 0..<0) == (":smile: ", 8))
  #expect(EmojiInsertion.insert("smile", into: "hi", selection: 2..<2) == ("hi :smile: ", 11))
  #expect(EmojiInsertion.insert("smile", into: "hi ", selection: 3..<3) == ("hi :smile: ", 11))
  // Whitespace already following the caret is reused instead of doubled.
  #expect(EmojiInsertion.insert("+1", into: "a b", selection: 1..<1) == ("a :+1: b", 6))
  #expect(EmojiInsertion.insert("+1", into: "ab", selection: 1..<1) == ("a :+1: b", 7))
}

@Test func emojiInsertionReplacesSelectionAndClampsRange() {
  #expect(EmojiInsertion.insert("tada", into: "x yes z", selection: 2..<5) == ("x :tada: z", 8))
  #expect(EmojiInsertion.insert("tada", into: "x", selection: 9..<12) == ("x :tada: ", 9))
  // UTF-16 offsets: the emoji glyph before the caret counts as two units.
  #expect(EmojiInsertion.insert("ok", into: "😀", selection: 2..<2) == ("😀 :ok: ", 8))
}
