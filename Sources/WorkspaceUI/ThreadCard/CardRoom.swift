import SwiftUI

/// How tall the Mac thread's card may be before it scrolls.
nonisolated enum CardHeight {
  /// What the transcript keeps over a card that asks.
  static let transcriptLeast: CGFloat = 120
  /// Before the column has been measured.
  static let unmeasured: CGFloat = 240

  /// While it only shows work: half of what the transcript and the card have between them.
  static func working(room: CGFloat) -> CGFloat {
    max(2 * CardMetrics.vertical + 2 * CardMetrics.row, (room / 2).rounded(.down))
  }

  /// While it waits for the owner: all of it but what the transcript keeps.
  static func asking(room: CGFloat) -> CGFloat {
    max(working(room: room), room - transcriptLeast)
  }
}

/// The card's caps in one thread's column, from the heights of the column and of the field. Neither changes as the
/// card moves, so the caps do not either.
@MainActor @Observable final class CardRoom {
  /// Nil until the column has been laid out.
  private(set) var working: CGFloat?
  private(set) var asking: CGFloat?
  @ObservationIgnored private var column: CGFloat?
  @ObservationIgnored private var field: CGFloat?

  func measured(column: CGFloat) {
    self.column = column
    settle()
  }

  func measured(field: CGFloat) {
    self.field = field
    settle()
  }

  private func settle() {
    guard let column, let field else { return }
    let room = column - field - LLA.Space.s
    let (working, asking) = (CardHeight.working(room: room), CardHeight.asking(room: room))
    if working != self.working { self.working = working }
    if asking != self.asking { self.asking = asking }
  }
}

extension EnvironmentValues {
  /// The Mac thread's column's.
  @Entry var cardRoom: CardRoom?
  /// The Mac thread's, for its transcript and its card. Nil elsewhere.
  @Entry var threadOrders: ThreadOrderMemo?
}
