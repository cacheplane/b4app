import Foundation

/// How the cards moved, from the harness's `fixture.card-motion`: every frame of the app's display link in
/// which one was drawn in another place, or from which the answers could be pressed or no longer could.
struct CardMotion {
  struct Frame {
    /// The app's own time, in seconds.
    let at: TimeInterval
    /// Since the frame before the last one: what is on screen as a frame begins was drawn in the frame
    /// before it, for that frame's time.
    let since: TimeInterval
    /// An answer could be pressed.
    let live: Bool
    /// Each card's top and bottom in the window, from the top down.
    let cards: [ClosedRange<Double>]

    /// The first card's.
    var height: Double? { heights.first }
    var heights: [Double] { cards.map { $0.upperBound - $0.lowerBound } }

    /// The cards are where they are in `other`, to half a point.
    func looksLike(_ other: Frame) -> Bool {
      cards.count == other.cards.count
        && zip(cards, other.cards).allSatisfy {
          abs($0.lowerBound - $1.lowerBound) < 0.5 && abs($0.upperBound - $1.upperBound) < 0.5
        }
    }
  }

  /// What a card's change of height looked like from under it.
  enum Look: Equatable {
    case eased
    case jumped(String)
    /// The app drew no frame for so long that an eased change would look like a jump too.
    case unseen
  }

  static let duration: TimeInterval = 0.32

  /// The place the cards had, then every frame that moved them.
  private(set) var frames: [Frame]

  init(log: String, after mark: TimeInterval) {
    let all = log.split(separator: "\n").compactMap { line -> Frame? in
      let parts = line.split(separator: " ")
      let times = parts.prefix(3).compactMap { Double($0) }
      guard times.count == 3, parts.count > 3 else { return nil }
      let cards = parts.dropFirst(4).compactMap { place -> ClosedRange<Double>? in
        let ends = place.split(separator: ":").compactMap { Double($0) }
        return ends.count == 2 && ends[0] <= ends[1] ? ends[0]...ends[1] : nil
      }
      return Frame(at: times[0] / 1000, since: times[2] / 1000, live: parts[3] == "live", cards: cards)
    }
    let first = all.lastIndex { $0.at <= mark } ?? 0
    frames = Array(all.dropFirst(first))
  }

  /// When a card last moved.
  var end: TimeInterval {
    Array(zip(frames, frames.dropFirst())).last { !$0.looksLike($1) }?.1.at ?? frames.first?.at ?? 0
  }

  /// When a card moved while an answer could be pressed: at no time. A list that comes back on the screen
  /// moves nothing.
  var movesUnderLiveAnswers: [String] {
    zip(frames, frames.dropFirst())
      .filter { $0.live && $1.live && !$0.cards.isEmpty && !$1.cards.isEmpty && !$0.looksLike($1) }
      .map { "\($1.at): \($0.cards) to \($1.cards)" }
  }

  /// The spaces between the cards, frame by frame.
  var gaps: [Double] {
    frames.flatMap { frame in zip(frame.cards, frame.cards.dropFirst()).map { $1.lowerBound - $0.upperBound }
    }
  }

  /// The space the first card ended with under it.
  var space: Double? {
    frames.last.flatMap { $0.cards.count > 1 ? $0.cards[1].lowerBound - $0.cards[0].upperBound : nil }
  }

  /// The heights the first card has had, in turn.
  var heights: [Double] {
    frames.compactMap(\.height).map { $0.rounded() }.reduce(into: []) { if $0.last != $1 { $0.append($1) } }
  }

  /// Only what followed the last frame in which the first card had the height it began to grow or shrink
  /// by `growth` from: the rows have come to their places before.
  func fromChange(by growth: Double) -> CardMotion {
    let from = (frames.last?.height ?? 0) - growth
    var part = self
    part.frames = Array(frames.dropFirst(frames.lastIndex { abs(($0.height ?? 0) - from) < 1 } ?? 0))
    return part
  }

  /// The inserted card can settle before the row it pushed down. Start when both the inserted card
  /// and the growing card's top have arrived. Keep every subsequent frame, including any jump below it.
  var afterTheRows: CardMotion {
    guard let final = frames.last, final.cards.count >= 2 else { return self }
    let settled = frames.firstIndex { frame in
      frame.cards.count == final.cards.count
        && abs(frame.cards[0].lowerBound - final.cards[0].lowerBound) < 0.5
        && abs(frame.cards[0].upperBound - final.cards[0].upperBound) < 0.5
        && abs(frame.cards[1].lowerBound - final.cards[1].lowerBound) < 0.5
    }
    var part = self
    part.frames = Array(frames.dropFirst(settled ?? 0))
    return part
  }

  /// How far the top of card `index` went, from the top down.
  func way(ofCard index: Int) -> Double {
    guard let from = frames.first?.cards, let to = frames.last?.cards, from.count > index, to.count > index
    else { return 0 }
    return to[index].lowerBound - from[index].lowerBound
  }

  /// How the top of a card, the second one, went from its place to one `growth` further down (up, for a
  /// negative one).
  /// A frame may take it 14 pt. One the app was late with may take it as far as the easing goes in that
  /// long, and says nothing once that is most of the way.
  func look(ofCard index: Int = 1, growth: Double, duration: TimeInterval = CardMotion.duration) -> Look {
    let tops = frames.map { $0.cards.count > index ? $0.cards[index].lowerBound : .nan }
    guard let from = tops.first, let to = tops.last, abs(to - from - growth) < 1 else {
      return .jumped("The next card went from \(tops.first ?? .nan) to \(tops.last ?? .nan)")
    }
    var late = false
    for (index, frame) in frames.enumerated().dropFirst() {
      let step = abs(tops[index] - tops[index - 1])
      let share = Self.eased(frame.since / duration)
      if step > max(14, abs(growth) * share + 1) {
        return .jumped("A step of \(step) pt \(Int(frame.since * 1000)) ms after the frame before the last")
      }
      if step > 1, share > 0.75 { late = true }
    }
    return late ? .unseen : .eased
  }

  /// SwiftUI's ease-out, the curve (0, 0), (0.58, 1): how much of the way is gone at a share of the time.
  private static func eased(_ time: Double) -> Double {
    guard time < 1 else { return 1 }
    var low = 0.0
    var high = 1.0
    for _ in 0..<30 {
      let t = (low + high) / 2
      if 3 * (1 - t) * t * t * 0.58 + t * t * t < time { low = t } else { high = t }
    }
    return 3 * (1 - low) * low * low + low * low * low
  }
}
