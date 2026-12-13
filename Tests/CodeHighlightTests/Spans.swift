import CodeHighlight

/// Each span as "text:role", in order: the offset contract every language test reads through.
func apply(_ spans: [CodeSpan], to line: String) -> [String] {
  let scalars = Array(line.unicodeScalars)
  return spans.map { span in
    var text = String.UnicodeScalarView()
    text.append(contentsOf: scalars[span.range])
    return "\(String(text)):\(span.role)"
  }
}

/// The spans of one line, coloured from `state`.
func roles(_ line: String, _ language: CodeLanguage, from state: LineState = .start) -> [String] {
  apply(CodeHighlighter.line(Substring(line), language: language, from: state).spans, to: line)
}

/// The state one line ends in.
func end(_ line: String, _ language: CodeLanguage, from state: LineState = .start) -> LineState {
  CodeHighlighter.line(Substring(line), language: language, from: state).end
}
