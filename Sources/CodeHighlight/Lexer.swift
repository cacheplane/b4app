/// How one language's lines are read by `Lexer`: its words, comments and strings.
struct Rules: Sendable {
  var keywords: Set<String> = []
  /// Words drawn as numbers: `true`, `false`, `nil`, `null` and the like.
  var literals: Set<String> = []
  /// Words drawn as types whatever their case.
  var types: Set<String> = []
  /// An identifier that starts with an uppercase letter is a type.
  var capitalisedIsType = false
  /// Scalars that may start or continue an identifier besides letters, digits and `_`.
  var identifierExtras: Set<Unicode.Scalar> = []
  var lineComment: [String] = []
  var blockComment: (open: String, close: String, nests: Bool)?
  /// Ordinary string openers, longest first.
  var strings: [StringRule] = []
  /// A string followed by `:` is a key, drawn as a type (JSON).
  var keysAreTypes = false
  /// Language-specific openers tried before `strings`: raw strings and prefixed literals. Given the line
  /// and a position, the opener's length and how the string ends.
  var special: (@Sendable (_ line: [Unicode.Scalar], _ at: Int) -> (length: Int, rule: StringRule)?)?
  /// `'x'` is a character and `'a` is a lifetime (Rust): a quote that does not close within one
  /// character is plain.
  var quoteIsCharacter = false
}

/// How a string ends: `close`, with backslash escapes when `escapes`, and across lines when
/// `multiLine`. A single-line string that does not close ends with its line.
struct StringRule: Sendable, Hashable {
  var open: String
  var close: String
  var escapes = true
  var multiLine = false
  /// The opener of an interpolation whose inside is skipped to its matching bracket: `\(` or `${`.
  var interpolation: String?
}

/// The scanner every language but shell and YAML reads through.
struct Lexer {
  let rules: Rules
  let line: [Unicode.Scalar]
  var spans: [CodeSpan] = []

  init(rules: Rules, line: Substring) {
    self.rules = rules
    self.line = Array(line.unicodeScalars)
  }

  /// Colours the line from `state`.
  static func run(_ rules: Rules, _ text: Substring, from state: LineState) -> LineResult {
    var lexer = Lexer(rules: rules, line: text)
    let end = lexer.scan(from: state)
    return LineResult(spans: lexer.spans, end: end)
  }

  mutating func scan(from state: LineState) -> LineState {
    var i = 0
    switch state.carry {
    case .blockComment(let depth):
      let (stop, left) = blockComment(from: 0, depth: depth)
      add(.comment, 0, stop)
      if left > 0 { return LineState(.blockComment(depth: left)) }
      i = stop
    case .string(let close, let escapes, let interpolation):
      let rule = StringRule(
        open: "", close: close, escapes: escapes, multiLine: true, interpolation: interpolation)
      let (stop, closed) = string(from: 0, rule)
      add(.string, 0, stop)
      if !closed { return state }
      i = stop
    case .none, .heredoc:
      break
    }
    while i < line.count {
      let c = line[i]
      if c.properties.isWhitespace {
        i += 1
        continue
      }
      if rules.lineComment.contains(where: { has($0, at: i) }) {
        add(.comment, i, line.count)
        return .start
      }
      if let block = rules.blockComment, has(block.open, at: i) {
        let (stop, left) = blockComment(from: i + count(block.open), depth: 1)
        add(.comment, i, stop)
        if left > 0 { return LineState(.blockComment(depth: left)) }
        i = stop
        continue
      }
      if let (length, rule) = stringOpener(at: i) {
        let (stop, closed) = string(from: i + length, rule)
        let role: CodeRole = rules.keysAreTypes && isKey(after: stop) ? .type : .string
        add(role, i, stop)
        if !closed {
          if rule.multiLine {
            return LineState(
              .string(close: rule.close, escapes: rule.escapes, interpolation: rule.interpolation))
          }
          return .start
        }
        i = stop
        continue
      }
      if isDigit(c) {
        let stop = number(from: i)
        add(.number, i, stop)
        i = stop
        continue
      }
      if isIdentifierStart(c) {
        var stop = i + 1
        while stop < line.count, isIdentifierPart(line[stop]) { stop += 1 }
        let word = text(i, stop)
        if rules.keywords.contains(word) {
          add(.keyword, i, stop)
        } else if rules.literals.contains(word) {
          add(.number, i, stop)
        } else if rules.types.contains(word) || (rules.capitalisedIsType && c.properties.isUppercase) {
          add(.type, i, stop)
        }
        i = stop
        continue
      }
      i += 1
    }
    return .start
  }

  // MARK: Pieces

