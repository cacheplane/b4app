import SwiftUI

/// Rows that close before they go. SwiftUI leaves a removed view out of its stack's layout at once, whatever its
/// transition, so everything around it would jump: here a row that has gone is still drawn, as it last was, until
/// it has closed. Asked as the rows are drawn (`redraws(asTheyGo:ended:)` draws them again without it).
final class ClosingRows<Row: Identifiable> where Row.ID: Sendable {
  struct Kept: Identifiable {
    var row: Row
    var closes = false
    var id: Row.ID { row.id }
  }

  private var shown: [Kept] = []
  private var goneAt: [Row.ID: Date] = [:]
  /// What the rows belong to: another list's never close in this one.
  private var list: String?

  /// When the last of them has closed.
  var until: Date? { goneAt.values.max() }

  /// `rows`, with those that have just gone where they stood. `animates`: whether the ones that go now close.
  func kept(_ rows: [Row], of list: String = "", animates: Bool, now: Date = .now) -> [Kept] {
    if list != self.list { (self.list, shown, goneAt) = (list, [], [:]) }
    var result = rows.map { Kept(row: $0) }
    let present = Set(rows.map(\.id))
    goneAt = goneAt.filter { !present.contains($0.key) && $0.value > now }
    var before: Row.ID?
    for old in shown {
      defer { before = old.id }
      if present.contains(old.id) { continue }
      if !old.closes, animates { goneAt[old.id] = now.addingTimeInterval(CardMotion.stands) }
      guard goneAt[old.id] != nil else { continue }
      let at = before.flatMap { before in result.firstIndex { $0.id == before } }.map { $0 + 1 } ?? 0
      result.insert(Kept(row: old.row, closes: true), at: at)
    }
    shown = result
    return result
  }
}

extension View {
  /// This row is closing, or has come back.
  func closes(_ closes: Bool, to edge: VerticalEdge, reduceMotion: Bool) -> some View {
    opacity(closes ? 0 : 1)
      .animation(CardMotion.fading, value: closes)
      .modifier(CardReveal(fraction: closes ? 0 : 1, edge: edge))
      .animation(CardMotion.moving(reduceMotion), value: closes)
      .allowsHitTesting(!closes)
      .accessibilityHidden(closes)
  }

  /// Sets `ended` once the rows that go have closed, so the view that reads it is drawn again without them.
  func redraws<Row>(asTheyGo rows: ClosingRows<Row>, ended: Binding<Date?>) -> some View {
    task(id: rows.until) {
      guard let until = rows.until else { return }
      try? await Task.sleep(for: .seconds(max(0, until.timeIntervalSinceNow) + 0.01))
      if !Task.isCancelled { ended.wrappedValue = until }
    }
  }
}
