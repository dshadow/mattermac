import Foundation

/// Places a `:name:` shortcode into message text the way Mattermost's composer picker does.
public enum EmojiInsertion {
  /// Replaces the UTF-16 `selection` with the shortcode and returns the new text and caret.
  /// Adds a leading space after a word and a trailing space unless whitespace already follows.
  public static func insert(
    _ name: String, into text: String, selection: Range<Int>
  ) -> (text: String, caret: Int) {
    let value = text as NSString
    let lower = min(max(selection.lowerBound, 0), value.length)
    let upper = min(max(selection.upperBound, lower), value.length)
    var insertion = ":" + name + ":"
    if lower > 0, !isWhitespace(value.character(at: lower - 1)) { insertion = " " + insertion }
    if upper >= value.length || !isWhitespace(value.character(at: upper)) { insertion += " " }
    let result = value.replacingCharacters(
      in: NSRange(location: lower, length: upper - lower), with: insertion)
    return (result, lower + (insertion as NSString).length)
  }

  private static func isWhitespace(_ unit: unichar) -> Bool {
    [9, 10, 13, 32, 160].contains(unit)
  }
}
