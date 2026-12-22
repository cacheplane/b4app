import Foundation

public enum PreviewText {
  static let invalid = WorkspaceError(.protocolInvalid, "Invalid conversation preview.")

  public static func safeTitle(_ value: String?) -> String? {
    guard let value, value.utf8.count <= 512 else { return nil }
    return excerpt(value)?.text
  }

  /// Only explicit message text reaches this boundary. Screen the whole string
  /// before clipping. This cannot identify every sensitive fact in free text.
  static func excerpt(_ value: String) -> ThreadPreview.Excerpt? {
    guard let clean = screened(value) else { return nil }
    var output = ""
    var bytes = 0
    for (i, ch) in clean.enumerated() {
      let width = String(ch).utf8.count
      if i >= 240 || bytes + width > 1024 {
        return output.isEmpty
          ? nil : .init(text: output.trimmingCharacters(in: .whitespaces), truncated: true)
      }
      output.append(ch)
      bytes += width
    }
    return .init(text: output, truncated: false)
  }

  /// The most characters `replyExcerpt` returns, its ellipsis included.
  public static let replyLimit = 280

  /// A reply's opening for the sidebar, cleaned and screened as `excerpt` is; nil when nothing readable
  /// is left or the text fails the screen. A cut one ends with "…" within `replyLimit`.
  public static func replyExcerpt(_ text: String) -> String? {
    guard let clean = screened(text) else { return nil }
    guard clean.count > replyLimit else { return clean }
    return clean.prefix(replyLimit - 1).trimmingCharacters(in: .whitespaces) + "…"
  }

  /// `value` on one line without control characters, or nil when nothing visible is left, it is too
  /// long to screen, or it looks like data or a secret.
  private static func screened(_ value: String) -> String? {
    guard !value.isEmpty, value.utf8.count <= 2 * 1024 * 1024 else { return nil }
    let filtered = value.unicodeScalars.filter { s in
      s.properties.isWhitespace || s.value == 0x200D
        || (!CharacterSet.controlCharacters.contains(s) && !s.properties.isBidiControl)
    }
    let clean = String(String.UnicodeScalarView(filtered)).split(whereSeparator: \.isWhitespace).joined(
      separator: " ")
    // Screen without invisible joiners, but preserve them in displayed emoji.
    let visible = clean.replacingOccurrences(of: "\u{200D}", with: "").trimmingCharacters(in: .whitespaces)
    guard !visible.isEmpty, !visible.hasPrefix("{"), !visible.hasPrefix("["),
      visible.range(
        of:
          #"(?i)(bearer\s+|--(?:password|api[-_]?key|token|secret|credential)\s+|-----BEGIN [^-\n]*PRIVATE KEY|(?:api[-_ ]?key|password|passwd|credential|secret|token|authorization|cookie)["']?\s*[:=]|(?:sk-|gh[pousr]_|github_pat_|xox[baprs]-|AKIA)[a-z0-9_-]{8,}|eyJ[\w-]{8,}\.[\w-]+\.|://[^/\s:]+:[^/\s]+@)"#,
        options: .regularExpression) == nil
    else { return nil }
    return clean
  }

  public static func pair(_ prompt: String, _ reply: String?) -> ThreadPreview.Result {
    guard let user = excerpt(prompt) else { return .unavailable }
    let answer = reply.flatMap(excerpt)
    guard reply == nil || answer != nil else { return .unavailable }
    let pair = ThreadPreview.Result.available(user: user, assistant: answer)
    guard let encoded = try? JSONCoding.encoder.encode(pair),
      encoded.count <= SessionPreviewBudget.maximumBytes
    else { return .unavailable }
    return pair
  }
}
