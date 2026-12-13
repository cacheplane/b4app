/// The languages a fence is coloured in. Any other fence is drawn plain.
public enum CodeLanguage: Sendable, Hashable {
  case swift, shell, json, typescript, python, rust, yaml

  /// The language a fence's info string names: its first word, in any case. Nil for a word this does
  /// not colour, or none.
  public init?(fenceInfo: String?) {
    guard let word = fenceInfo?.split(whereSeparator: \.isWhitespace).first?.lowercased() else { return nil }
    switch word {
    case "swift": self = .swift
    case "bash", "sh", "zsh", "shell", "console": self = .shell
    case "json", "jsonc": self = .json
    case "ts", "tsx", "typescript", "js", "jsx", "javascript", "mjs": self = .typescript
    case "py", "python": self = .python
    case "rs", "rust": self = .rust
    case "yaml", "yml": self = .yaml
    default: return nil
    }
  }
}
