import Foundation

/// Shell: keywords, numbers, quotes, variables (also inside double quotes and heredocs), comments that
/// start a word, and heredocs, which run as a string to the line that is their word.
struct Shell {
  static let keywords = words(
    "if then else elif fi for while until do done case esac in function return export local readonly declare unset"
  )

  let line: [Unicode.Scalar]
  var spans: [CodeSpan] = []
  /// A heredoc opened on this line, which starts on the next.
  var heredoc: LineState.Carry?
  /// The line's last `}`, found once: a `${` after it cannot close, so it is not scanned for one again.
  private lazy var lastBrace: Int? = line.lastIndex(of: "}")

  static func run(_ text: Substring, from state: LineState) -> LineResult {
    var shell = Shell(line: Array(text.unicodeScalars))
    let end = shell.scan(from: state)
    return LineResult(spans: shell.spans, end: end)
  }

  mutating func scan(from state: LineState) -> LineState {
    var i = 0
    switch state.carry {
    case .heredoc(let word, let expands):
      if trimmed() == word { return .start }
      quoted(from: 0, to: line.count, expands: expands)
      return state
    case .string(let close, _, _):
      let (stop, closed) = close == "'" ? single(from: 0, opened: false) : double(from: 0, opened: false)
      if !closed { return state }
      i = stop
    case .none, .blockComment:
      break
    }
    while i < line.count {
      let c = line[i]
      if c.properties.isWhitespace {
        i += 1
      } else if c == "#" {
        add(.comment, i, line.count)
        break
      } else if c == "'" {
        let (stop, closed) = single(from: i, opened: true)
        if !closed { return LineState(.string(close: "'", escapes: false, interpolation: nil)) }
        i = stop
      } else if c == "\"" {
        let (stop, closed) = double(from: i, opened: true)
        if !closed { return LineState(.string(close: "\"", escapes: true, interpolation: "$")) }
        i = stop
      } else if c == "$" {
        i = variable(at: i)
      } else if has("<<", at: i), !has("<<<", at: i) {
        i = openHeredoc(at: i)
      } else if Self.separators.contains(c) {
        i += 1
      } else {
        i = word(at: i)
      }
    }
    if let heredoc { return LineState(heredoc) }
    return .start
  }

  static let separators: Set<Unicode.Scalar> = [";", "|", "&", "(", ")", "<", ">", "`"]

  /// A word: a keyword, a number, or plain text, with any `$` variable inside it coloured.
  private mutating func word(at start: Int) -> Int {
    var i = start
    while i < line.count {
      let c = line[i]
      if c.properties.isWhitespace || Self.separators.contains(c) || c == "\"" || c == "'" || c == "$" {
        break
      }
      i += 1
    }
    let text = string(start, i)
    if Self.keywords.contains(text) {
      add(.keyword, start, i)
    } else if !text.isEmpty, text.unicodeScalars.allSatisfy({ $0 >= "0" && $0 <= "9" }) {
      add(.number, start, i)
    }
    return max(i, start + 1)
  }

  /// `$NAME`, `${…}`, `$1` and the one-character specials; `$(`, a lone `$` and a `${` that does not
  /// close on its line stay plain.
  private mutating func variable(at start: Int) -> Int {
    var i = start + 1
    guard i < line.count else { return i }
    let c = line[i]
    if c == "{" {
      guard let last = lastBrace, last > i else { return start + 1 }
      while line[i] != "}" { i += 1 }
      i += 1
    } else if c.properties.isAlphabetic || c == "_" {
      while i < line.count,
        line[i].properties.isAlphabetic || line[i] == "_" || isDigit(line[i]) || line[i].isMark
      {
        i += 1
      }
    } else if isDigit(c) || "@*#?$!-".unicodeScalars.contains(c) {
      i += 1
    } else {
      return i
    }
    add(.type, start, i)
    return i
  }

  /// `'…'` from its opening quote, or from a line it carried onto: no escapes, no variables.
  private mutating func single(from start: Int, opened: Bool) -> (Int, Bool) {
    var i = opened ? start + 1 : start
    while i < line.count, line[i] != "'" { i += 1 }
    let closed = i < line.count
    let stop = closed ? i + 1 : line.count
    add(.string, start, stop)
    return (stop, closed)
  }

  /// `"…"` from its opening quote, or from a line it carried onto, with variables coloured inside it.
  private mutating func double(from start: Int, opened: Bool) -> (Int, Bool) {
    var i = opened ? start + 1 : start
    var segment = start
    while i < line.count {
      if line[i] == "\\" {
        i += 2
      } else if line[i] == "$" {
        let before = spans.count
        let stop = variable(at: i)
        if spans.count > before {
          insertString(segment, i, at: before)
          segment = stop
        }
        i = stop
      } else if line[i] == "\"" {
        insertString(segment, i + 1)
        return (i + 1, true)
      } else {
        i += 1
      }
    }
    insertString(segment, line.count)
    return (line.count, false)
  }

  /// A whole heredoc line, with variables when the heredoc expands them.
  private mutating func quoted(from start: Int, to stop: Int, expands: Bool) {
    guard expands else {
      add(.string, start, stop)
      return
    }
    var i = start
    var segment = start
    while i < stop {
      if line[i] == "$" {
        let before = spans.count
        let after = variable(at: i)
        if spans.count > before {
          insertString(segment, i, at: before)
          segment = after
        }
        i = after
      } else {
        i += 1
      }
    }
    insertString(segment, stop)
  }

  /// `<<WORD`, `<<-WORD`, `<<'WORD'`, `<<"WORD"`: the heredoc starts on the next line.
  private mutating func openHeredoc(at start: Int) -> Int {
    var i = start + 2
    if i < line.count, line[i] == "-" { i += 1 }
    while i < line.count, line[i] == " " { i += 1 }
    // A heredoc's word starts with a letter, `_` or a quote; `1 << 4` is a shift.
    guard i < line.count,
      line[i].properties.isAlphabetic || line[i] == "_" || line[i] == "'" || line[i] == "\""
    else { return max(i, start + 2) }
    var expands = true
    var quote: Unicode.Scalar?
    if i < line.count, line[i] == "'" || line[i] == "\"" {
      quote = line[i]
      expands = false
      i += 1
    }
    let wordStart = i
    while i < line.count, line[i].properties.isAlphabetic || line[i] == "_" || isDigit(line[i]) { i += 1 }
    let word = string(wordStart, i)
    if let quote, i < line.count, line[i] == quote { i += 1 }
    if !word.isEmpty { heredoc = .heredoc(word: word, expands: expands) }
    return max(i, start + 2)
  }

  // MARK: Helpers

  /// Adds a string span at `index` (the end by default): before the variable that ends it, when that
  /// variable was just added, so spans stay in order without searching the earlier ones.
  private mutating func insertString(_ start: Int, _ stop: Int, at index: Int? = nil) {
    guard stop > start else { return }
    spans.insert(CodeSpan(role: .string, range: start..<stop), at: index ?? spans.endIndex)
  }

  private func trimmed() -> String {
    string(0, line.count).trimmingCharacters(in: .whitespacesAndNewlines)
  }

  private func isDigit(_ c: Unicode.Scalar) -> Bool { c >= "0" && c <= "9" }

  private func has(_ literal: String, at i: Int) -> Bool {
    var j = i
    for scalar in literal.unicodeScalars {
      guard j < line.count, line[j] == scalar else { return false }
      j += 1
    }
    return true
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
