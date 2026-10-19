import Foundation

/// Deliberately bounded native Markdown subset. Unsupported syntax stays readable as text.
public struct MessageBlock: Equatable, Sendable {
  public enum Kind: Equatable, Sendable {
    case paragraph, code, quote
    case heading(Int)
    case list(marker: String, depth: Int)
    case table
  }

  public let text: String
  public let kind: Kind
  public let language: String
  public let rows: [[String]]
  public var isCode: Bool { kind == .code }

  private init(
    _ text: String, _ kind: Kind = .paragraph, language: String = "", rows: [[String]] = []
  ) {
    self.text = text
    self.kind = kind
    self.language = language
    self.rows = rows
  }

  public static func parse(_ message: String) -> [Self] {
    // Large/malicious inputs fall back intact, without expensive Markdown interpretation.
    guard message.utf8.count <= 131_072 else { return [Self(message)] }
    let lines = message.replacingOccurrences(of: "\r\n", with: "\n")
      .components(separatedBy: "\n")
    var blocks: [Self] = []
    var paragraph: [String] = []
    var index = 0
    func flush() {
      if !paragraph.isEmpty { blocks.append(Self(paragraph.joined(separator: "\n"))) }
      paragraph = []
    }
    while index < lines.count {
      guard blocks.count < 512 else { return [Self(message)] }
      let line = lines[index]
      let trimmed = line.trimmingCharacters(in: .whitespaces)
      if let first = trimmed.first, first == "`" || first == "~",
        trimmed.prefix(while: { $0 == first }).count >= 3,
        line.prefix(while: { $0 == " " }).count <= 3
      {
        let fence = trimmed.prefix(while: { $0 == first })
        let info = trimmed.dropFirst(fence.count).trimmingCharacters(in: .whitespaces)
        if first == "`", info.contains("`") {
          paragraph.append(line)
          index += 1
          continue
        }
        flush()
        index += 1
        var code: [String] = []
        while index < lines.count {
          let closing = lines[index].trimmingCharacters(in: .whitespaces)
          if closing.count >= fence.count, closing.allSatisfy({ $0 == first }) {
            index += 1
            break
          }
          code.append(lines[index])
          index += 1
        }
        blocks.append(
          Self(
            code.joined(separator: "\n"), .code,
            language: String(info.prefix(64)).lowercased()))
        continue
      }
      if index + 1 < lines.count, let header = tableCells(line),
        let separator = tableCells(lines[index + 1]), header.count == separator.count,
        separator.allSatisfy({ cell in
          let rule = cell.trimmingCharacters(in: CharacterSet(charactersIn: ":"))
          return rule.count >= 3 && rule.allSatisfy { $0 == "-" }
        })
      {
        flush()
        var rows = [header]
        index += 2
        while index < lines.count, rows.count < 101,
          let cells = tableCells(lines[index]), cells.count == header.count
        {
          rows.append(cells)
          index += 1
        }
        blocks.append(Self("", .table, rows: rows))
        continue
      }
      if trimmed.hasPrefix(">") {
        flush()
        var quotes: [String] = []
        while index < lines.count {
          let quote = lines[index].trimmingCharacters(in: .whitespaces)
          guard quote.hasPrefix(">") else { break }
          quotes.append(String(quote.dropFirst()).trimmingCharacters(in: .whitespaces))
          index += 1
        }
        blocks.append(Self(quotes.joined(separator: "\n"), .quote))
        continue
      }
      let hashes = trimmed.prefix(while: { $0 == "#" }).count
      if (1...6).contains(hashes), trimmed.dropFirst(hashes).first == " " {
        flush()
        blocks.append(Self(String(trimmed.dropFirst(hashes + 1)), .heading(hashes)))
      } else if let match = line.range(
        of: #"^\s{0,24}(?:[-+*]|[0-9]{1,9}[.)])\s+"#,
        options: .regularExpression)
      {
        flush()
        let prefix = String(line[match])
        let marker = prefix.trimmingCharacters(in: .whitespaces)
        let depth = min(6, prefix.prefix(while: { $0 == " " }).count / 2)
        blocks.append(
          Self(
            String(line[match.upperBound...]),
            .list(marker: ["-", "+", "*"].contains(marker) ? "•" : marker, depth: depth)))
      } else if trimmed.isEmpty {
        flush()
      } else {
        paragraph.append(line)
      }
      index += 1
    }
    flush()
    return blocks.isEmpty ? [Self("")] : blocks
  }

  private static func tableCells(_ line: String) -> [String]? {
    guard line.contains("|") else { return nil }
    var text = line.trimmingCharacters(in: .whitespaces)
    if text.hasPrefix("|") { text.removeFirst() }
    if text.hasSuffix("|"), !text.hasSuffix(#"\|"#) { text.removeLast() }
    var cells: [String] = []
    var cell = ""
    var escaped = false
    var inCode = false
    for character in text {
      if escaped {
        cell.append(character == "|" ? "|" : "\\\(character)")
        escaped = false
      } else if character == "\\" {
        escaped = true
      } else if character == "`" {
        inCode.toggle()
        cell.append(character)
      } else if character == "|", !inCode {
        cells.append(cell.trimmingCharacters(in: .whitespaces))
        cell = ""
      } else {
        cell.append(character)
      }
    }
    if escaped { cell.append("\\") }
    cells.append(cell.trimmingCharacters(in: .whitespaces))
    return (2...16).contains(cells.count) ? cells : nil
  }
}
