import Foundation

/// Finds a background terminal's first local URL in streamed output (the first 64 KiB, the first
/// match). Terminal escapes are removed first; a URL, or an escape, cut by a chunk is held until
/// the next chunk (or `finish()`) so a match is never taken short. `0.0.0.0` and `[::]` (every
/// address, as Python's `http.server` prints it) read as `localhost`.
struct TerminalURLScanner: Sendable {
  /// UTF-8 bytes fed, counting everything passed to `feed`, before the scanner gives up.
  static let limit = 64 * 1024

  /// A match was returned, or the cap was reached.
  private(set) var isDone = false

  /// The raw text after the last line end, scanned again with the next chunk.
  private(set) var carry = ""
  private var fed = 0

  private static let escapesPattern =
    #"\x{1B}\[[0-9;?]*[ -/]*[@-~]|\x{1B}\][^\x{07}\x{1B}]*(?:\x{07}|\x{1B}\\)"#
  private static let incompleteEscapePattern = #"\x{1B}(?:\[[0-9;?]*[ -/]*|\][^\x{07}\x{1B}]*\x{1B}?)?$"#
  private static let escapesRegex = try! NSRegularExpression(pattern: escapesPattern)
  private static let incompleteEscapeRegex = try! NSRegularExpression(
    pattern: incompleteEscapePattern)
  private static let addressRegex = try! NSRegularExpression(pattern: address)
  private static let address =
    #"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1?\])(?![\w-]|\.\w)(?::[0-9]{1,5})?(?:/[^\s"'<>)\]]*)?"#

  mutating func feed(_ text: String) -> String? {
    if isDone { return nil }
    var allowed = text
    let room = Self.limit - fed
    if text.utf8.count >= room {
      var bytes = 0
      var scalars = String.UnicodeScalarView()
      for scalar in text.unicodeScalars {
        let size = String(scalar).utf8.count
        if bytes + size > room { break }
        bytes += size
        scalars.append(scalar)
      }
      allowed = String(scalars)
    }
    fed += allowed.utf8.count
    let buffer = carry + allowed
    let (clean, held) = Self.clean(buffer)
    let found = Self.firstMatch(in: clean, atEndIsFinal: false, held: held)
    if let found {
      isDone = true
      carry = ""
      return found
    }
    // Scalars, not Characters: "\r\n" is one Character, which a search for "\n" would miss.
    let scalars = buffer.unicodeScalars
    if let end = scalars.lastIndex(where: { $0 == "\n" || $0 == "\r" }) {
      carry = String(scalars[scalars.index(after: end)...])
    } else {
      carry = buffer
    }
    if fed >= Self.limit {
      isDone = true
      carry = ""
    }
    return nil
  }

  /// The output ended: a match at the very end counts.
  mutating func finish() -> String? {
    if isDone { return nil }
    let (clean, _) = Self.clean(carry)
    carry = ""
    let found = Self.firstMatch(in: clean, atEndIsFinal: true, held: false)
    if found != nil { isDone = true }
    return found
  }

  /// The text without complete escapes, and whether an incomplete escape was cut off its end.
  private static func clean(_ text: String) -> (String, Bool) {
    let whole = NSRange(text.startIndex..., in: text)
    var out = escapesRegex.stringByReplacingMatches(in: text, range: whole, withTemplate: "")
    var held = false
    let outRange = NSRange(out.startIndex..., in: out)
    if let cut = incompleteEscapeRegex.firstMatch(in: out, range: outRange),
      let range = Range(cut.range, in: out)
    {
      out.removeSubrange(range)
      held = true
    }
    return (out, held)
  }

  private static func firstMatch(in text: String, atEndIsFinal: Bool, held: Bool) -> String? {
    let regex = addressRegex
    let whole = NSRange(text.startIndex..., in: text)
    guard let match = regex.firstMatch(in: text, range: whole),
      let range = Range(match.range, in: text)
    else { return nil }
    // A candidate that runs to the end of the text might continue in the next chunk.
    // That includes what could still extend it: a ":" or "." (or a partial port or host label) up
    // to the end of the text, with nothing that ends a URL after it.
    if !atEndIsFinal {
      let rest = text[range.upperBound...]
      if rest.allSatisfy({ $0.isLetter || $0.isNumber || ":.-_".contains($0) }) { return nil }
    }
    if held && range.upperBound == text.endIndex { return nil }
    var url = String(text[range])
    while let last = url.last, ".,;:".contains(last) { url.removeLast() }
    // The regex puts the host right after the scheme, so the first "://" is the host's.
    for any in ["://0.0.0.0", "://[::]"] {
      if let range = url.range(of: any) { url.replaceSubrange(range, with: "://localhost") }
    }
    return url
  }
}