  private func stringOpener(at i: Int) -> (Int, StringRule)? {
    if let special = rules.special, let found = special(line, i) { return (found.length, found.rule) }
    if rules.quoteIsCharacter, line[i] == "'" {
      if i + 1 < line.count, line[i + 1] == "\\" {
        return (1, StringRule(open: "'", close: "'"))
      }
      if i + 2 < line.count, line[i + 2] == "'" { return (1, StringRule(open: "'", close: "'")) }
      return nil
    }
    for rule in rules.strings where has(rule.open, at: i) { return (count(rule.open), rule) }
    return nil
  }

  /// Where a string read from `start` ends (after its close, or the line's end) and whether it closed.
  private func string(from start: Int, _ rule: StringRule) -> (Int, Bool) {
    var i = start
    while i < line.count {
      if rule.escapes, line[i] == "\\" {
        if let interpolation = rule.interpolation, interpolation.hasPrefix("\\"), has(interpolation, at: i) {
          i = skipBracketed(from: i + count(interpolation))
          continue
        }
        i += 2
        continue
      }
      if let interpolation = rule.interpolation, !interpolation.hasPrefix("\\"), has(interpolation, at: i) {
        i = skipBracketed(from: i + count(interpolation))
        continue
      }
      if has(rule.close, at: i) { return (i + count(rule.close), true) }
      i += 1
    }
    return (line.count, false)
  }

  /// The position after the bracket that closes one already open at `start - 1`.
  private func skipBracketed(from start: Int) -> Int {
    let open = line[start - 1]
    let close: Unicode.Scalar = open == "(" ? ")" : "}"
    var depth = 1
    var i = start
    while i < line.count {
      if line[i] == open {
        depth += 1
      } else if line[i] == close {
        depth -= 1
        if depth == 0 { return i + 1 }
      }
      i += 1
    }
    return line.count
  }

  /// Where a block comment read from `start` at `depth` stops, and the depth still open there.
  private func blockComment(from start: Int, depth: Int) -> (Int, Int) {
    guard let block = rules.blockComment else { return (start, 0) }
    var depth = depth
    var i = start
    while i < line.count {
      if has(block.close, at: i) {
        depth -= 1
        i += count(block.close)
        if depth == 0 { return (i, 0) }
        continue
      }
      if block.nests, has(block.open, at: i) {
        depth += 1
        i += count(block.open)
        continue
      }
      i += 1
    }
    return (line.count, depth)
  }

  private func number(from start: Int) -> Int {
    let hex = has("0x", at: start) || has("0X", at: start)
    var i = start + 1
    while i < line.count {
      let c = line[i]
      if isIdentifierPart(c) {
        i += 1
      } else if c == ".", i + 1 < line.count, isDigit(line[i + 1]) {
        i += 1
      } else if !hex, c == "+" || c == "-", line[i - 1] == "e" || line[i - 1] == "E" {
        i += 1
      } else {
        break
      }
    }
    return i
  }

  private func isKey(after stop: Int) -> Bool {
    var i = stop
    while i < line.count, line[i].properties.isWhitespace { i += 1 }
    return i < line.count && line[i] == ":"
  }

  // MARK: Scalars

  func isDigit(_ c: Unicode.Scalar) -> Bool { c >= "0" && c <= "9" }

  func isIdentifierStart(_ c: Unicode.Scalar) -> Bool {
    c.properties.isAlphabetic || c == "_" || rules.identifierExtras.contains(c)
  }

  /// A letter, digit, `_` or extra, or a combining mark, which belongs to the character before it.
  func isIdentifierPart(_ c: Unicode.Scalar) -> Bool { isIdentifierStart(c) || isDigit(c) || c.isMark }

  func has(_ literal: String, at i: Int) -> Bool {
    var j = i
    for scalar in literal.unicodeScalars {
      guard j < line.count, line[j] == scalar else { return false }
      j += 1
    }
    return true
  }

  func count(_ literal: String) -> Int { literal.unicodeScalars.count }

  func text(_ start: Int, _ stop: Int) -> String {
    var view = String.UnicodeScalarView()
    view.append(contentsOf: line[start..<stop])
    return String(view)
  }

  mutating func add(_ role: CodeRole, _ start: Int, _ stop: Int) {
    guard stop > start else { return }
    spans.append(CodeSpan(role: role, range: start..<stop))
  }
}

extension Unicode.Scalar {
  /// A combining mark (nonspacing, spacing or enclosing): it joins the character before it, so a span
  /// never ends just before one.
  var isMark: Bool {
    switch properties.generalCategory {
    case .nonspacingMark, .spacingMark, .enclosingMark: return true
    default: return false
    }
  }
}
