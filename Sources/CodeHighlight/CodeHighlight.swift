/// What a stretch of code is, for its colour. Text with no role is drawn in the code's own ink.
public enum CodeRole: Sendable, Hashable {
  case keyword, type, string, number, comment
}

/// One coloured stretch of a line. `range` counts Unicode scalars from the start of the line.
public struct CodeSpan: Sendable, Hashable {
  public var role: CodeRole
  public var range: Range<Int>

  public init(role: CodeRole, range: Range<Int>) {
    self.role = role
    self.range = range
  }
}

/// What a line leaves open for the next one: a block comment, a string that spans lines, or a heredoc.
/// Opaque outside the module; `start` is the state of a block's first line and of any line after one
/// that closed everything it opened.
public struct LineState: Sendable, Hashable {
  enum Carry: Sendable, Hashable {
    case none
    /// Inside a block comment, `depth` deep (Swift and Rust nest them).
    case blockComment(depth: Int)
    /// Inside a string that may span lines, closed by `close`, with backslash escapes when `escapes`
    /// and an interpolation opener whose inside is skipped.
    case string(close: String, escapes: Bool, interpolation: String?)
    /// Inside a shell heredoc ended by a line that is `word`; `expands` when `$` variables count.
    case heredoc(word: String, expands: Bool)
  }

  var carry: Carry

  init(_ carry: Carry) { self.carry = carry }

  public static let start = LineState(.none)
}

/// A line's spans, in order and not overlapping, and the state the next line starts from.
public struct LineResult: Sendable, Hashable {
  public var spans: [CodeSpan]
  public var end: LineState

  public init(spans: [CodeSpan], end: LineState) {
    self.spans = spans
    self.end = end
  }
}

/// Colours one line of code at a time.
public enum CodeHighlighter {
  /// The spans of `text`, one line without its newline, read from `state`.
  public static func line(_ text: Substring, language: CodeLanguage, from state: LineState) -> LineResult {
    switch language {
    case .swift: Lexer.run(CFamily.swift, text, from: state)
    case .typescript: Lexer.run(CFamily.typescript, text, from: state)
    case .rust: Lexer.run(CFamily.rust, text, from: state)
    case .json: Lexer.run(CFamily.json, text, from: state)
    case .python: Lexer.run(Python.rules, text, from: state)
    case .shell: Shell.run(text, from: state)
    case .yaml: YAML.run(text)
    }
  }
}
