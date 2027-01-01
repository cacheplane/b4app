import Foundation
import Testing

/// The apps' own sources as text, for the tests that hold a rule over all of them.
enum SourceScan {
  /// The checkout.
  static let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent()

  /// Every Swift file under a directory of the checkout, by its path from the root. A comment's line (`//`)
  /// is emptied, not removed, so the lines keep their numbers. A directory with no Swift file is an error, so
  /// that a rule never passes because nothing was read.
  static func code(in directory: String) throws -> [String: String] {
    let files = try #require(
      FileManager.default.enumerator(atPath: root.appendingPathComponent(directory).path))
    var code: [String: String] = [:]
    for case let file as String in files where file.hasSuffix(".swift") {
      let path = "\(directory)/\(file)"
      code[path] = try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
        .split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.drop(while: \.isWhitespace).hasPrefix("//") ? "" : $0 }
        .joined(separator: "\n")
    }
    try #require(!code.isEmpty, "No Swift files under \(directory)")
    return code
  }

  /// Each match's whole text, then its groups; a group that took no part is empty.
  /// `NSRegularExpression`, not `Regex`: Swift's `\b` takes `UserDefaults.standard` for one word, so
  /// `\bUserDefaults\b` misses it, and a `Regex` over every source line took over a minute in a debug build.
  static func matches(of pattern: String, in text: String) throws -> [[String]] {
    let expression = try NSRegularExpression(pattern: pattern, options: .anchorsMatchLines)
    return expression.matches(in: text, range: NSRange(text.startIndex..., in: text)).map { match in
      (0..<match.numberOfRanges).map { group in
        Range(match.range(at: group), in: text).map { String(text[$0]) } ?? ""
      }
    }
  }
}
