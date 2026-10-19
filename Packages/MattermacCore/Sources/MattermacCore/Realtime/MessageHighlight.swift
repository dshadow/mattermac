import Foundation

public struct MessageHighlight: Equatable, Sendable {
  public enum Style: Sendable { case plain, keyword, string, number, comment }
  public let text: String
  public let style: Style

  /// Small lexical highlighter; unknown language identifiers intentionally keep literal code.
  public static func parse(_ code: String, language: String) -> [Self] {
    let language = language.split(whereSeparator: \.isWhitespace).first.map(String.init) ?? ""
    let supported = [
      "swift", "js", "javascript", "ts", "typescript", "json", "py", "python",
      "sh", "bash", "zsh", "go", "rust", "rs", "c", "cpp", "c++", "java", "sql", "css",
    ]
    guard supported.contains(language), code.utf8.count <= 65_536 else {
      return [Self(text: code, style: .plain)]
    }
    let hashComments = ["py", "python", "sh", "bash", "zsh"].contains(language)
    let comment =
      language == "sql"
      ? #"--[^\n]*"#
      : hashComments
        ? #"#[^\n]*"#
        : #"//[^\n]*|/\*[\s\S]*?\*/"#
    let pattern =
      "(" + comment
      + #")|("(?:\\.|[^"\\])*"|'(?:\\.|[^'\\])*')|\b(\d+(?:\.\d+)?)\b|\b(let|var|func|function|class|struct|enum|protocol|import|from|return|if|else|for|while|switch|case|break|continue|async|await|try|throw|throws|catch|public|private|static|const|def|in|true|false|null|nil|None|True|False|SELECT|FROM|WHERE|INSERT|UPDATE|DELETE|JOIN|AS|AND|OR)\b"#
    guard let expression = try? NSRegularExpression(pattern: pattern) else {
      return [Self(text: code, style: .plain)]
    }
    var tokens: [Self] = []
    var cursor = code.startIndex
    for match in expression.matches(in: code, range: NSRange(code.startIndex..., in: code)) {
      guard let range = Range(match.range, in: code) else { continue }
      if cursor < range.lowerBound {
        tokens.append(Self(text: String(code[cursor..<range.lowerBound]), style: .plain))
      }
      let style: Style =
        match.range(at: 1).location != NSNotFound
        ? .comment
        : match.range(at: 2).location != NSNotFound
          ? .string
          : match.range(at: 3).location != NSNotFound ? .number : .keyword
      tokens.append(Self(text: String(code[range]), style: style))
      cursor = range.upperBound
      if tokens.count > 8_192 { return [Self(text: code, style: .plain)] }
    }
    if cursor < code.endIndex { tokens.append(Self(text: String(code[cursor...]), style: .plain)) }
    return tokens
  }
}
