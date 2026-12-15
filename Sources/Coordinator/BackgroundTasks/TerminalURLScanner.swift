import Foundation

/// Finds a background terminal's first local URL in streamed output (the first 64 KiB, the first
/// match). Terminal escapes are removed first; a URL, or an escape, cut by a chunk is held until
/// the next chunk (or `finish()`) so a match is never taken short. `0.0.0.0` reads as `localhost`.
struct TerminalURLScanner: Sendable {
  /// UTF-8 bytes fed, counting everything passed to `feed`, before the scanner gives up.
  static let limit = 64 * 1024

  /// A match was returned, or the cap was reached.
  private(set) var isDone = false

  private var carry = ""
  private var fed = 0

  private static let escapes = #"\x{1B}\[[0-9;?]*[ -/]*[@-~]|\x{1B}\][^\x{07}\x{1B}]*(?:\x{07}|\x{1B}\\)"#
  private static let incompleteEscape = #"\x{1B}(?:\[[0-9;?]*[ -/]*|\][^\x{07}\x{1B}]*\x{1B}?)?$"#
  private static let addressRegex = try! NSRegularExpression(pattern: address)
  private static let address =
    #"https?://(?:localhost|127\.0\.0\.1|0\.0\.0\.0|\[::1\])(?![\w-]|\.\w)(?::[0-9]{1,5})?(?:/[^\s"'<>)\]]*)?"#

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
    var out = replacing(escapes, in: text)
    var held = false
    if let cut = out.range(of: incompleteEscape, options: .regularExpression) {
      out.removeSubrange(cut)
      held = true
    }
    return (out, held)
  }

  private static func replacing(_ pattern: String, in text: String) -> String {
    text.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
  }

  private static func firstMatch(in text: String, atEndIsFinal: Bool, held: Bool) -> String? {
    let regex = addressRegex
    let whole = NSRange(text.startIndex..., in: text)
    guard let match = regex.firstMatch(in: text, range: whole),
      let range = Range(match.range, in: text)
    else { return nil }
    // A candidate that runs to the end of the text might continue in the next chunk.
    if range.upperBound == text.endIndex && !atEndIsFinal { return nil }
    if held && range.upperBound == text.endIndex { return nil }
    var url = String(text[range])
    while let last = url.last, ".,;:".contains(last) { url.removeLast() }
    if url.hasPrefix("http://0.0.0.0") || url.hasPrefix("https://0.0.0.0") {
      url = url.replacingOccurrences(of: "://0.0.0.0", with: "://localhost")
    }
    return url
  }
}
