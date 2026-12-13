/// The rules for Python.
enum Python {
  static let rules = Rules(
    keywords: words(
      """
      and as assert async await break class continue def del elif else except finally for from global if
      import in is lambda nonlocal not or pass raise return try while with yield
      """),
    literals: ["True", "False", "None"],
    capitalisedIsType: true,
    lineComment: ["#"],
    strings: [
      StringRule(open: "\"\"\"", close: "\"\"\"", multiLine: true),
      StringRule(open: "'''", close: "'''", multiLine: true),
      StringRule(open: "\"", close: "\""),
      StringRule(open: "'", close: "'"),
    ],
    special: prefixed)

  /// `f"…"`, `r'…'`, `rb"""…"""` and the like: up to two prefix letters that start a word, then a quote.
  /// A prefix with `r` has no escapes.
  static func prefixed(_ line: [Unicode.Scalar], _ i: Int) -> (length: Int, rule: StringRule)? {
    if i > 0 {
      let before = line[i - 1]
      if before.properties.isAlphabetic || before == "_" || (before >= "0" && before <= "9") { return nil }
    }
    let letters: Set<Unicode.Scalar> = ["f", "r", "b", "u", "F", "R", "B", "U"]
    var j = i
    while j < line.count, j - i < 2, letters.contains(line[j]) { j += 1 }
    guard j > i, j < line.count, line[j] == "\"" || line[j] == "'" else { return nil }
    let raw = line[i..<j].contains { $0 == "r" || $0 == "R" }
    let quote = String(line[j])
    let triple = j + 2 < line.count && line[j + 1] == line[j] && line[j + 2] == line[j]
    let close = triple ? quote + quote + quote : quote
    return (
      j - i + close.unicodeScalars.count, StringRule(open: "", close: close, escapes: !raw, multiLine: triple)
    )
  }
}
