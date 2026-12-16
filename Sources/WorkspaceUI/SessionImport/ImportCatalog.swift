#if os(macOS)
  import Foundation
  import WorkspaceProtocol

  extension Connection {
    var importRemedy: String? {
      guard kind.usesHarnessControls, ownerDeviceId == nil, b4Mode == nil, !isProtocolReadOnly else {
        return "Use a local Codex or Claude Code connection."
      }
      guard enabled else { return "Enable this connection in Settings." }
      guard status != .incompatible else { return "Update the runtime and check this connection." }
      guard let nativeScope, !nativeScope.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
        ![.required, .error, .authenticating].contains(authStatus)
      else {
        return "Sign in and check this connection."
      }
      return nil
    }

    var importLabel: String { PreviewText.safeTitle(label) ?? "Local connection" }
    var providerName: String {
      switch kind {
      case .codex: "Codex"
      case .claude: "Claude Code"
      case .b4: "B4"
      case .agentProtocol: "Agent Protocol"
      }
    }

    func matchesImportSource(_ other: Connection?) -> Bool {
      guard let other, other.importRemedy == nil else { return false }
      return id == other.id && kind == other.kind && profileRevision == other.profileRevision
        && nativeScope == other.nativeScope && target == other.target && label == other.label
    }
  }

  struct ImportKey: Hashable, Sendable {
    let connectionID: String
    let nativeID: String
  }

  /// Use byte identity even for paths whose Unicode spellings compare equal in Swift.
  struct ImportFolder: Hashable, Sendable {
    let path: String?
    static func == (lhs: Self, rhs: Self) -> Bool {
      switch (lhs.path, rhs.path) {
      case (nil, nil): true
      case (.some(let l), .some(let r)): l.utf8.elementsEqual(r.utf8)
      default: false
      }
    }
    func hash(into hasher: inout Hasher) { if let path { for byte in path.utf8 { hasher.combine(byte) } } }
    var leaf: String {
      path?.split(separator: "/").last.map(String.init) ?? (path == nil ? "Missing folder" : "/")
    }
  }

  struct ImportRow: Identifiable, Equatable, Sendable {
    let id: ImportKey
    let source: Connection
    let folder: ImportFolder
    let nativeTitle: String?
    let title: String
    let updated: Date?
    var state: SessionCandidate.State
    var owner: String?
    let primary: FuzzyMatch.Text
    let aliases: [FuzzyMatch.Text]

    static func rows(
      _ items: [SessionCandidate], source: Connection, label: String? = nil, calendar: Calendar = .current,
      now: Date = Date()
    ) -> [Self] {
      Dictionary(grouping: items, by: \.nativeSessionId).compactMap { id, copies in
        guard let item = copies.first else { return nil }
        let ambiguous = copies.contains {
          $0 != item || !($0.workingDirectory ?? "").utf8.elementsEqual((item.workingDirectory ?? "").utf8)
        }
        let folder = ImportFolder(path: ambiguous ? nil : item.workingDirectory)
        let name = ambiguous || item.name == id ? nil : PreviewText.safeTitle(item.name)
        let time = copies.compactMap(\.updatedAt).compactMap {
          Timestamp.date(from: $0) ?? (try? Date.ISO8601FormatStyle().parse($0))
        }.max()
        let stamp =
          time.map { date in
            let today = calendar.isDate(date, inSameDayAs: now)
            let format = Date.FormatStyle(
              date: today ? .omitted : .abbreviated, time: .shortened, calendar: calendar,
              timeZone: calendar.timeZone)
            return " · " + date.formatted(format)
          } ?? ""
        let title = name ?? folder.leaf + stamp
        let state: SessionCandidate.State =
          ambiguous
          ? .ambiguous
          : (item.state == .candidate && folder.path?.hasPrefix("/") != true ? .missingFolder : item.state)
        return ImportRow(
          id: ImportKey(connectionID: source.id, nativeID: id), source: source, folder: folder,
          nativeTitle: name, title: title, updated: time, state: state,
          owner: [.owned, .archivedOwner].contains(state) ? item.ownerThreadId : nil,
          primary: .init(title),
          aliases: [folder.path ?? "", source.providerName, label ?? source.importLabel].map(
            FuzzyMatch.Text.init))
      }
    }

    func day(calendar: Calendar = .current, now: Date = Date()) -> String {
      guard let updated else { return "Unknown" }
      if calendar.isDate(updated, inSameDayAs: now) { return "Today" }
      if let yesterday = calendar.date(byAdding: .day, value: -1, to: now),
        calendar.isDate(updated, inSameDayAs: yesterday)
      {
        return "Yesterday"
      }
      return "Earlier"
    }

    var status: String {
      switch state {
      case .candidate: ""
      case .ambiguous: "Conflicting records"
      case .missingFolder: "Missing folder"
      case .busy: "In use"
      case .owned: "In b4app"
      case .archivedOwner: "Archived"
      case .deletedOwner: "Deleted"
      }
    }
  }

  struct ImportCatalog {
    /// A profile label must distinguish connections even if sanitization
    /// omitted two labels. Never derive the qualifier from an auth scope.
    static func labels(_ sources: [Connection]) -> [String: String] {
      let groups = Dictionary(grouping: sources) { [$0.kind.rawValue, $0.importLabel] }
      var result: [String: String] = [:]
      for group in groups.values {
        for (index, source) in group.sorted(by: { $0.id < $1.id }).enumerated() {
          result[source.id] = group.count == 1 ? source.importLabel : "\(source.importLabel) \(index+1)"
        }
      }
      return result
    }

    let all: [ImportRow]
    let folderNames: [ImportFolder: String]

    init(_ rows: [ImportRow]) {
      all = rows.sorted { l, r in
        if l.updated != r.updated { return (l.updated ?? .distantPast) > (r.updated ?? .distantPast) }
        return (l.id.connectionID, l.id.nativeID) < (r.id.connectionID, r.id.nativeID)
      }
      let folders = Set(rows.map(\.folder))
      let components = folders.compactMap(\.path).map { $0.split(separator: "/") }
      var names: [ImportFolder: String] = [:]
      for folder in folders {
        guard let path = folder.path, path != "/" else { names[folder] = folder.leaf; continue }
        let parts = path.split(separator: "/")
        var depth = 1
        while depth <= parts.count
          && components.lazy.filter({ $0.suffix(depth) == parts.suffix(depth) }).prefix(2).count > 1
        { depth += 1 }
        names[folder] = depth > parts.count ? path : parts.suffix(depth).joined(separator: "/")
      }
      folderNames = names
    }

    static func resume(_ query: String) -> (ConnectionKind, String)? {
      if let match = query.wholeMatch(of: /codex resume ([A-Za-z0-9_-]{1,256})/) {
        return (.codex, String(match.1))
      }
      if let match = query.wholeMatch(of: /claude --resume ([A-Za-z0-9_-]{1,256})/) {
        return (.claude, String(match.1))
      }
      return nil
    }

    func matches(_ text: String) -> [ImportRow] {
      guard text.utf8.count <= 512, !text.contains(where: \.isNewline) else { return [] }
      let query = text.trimmingCharacters(in: .whitespaces)
      if query.isEmpty { return all }
      if let (kind, id) = Self.resume(query) {
        return all.filter { $0.source.kind == kind && $0.id.nativeID == id }
      }
      if query.hasPrefix("codex resume ") || query.hasPrefix("claude --resume ") {
        return []
      }
      let exact = all.filter { $0.id.nativeID == query }
      if !exact.isEmpty { return exact }
      if query.hasPrefix("-") { return [] }
      let terms = FuzzyMatch.terms(query)
      var ranked: [(index: Int, direct: Bool, score: Int)] = []
      for (index, row) in all.enumerated() {
        guard let hit = FuzzyMatch.match(terms, title: row.primary, also: row.aliases, positions: false)
        else { continue }
        let direct =
          row.title.localizedCaseInsensitiveContains(query)
          || row.folder.path?.localizedCaseInsensitiveContains(query) == true
        ranked.append((index, direct, hit.score))
      }
      return ranked.sorted { l, r in
        if l.direct != r.direct { return l.direct }
        return l.score != r.score ? l.score > r.score : l.index < r.index
      }.map { all[$0.index] }
    }
  }
#endif
