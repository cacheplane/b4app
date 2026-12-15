import CodeHighlight
import Foundation
import Testing

/// Colouring's cost grows linearly with the code, streamed or whole. Each test runs a workload of
/// size n and of size 16n, five rounds interleaved, and compares the fastest of each: linear work gives
/// a ratio of about 16 and quadratic work about 256, so `long < short * 64` holds with room for noise
/// and fails on quadratic work. Time is the calling thread's CPU time. No absolute bound is asserted.
/// The one-line tests lift `CodeColouring.lineLimit`, so they time the lexer on a line longer than it.
///
/// Run only when `B4APP_TIMING` is set, alone in a process (CI's Test step does, with
/// `ParserTimingTests`). `B4APP_TIMING_DIR=<dir>` also writes each test's numbers to
/// `<dir>/colouring-timing-<test>.json`.
@Suite(.serialized, .enabled(if: ProcessInfo.processInfo.environment["B4APP_TIMING"] != nil))
struct CodeColouringTimingTests {
  private static let line = #"    let value = items.map { "\($0.name)" }.count + 42 // keep the total"#

  @Test func aLongBlockStreamedLineByLineIsLinear() throws {
    try expectLinear("block-lines", n: 500) { lines in
      stream(pieces: lines) { _ in Self.line + "\n" }
    }
  }

  @Test func aLongBlockStreamedInPiecesIsLinear() throws {
    let text = String(repeating: Self.line + "\n", count: 300)
    let pieces = stride(from: 0, to: text.utf8.count, by: 7).map { start in
      let bytes = Array(text.utf8)[start..<min(start + 7, text.utf8.count)]
      return String(decoding: bytes, as: UTF8.self)
    }
    try expectLinear("block-pieces", n: pieces.count / 16) { count in
      stream(pieces: count) { pieces[$0 % pieces.count] }
    }
  }

  /// Minified JSON on one line, coloured once.
  @Test func oneLongLineIsLinear() throws {
    try expectLinear("one-line", n: 2_000) { pairs in
      let text =
        "{" + (0..<pairs).map { #""key\#($0)": \#($0), "s\#($0)": "v""# }.joined(separator: ", ") + "}"
      return (CodeColouring(language: .json, lineLimit: .max).lines(of: text), text, .json)
    }
  }

  /// A shell line whose double-quoted string holds many `${` that never close, coloured once.
  @Test func aShellStringFullOfUnclosedBracesIsLinear() throws {
    try expectLinear("shell-unclosed-braces", n: 2_000) { count in
      let text = "echo \"" + String(repeating: "${x ", count: count) + "\""
      return (CodeColouring(language: .shell, lineLimit: .max).lines(of: text), text, .shell)
    }
  }

  /// A shell line whose double-quoted string holds many variables, coloured once.
  @Test func aShellStringFullOfVariablesIsLinear() throws {
    try expectLinear("shell-variables", n: 2_000) { count in
      let text = "echo \"" + String(repeating: "$X ", count: count) + "\""
      return (CodeColouring(language: .shell, lineLimit: .max).lines(of: text), text, .shell)
    }
  }
}

private func threadTime() -> UInt64 { clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID) }

/// Runs `work` at `n` and at `16 * n`, five rounds interleaved, and expects the fastest long run to
/// take less than 64 times the fastest short one; the long run's colouring must equal a fresh one.
private func expectLinear(
  _ name: String, n: Int, sourceLocation: SourceLocation = #_sourceLocation,
  _ work: (Int) -> (lines: [[CodeSpan]], text: String, language: CodeLanguage)
) throws {
  var short = UInt64.max
  var long = UInt64.max
  var last: (lines: [[CodeSpan]], text: String, language: CodeLanguage)?
  for _ in 0..<5 {
    for size in [n, 16 * n] {
      let start = threadTime()
      let result = work(size)
      let elapsed = threadTime() - start
      if size == n {
        short = min(short, elapsed)
      } else {
        long = min(long, elapsed)
        last = result
      }
    }
  }
  let ratio = Double(long) / Double(max(short, 1))
  #expect(
    long < short * 64, "\(name): 16n took \(ratio)x n (n \(short) ns, 16n \(long) ns)",
    sourceLocation: sourceLocation)
  let final = try #require(last, sourceLocation: sourceLocation)
  // Compared outside `#expect`, which would describe both arrays of a long run.
  let same = final.lines == CodeColouring(language: final.language, lineLimit: .max).lines(of: final.text)
  #expect(same, "\(name): the streamed colouring", sourceLocation: sourceLocation)
  if let directory = ProcessInfo.processInfo.environment["B4APP_TIMING_DIR"] {
    let numbers: [String: Double] = [
      "n": Double(n), "shortMs": Double(short) / 1e6, "longMs": Double(long) / 1e6, "ratio": ratio,
    ]
    try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
    try JSONSerialization.data(withJSONObject: numbers, options: [.sortedKeys, .prettyPrinted])
      .write(to: URL(fileURLWithPath: "\(directory)/colouring-timing-\(name).json"))
  }
}

/// A Swift block streamed in `count` pieces into an open fence, coloured after each, as a reply's fence is. Each result is
/// let go at once, as `CodeFence` does, so the colouring's own array is not copied on the next push.
private func stream(
  pieces count: Int, piece: (Int) -> String
) -> (
  lines: [[CodeSpan]], text: String, language: CodeLanguage
) {
  let colouring = CodeColouring(language: .swift)
  var text = ""
  for index in 0..<count {
    text += piece(index)
    _ = colouring.lines(of: text, open: true)
  }
  // The fence closes: its last line is coloured.
  return (colouring.lines(of: text), text, .swift)
}
