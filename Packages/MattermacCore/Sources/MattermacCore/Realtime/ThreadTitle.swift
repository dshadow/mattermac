import Foundation

/// Short title for a thread, taken from its root message text. Attachments are ignored.
public enum ThreadTitle {
  /// Messages up to this length show in full.
  public static let shortLimit = 80
  /// Hard cap for a single sentence that is still too long.
  public static let sentenceLimit = 120

  /// Returns `nil` when the root message has no text (for example, attachments only).
  public static func summary(of message: String) -> String? {
    let text = message.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    guard !text.isEmpty else { return nil }
    if text.count <= shortLimit { return text }
    let sentence = firstSentence(of: message)
    if sentence.count <= sentenceLimit { return sentence }
    return String(sentence.prefix(sentenceLimit - 1)).trimmingCharacters(in: .whitespaces) + "…"
  }

  private static func firstSentence(of message: String) -> String {
    let firstLine =
      message.split(whereSeparator: \.isNewline).first {
        !$0.trimmingCharacters(in: .whitespaces).isEmpty
      }.map(String.init) ?? message
    let line = firstLine.split(whereSeparator: \.isWhitespace).joined(separator: " ")
    var end = line.endIndex
    line.enumerateSubstrings(in: line.startIndex..., options: .bySentences) { _, range, _, stop in
      end = range.upperBound
      stop = true
    }
    return line[..<end].trimmingCharacters(in: .whitespaces)
  }
}
