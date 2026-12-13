/// The rules for Swift, TypeScript and JavaScript, Rust, and JSON.
enum CFamily {
  /// Contextual words that are as often names (`package`, `open`, `get`, `set`, `willSet`, `didSet`,
  /// `macro`) are left plain.
  static let swift = Rules(
    keywords: words(
      """
      associatedtype class deinit enum extension fileprivate func import init inout internal let
      operator private precedencegroup protocol public rethrows static struct subscript typealias var break
      case catch continue default defer do else fallthrough for guard if in repeat return throw switch where
      while as is try throws await async some any self Self super lazy weak unowned
      final override mutating nonmutating convenience required indirect actor nonisolated isolated consuming
      borrowing sending
      """),
    literals: ["true", "false", "nil"],
    capitalisedIsType: true,
    identifierExtras: ["$"],
    lineComment: ["//"],
    blockComment: ("/*", "*/", true),
    strings: [
      StringRule(open: "\"\"\"", close: "\"\"\"", multiLine: true, interpolation: "\\("),
      StringRule(open: "\"", close: "\"", interpolation: "\\("),
    ],
    special: swiftRaw)

  static let typescript = Rules(
    keywords: words(
      """
      break case catch class const continue debugger default delete do else enum export extends finally for
      function if import in instanceof new return super switch this throw try typeof var while with yield let
      static implements interface private protected public await async of type readonly as from
      declare abstract namespace keyof satisfies
      """),
    literals: ["true", "false", "null", "undefined", "NaN", "Infinity"],
    types: words("string number boolean any void unknown never object bigint symbol"),
    capitalisedIsType: true,
    identifierExtras: ["$"],
    lineComment: ["//"],
    blockComment: ("/*", "*/", false),
    strings: [
      StringRule(open: "`", close: "`", multiLine: true, interpolation: "${"),
      StringRule(open: "\"", close: "\""),
      StringRule(open: "'", close: "'"),
    ])

  static let rust = Rules(
    keywords: words(
      """
      as break const continue crate else enum extern fn for if impl in let loop match mod move mut pub ref
      return self Self static struct super trait type unsafe use where while async await dyn abstract become
      box do final macro override priv typeof unsized virtual yield try union
      """),
    literals: ["true", "false"],
    capitalisedIsType: true,
    lineComment: ["//"],
    blockComment: ("/*", "*/", true),
    strings: [StringRule(open: "\"", close: "\"", multiLine: true)],
    special: rustRaw,
    quoteIsCharacter: true)

  static let json = Rules(
    literals: ["true", "false", "null"],
    lineComment: ["//"],
    blockComment: ("/*", "*/", false),
    strings: [StringRule(open: "\"", close: "\"")],
    keysAreTypes: true)

  /// `#"…"#`, `##"…"##` and `#"""…"""#`: no escapes, closed by the quote and as many `#`.
  static func swiftRaw(_ line: [Unicode.Scalar], _ i: Int) -> (length: Int, rule: StringRule)? {
    var hashes = 0
    while i + hashes < line.count, line[i + hashes] == "#" { hashes += 1 }
    guard hashes > 0, i + hashes < line.count, line[i + hashes] == "\"" else { return nil }
    let tail = String(repeating: "#", count: hashes)
    let triple = i + hashes + 2 < line.count && line[i + hashes + 1] == "\"" && line[i + hashes + 2] == "\""
    if triple {
      return (hashes + 3, StringRule(open: "", close: "\"\"\"" + tail, escapes: false, multiLine: true))
    }
    return (hashes + 1, StringRule(open: "", close: "\"" + tail, escapes: false))
  }

  /// `r"…"`, `r#"…"#`, `br"…"` (no escapes) and `b"…"`, where the prefix starts a word.
  static func rustRaw(_ line: [Unicode.Scalar], _ i: Int) -> (length: Int, rule: StringRule)? {
    if i > 0 {
      let before = line[i - 1]
      if before.properties.isAlphabetic || before == "_" || (before >= "0" && before <= "9") { return nil }
    }
    var j = i
    if j < line.count, line[j] == "b" { j += 1 }
    guard j < line.count else { return nil }
    if line[j] == "\"", j > i { return (j - i + 1, StringRule(open: "", close: "\"", multiLine: true)) }
    guard line[j] == "r" else { return nil }
    j += 1
    var hashes = 0
    while j + hashes < line.count, line[j + hashes] == "#" { hashes += 1 }
    guard j + hashes < line.count, line[j + hashes] == "\"" else { return nil }
    let close = "\"" + String(repeating: "#", count: hashes)
    return (j + hashes + 1 - i, StringRule(open: "", close: close, escapes: false, multiLine: true))
  }
}

/// The words of a space- or newline-separated list.
func words(_ list: String) -> Set<String> {
  Set(list.split(whereSeparator: \.isWhitespace).map(String.init))
}
