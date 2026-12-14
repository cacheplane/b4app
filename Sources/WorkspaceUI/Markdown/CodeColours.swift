import CodeHighlight
import SwiftUI

/// A fence's code as coloured text, from its lines' spans: the text is the code's exactly, in the code
/// ink, with each span's scalars in its role's colour.
enum CodeColours {
  static func colour(_ role: CodeRole) -> Color {
    switch role {
    case .keyword: LLA.Color.codeKeyword
    case .type: LLA.Color.codeType
    case .string: LLA.Color.codeString
    case .number: LLA.Color.codeNumber
    case .comment: LLA.Color.codeComment
    }
  }

  /// `lines` holds one span list per line of `code` (split on newlines), offsets in Unicode scalars from
  /// each line's start, in order. One cursor walks the code forward, so this is linear in its length.
  static func attributed(_ code: Substring, lines: ArraySlice<[CodeSpan]>) -> AttributedString {
    let scalars = code.unicodeScalars
    var text = AttributedString()
    var cursor = scalars.startIndex
    var offset = 0
    var lineStart = 0
    /// Appends the code from the cursor to `target` (a scalar offset) in `colour`.
    func take(to target: Int, _ colour: Color) {
      let start = cursor
      while offset < target, cursor < scalars.endIndex {
        cursor = scalars.index(after: cursor)
        offset += 1
      }
      guard start < cursor else { return }
      var piece = AttributedString(Substring(scalars[start..<cursor]))
      piece.foregroundColor = colour
      text.append(piece)
    }
    for (number, spans) in lines.enumerated() {
      if number > 0 {
        // The rest of the last line and its newline, in the ink.
        var end = cursor
        var endOffset = offset
        while end < scalars.endIndex, scalars[end] != "\n" {
          end = scalars.index(after: end)
          endOffset += 1
        }
        take(to: endOffset + 1, LLA.Color.codeFg)
        lineStart = offset
      }
      for span in spans {
        take(to: lineStart + span.range.lowerBound, LLA.Color.codeFg)
        take(to: lineStart + span.range.upperBound, colour(span.role))
      }
    }
    take(to: Int.max, LLA.Color.codeFg)
    return text
  }
}
