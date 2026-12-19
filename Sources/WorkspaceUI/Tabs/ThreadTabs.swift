import Foundation

/// The iPhone's open threads as tabs, kept on this device and never synced. A tab is `opened` when the
/// owner went to the thread and `poppedIn` when it appeared because it needs the owner; a popped-in tab
/// goes away once it no longer needs them (unless it is on screen), an opened one stays until closed.
struct ThreadTabs: Codable, Equatable {
  static let key = "threadTabs"

  enum Origin: String, Codable { case opened, poppedIn }
  enum Side { case left, right }

  struct Tab: Codable, Equatable {
    var id: String
    var origin: Origin
  }

  private(set) var tabs: [Tab] = []
  /// The tab on screen, or the last one on screen while the list or new-thread composer shows.
  private(set) var current: String?
  /// Whether `current` is on screen (false on the list / new-thread composer).
  private(set) var onScreen = false
  /// Threads whose tab the owner closed while they needed them: they do not pop in again until they
  /// stop needing the owner (`sync` forgets them then) or the owner opens them.
  private(set) var dismissed: Set<String> = []

  init() {}

  private enum CodingKeys: String, CodingKey { case tabs, current, onScreen, dismissed }

  init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    tabs = try container.decode([Tab].self, forKey: .tabs)
    current = try container.decodeIfPresent(String.self, forKey: .current)
    onScreen = try container.decode(Bool.self, forKey: .onScreen)
    dismissed = try container.decodeIfPresent(Set<String>.self, forKey: .dismissed) ?? []
  }

  var ids: [String] { tabs.map(\.id) }

  /// One place in the strip: another tab, or the thread on screen (expanded, so the owner sees
  /// where they are; the Codex async questions design, amending D-288).
  enum StripEntry: Equatable, Identifiable {
    case tab(String)
    case current(String)

    var id: String {
      switch self {
      case .tab(let id), .current(let id): id
      }
    }
  }

  /// Every tab in order, the one on screen marked; all plain while the list or new-thread composer shows.
  var stripEntries: [StripEntry] {
    tabs.map { onScreen && $0.id == current ? .current($0.id) : .tab($0.id) }
  }

  /// The strip shows with any tab in it (the thread on screen alone included) or an alert. In the
  /// new-thread composer nothing is current, so it needs another tab, as before.
  static func showsStrip(entries: [StripEntry], alerts: Int) -> Bool { !entries.isEmpty || alerts > 0 }

  func neighbour(of id: String, _ side: Side) -> String? {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
    let next = side == .left ? index - 1 : index + 1
    return tabs.indices.contains(next) ? tabs[next].id : nil
  }

  func isFirst(_ id: String) -> Bool { tabs.first?.id == id }

  /// An explicit open (list, search, notification, widget, new thread): the thread is a tab, right of
  /// the current one when new, and on screen.
  mutating func open(_ id: String) {
    dismissed.remove(id)
    if let index = tabs.firstIndex(where: { $0.id == id }) {
      tabs[index].origin = .opened
    } else {
      tabs.insert(Tab(id: id, origin: .opened), at: insertionIndex)
    }
    current = id
    onScreen = true
  }

  /// A swipe or strip tap: the tab is on screen and keeps its origin.
  mutating func land(on id: String) {
    guard tabs.contains(where: { $0.id == id }) else { return }
    current = id
    onScreen = true
  }

  /// The list or new-thread composer is showing; the current tab stays as the anchor.
  mutating func leaveToList() { onScreen = false }

  /// Put approvals and replies first, in list order, without changing the selected thread or
  /// promoting a temporary tab. A dismissed request stays out until it stops needing the owner.
  mutating func sync(needingYou: [String], existing: Set<String>, archived: Set<String>) {
    let needing = Set(needingYou)
    let shown = onScreen ? current : nil
    tabs.removeAll { tab in
      if !existing.contains(tab.id) { return true }
      if tab.id == shown { return false }
      if archived.contains(tab.id) { return true }
      return tab.origin == .poppedIn && !needing.contains(tab.id)
    }
    if let current, !tabs.contains(where: { $0.id == current }) {
      self.current = nil
      onScreen = false
    }
    dismissed.formIntersection(needing.intersection(existing))
    let alerts = Dictionary(
      tabs.filter { needing.contains($0.id) }.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
    var included = dismissed
    let leading = needingYou.compactMap { id -> Tab? in
      guard existing.contains(id), !archived.contains(id), included.insert(id).inserted else { return nil }
      return alerts[id] ?? Tab(id: id, origin: .poppedIn)
    }
    tabs = leading + tabs.filter { !included.contains($0.id) }
  }

  /// Closes `id`; returns the tab to land on when it was the one on screen (the right neighbour, else
  /// the left), nil for the list.
  @discardableResult
  mutating func close(_ id: String) -> String? {
    guard let index = tabs.firstIndex(where: { $0.id == id }) else { return nil }
    let wasShown = onScreen && current == id
    let landing = neighbour(of: id, .right) ?? neighbour(of: id, .left)
    tabs.remove(at: index)
    dismissed.insert(id)
    guard current == id else { return nil }
    current = wasShown ? landing : nil
    onScreen = wasShown && landing != nil
    return wasShown ? landing : nil
  }

  /// Keeps only `id`, which becomes the current tab.
  mutating func closeOthers(keeping id: String) {
    dismissed.formUnion(ids.filter { $0 != id })
    tabs.removeAll { $0.id != id }
    current = tabs.isEmpty ? nil : id
    if tabs.isEmpty { onScreen = false }
  }

  private var insertionIndex: Int {
    guard let current, let index = tabs.firstIndex(where: { $0.id == current }) else {
      return tabs.count
    }
    return index + 1
  }

  /// The stored tabs; none when there are none or they cannot be read.
  static func load(from preferences: any LocalPreferences) -> Self {
    guard let data = preferences.data(forKey: key),
      let tabs = try? JSONDecoder().decode(Self.self, from: data)
    else { return Self() }
    return tabs
  }

  func save(to preferences: any LocalPreferences) {
    preferences.set(try? JSONEncoder().encode(self), forKey: Self.key)
  }
}
