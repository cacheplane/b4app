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

  /// The tabs other than the current one, in order, and where the current one sits among them (the
  /// strip's gap index; nil when no current tab is on screen).
  var others: (tabs: [Tab], gap: Int?) {
    guard onScreen, let current, let index = tabs.firstIndex(where: { $0.id == current }) else {
      return (tabs, nil)
    }
    var rest = tabs
    rest.remove(at: index)
    return (rest, index)
  }

  /// One place in the strip: another tab, or the thread on screen (drawn filled, so the owner sees
  /// where they are; the Codex async questions design, amending D-288).
  enum StripEntry: Equatable {
    case tab(String)
    case current(String)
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

  /// Adds a tab for each thread that needs the owner, as one block right of the current tab (at the end
  /// with none), in the order given; drops popped-in tabs that no longer need them and archived tabs
  /// (both unless current and on screen) and tabs whose thread no longer exists. A thread whose tab the
  /// owner closed stays closed while it goes on needing them.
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
    let known = Set(ids).union(dismissed)
    var added: [Tab] = []
    for id in needingYou where existing.contains(id) && !archived.contains(id) {
      if !known.contains(id), !added.contains(where: { $0.id == id }) {
        added.append(Tab(id: id, origin: .poppedIn))
      }
    }
    tabs.insert(contentsOf: added, at: insertionIndex)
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
