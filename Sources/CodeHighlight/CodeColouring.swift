import Foundation

/// The colouring of one block as it streams. Lines that have ended (a newline follows them) are kept
/// with their result; a new text reuses them while they are unchanged and tokenizes from the first line
/// that is not. While the block is open its last line is still arriving and is left plain, so a reply
/// still arriving colours each line once, when its newline comes, and never again (D-292). Owned by one
/// view.
public final class CodeColouring {
  /// A line longer than this, in UTF-8 bytes, is drawn plain, and the line after it starts from the
  /// state before it (VS Code's `editor.maxTokenizationLineLength` default).
  public static let lineLimit = 20_000

  /// Nil for a block drawn plain: its lines are kept and split the same way, with no spans.
  public let language: CodeLanguage?
  /// This colouring's cut-off: `lineLimit` unless a test asks for another.
  public let limit: Int
  /// How many lines have been tokenized, for tests.
  public private(set) var tokenizedLines = 0
  /// How many ended lines the last `lines(of:open:)` kept from the call before it, unchanged.
  public private(set) var keptLines = 0

  private var code = ""
  /// The kept lines that have ended: where each ends in `code` (UTF-8, after its newline) and its result.
  private var finished: [(end: Int, result: LineResult)] = []
  /// The spans of every line of `code`, the finished ones first.
  private var output: [[CodeSpan]] = []
  /// How far `code` is known to hold no newline after its last finished line (UTF-8): an open line's
  /// next newline is looked for from here, not from its start.
  private var searched = 0

  public init(language: CodeLanguage?, lineLimit: Int = CodeColouring.lineLimit) {
    self.language = language
    limit = lineLimit
  }

  /// The UTF-8 offset where ended line `index` ends in the last text, after its newline.
  public func end(ofLine index: Int) -> Int { finished[index].end }

  /// One span list per line of `new` (split on newlines; a trailing newline gives a last empty line).
  /// `open`: the block is still arriving, so its last line, the one no newline ends, has no spans.
  public func lines(of new: String, open: Bool = false) -> [[CodeSpan]] {
    let kept = kept(in: new)
    keptLines = kept.lines
    finished.removeLast(finished.count - kept.lines)
    output.removeLast(output.count - kept.lines)
    var state = finished.last?.result.end ?? .start
    let utf8 = new.utf8
    var offset = finished.last?.end ?? 0
    var start = utf8.index(utf8.startIndex, offsetBy: offset)
    var from = utf8.index(utf8.startIndex, offsetBy: max(kept.searched, offset))
    while true {
      let newline = utf8[from...].firstIndex(of: UInt8(ascii: "\n"))
      guard let newline else {
        output.append(
          open ? [] : colour(Substring(new[start...]), bytes: utf8.count - offset, from: state).spans)
        break
      }
      let length = utf8.distance(from: start, to: newline)
      let result = colour(Substring(new[start..<newline]), bytes: length, from: state)
      output.append(result.spans)
      offset += length + 1
      finished.append((offset, result))
      state = result.end
      start = utf8.index(after: newline)
      from = start
    }
    searched = utf8.count
    code = new
    return output
  }

  /// One line's result, or none past `limit` or with no language: plain, and the state carried through.
  private func colour(_ text: Substring, bytes: Int, from state: LineState) -> LineResult {
    guard let language, bytes <= limit else { return LineResult(spans: [], end: state) }
    tokenizedLines += 1
    return CodeHighlighter.line(text, language: language, from: state)
  }

  /// How many kept lines `new` still begins with, byte for byte, and how far it is known to hold no
  /// newline after them (zero when that is not known).
  private func kept(in new: String) -> (lines: Int, searched: Int) {
    let region = max(finished.last?.end ?? 0, searched)
    guard region > 0 else { return (0, 0) }
    if sameBytes(code, new, count: region) { return (finished.count, searched) }
    let ended = min(finished.last?.end ?? 0, region)
    var differs = 0
    for (x, y) in zip(code.utf8.prefix(ended), new.utf8) {
      if x != y { break }
      differs += 1
    }
    return (finished.firstIndex { $0.end > differs } ?? finished.count, 0)
  }

  /// Whether both texts hold `count` UTF-8 bytes and agree on them.
  private func sameBytes(_ a: String, _ b: String, count: Int) -> Bool {
    var a = a
    var b = b
    guard a.utf8.count >= count, b.utf8.count >= count else { return false }
    return a.withUTF8 { x in b.withUTF8 { y in memcmp(x.baseAddress!, y.baseAddress!, count) == 0 } }
  }
}
