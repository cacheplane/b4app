import Foundation

/// YAML, one line at a time: a mapping key is a type, a quoted value a string, a number or `true`,
/// `false`, `null` or `~` a number, and `#` after whitespace a comment. Bare scalars, list dashes,
/// document markers, flow collections and block scalars stay plain; nothing carries between lines.
struct YAML {
  static let literals: Set<String> = [
    "true", "false", "null", "~", "True", "False", "Null", "TRUE", "FALSE", "NULL",
  ]

  let line: [Unicode.Scalar]
  var spans: [CodeSpan] = []

  static func run(_ text: Substring) -> LineResult {
    var yaml = YAML(line: Array(text.unicodeScalars))
    yaml.scan()
    return LineResult(spans: yaml.spans, end: .start)
  }

  mutating func scan() {
    let stop = commentStart() ?? line.count
    var i = skipSpaces(from: 0, to: stop)
    while i + 1 < stop, line[i] == "-", line[i + 1] == " " { i = skipSpaces(from: i + 2, to: stop) }
    if i < stop, let afterKey = key(at: i, before: stop) {
      i = skipSpaces(from: afterKey, to: stop)
    }
    value(from: i, to: stop)
    if stop < line.count { add(.comment, stop, line.count) }
  }

  /// A key at `start` and the position after its colon, or nil when the line holds no key there.
  private mutating func key(at start: Int, before stop: Int) -> Int? {
    if line[start] == "\"" || line[start] == "'" {
      guard let close = closingQuote(from: start, before: stop) else { return nil }
      let colon = skipSpaces(from: close, to: stop)
      guard isColon(at: colon, before: stop) else { return nil }
      add(.type, start, close)
      return colon + 1
    }
    guard line[start] != "{", line[start] != "[" else { return nil }
    var i = start
    while i < stop, !isColon(at: i, before: stop) { i += 1 }
    guard i < stop else { return nil }
    var end = i
    while end > start, line[end - 1] == " " { end -= 1 }
    guard end > start else { return nil }
    add(.type, start, end)
    return i + 1
  }

  private mutating func value(from start: Int, to stop: Int) {
    guard start < stop else { return }
    if line[start] == "\"" || line[start] == "'" {
      add(.string, start, closingQuote(from: start, before: stop) ?? stop)
      return
    }
    var end = stop
    while end > start, line[end - 1] == " " { end -= 1 }
    let text = string(start, end)
    if Self.literals.contains(text) || Double(text) != nil || isHex(text) { add(.number, start, end) }
  }

  // MARK: Helpers

  /// A `#` at the line's start or after whitespace, outside quotes. A quote opens only where a scalar
  /// can start (the line's start, after whitespace, `[`, `{` or `,`): an apostrophe inside a word is text.
  private func commentStart() -> Int? {
    var quote: Unicode.Scalar?
    for i in line.indices {
      let c = line[i]
      if let open = quote {
        if c == open { quote = nil }
      } else if c == "\"" || c == "'", i == 0 || opensScalar(line[i - 1]) {
        quote = c
      } else if c == "#", i == 0 || line[i - 1].properties.isWhitespace {
        return i
      }
    }
    return nil
  }

  private func opensScalar(_ c: Unicode.Scalar) -> Bool {
    c.properties.isWhitespace || c == "[" || c == "{" || c == ","
  }

  private func closingQuote(from start: Int, before stop: Int) -> Int? {
    var i = start + 1
    while i < stop {
      if line[start] == "\"", line[i] == "\\" {
        i += 2
        continue
      }
      if line[i] == line[start] { return i + 1 }
      i += 1
    }
    return nil
  }

  private func isColon(at i: Int, before stop: Int) -> Bool {
    i < stop && line[i] == ":" && (i + 1 == line.count || line[i + 1].properties.isWhitespace)
  }

  private func isHex(_ text: String) -> Bool {
    text.hasPrefix("0x") && text.count > 2 && Int(text.dropFirst(2), radix: 16) != nil
  }

  private func skipSpaces(from start: Int, to stop: Int) -> Int {
    var i = start
    while i < stop, line[i].properties.isWhitespace { i += 1 }
    return i
  }

  private func string(_ start: Int, _ stop: Int) -> String {
    var view = String.UnicodeScalarView()
    view.append(contentsOf: line[start..<stop])
    return String(view)
  }

  private mutating func add(_ role: CodeRole, _ start: Int, _ stop: Int) {
    guard stop > start else { return }
    spans.append(CodeSpan(role: role, range: start..<stop))
  }
}
