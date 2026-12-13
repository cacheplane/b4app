import Foundation

/// The colouring of one block as it streams. Lines that have ended (a newline follows them) are kept
/// with their result; a new text reuses them while they are unchanged and tokenizes from the first line
/// that is not, which for a reply still arriving is only its last, unfinished line. Owned by one view.
public final class CodeColouring {
  public let language: CodeLanguage
  /// How many lines have been tokenized, for tests.
  public private(set) var tokenizedLines = 0

  private var code = ""
  /// The kept lines that have ended: where each ends in `code` (UTF-8, after its newline) and its result.
  private var finished: [(end: Int, result: LineResult)] = []
  /// The spans of every line of `code`, the finished ones first.
  private var output: [[CodeSpan]] = []

  public init(language: CodeLanguage) { self.language = language }

  /// One span list per line of `code` (split on newlines; a trailing newline gives a last empty line).
  public func lines(of new: String) -> [[CodeSpan]] {
    let keep = keptLines(in: new)
    finished.removeLast(finished.count - keep)
    output.removeLast(output.count - keep)
    var state = finished.last?.result.end ?? .start
    let utf8 = new.utf8
    var start = utf8.index(utf8.startIndex, offsetBy: finished.last?.end ?? 0)
    var offset = finished.last?.end ?? 0
    while true {
      let newline = utf8[start...].firstIndex(of: UInt8(ascii: "\n"))
      let stop = newline ?? utf8.endIndex
      let result = CodeHighlighter.line(Substring(new[start..<stop]), language: language, from: state)
      tokenizedLines += 1
      output.append(result.spans)
      guard let newline else { break }
      offset += utf8.distance(from: start, to: newline) + 1
      finished.append((offset, result))
      state = result.end
      start = utf8.index(after: newline)
    }
    code = new
    return output
  }

  /// How many kept lines `new` still begins with, byte for byte.
  private func keptLines(in new: String) -> Int {
    guard let last = finished.last else { return 0 }
    let region = last.end
    if sameBytes(code, new, count: region) { return finished.count }
    var differs = 0
    for (x, y) in zip(code.utf8.prefix(region), new.utf8) {
      if x != y { break }
      differs += 1
    }
    return finished.firstIndex { $0.end > differs } ?? finished.count
  }

  /// Whether both texts hold `count` UTF-8 bytes and agree on them.
  private func sameBytes(_ a: String, _ b: String, count: Int) -> Bool {
    var a = a
    var b = b
    guard a.utf8.count >= count, b.utf8.count >= count else { return false }
    return a.withUTF8 { x in b.withUTF8 { y in memcmp(x.baseAddress!, y.baseAddress!, count) == 0 } }
  }
}
