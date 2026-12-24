import SwiftUI
import UIKit

/// Where the phone's cards are drawn at every frame the app's own display link sees, for a test of how
/// they move: a look from the test takes many frames. It reads the layers as they are on screen, since
/// what a view is told of its frame during an animation is only where it will end.
@MainActor final class CardMotionProbe {
  /// One line for each frame in which a card moved, came or went, or the answers became live or held: the
  /// milliseconds, those since the frame before and since the one before that, `live` or `held`, then each
  /// card's top and bottom in the window, from the top down.
  private(set) var log: [String] = []
  private var link: CADisplayLink?
  private var frames: [CFTimeInterval] = []
  private var last: [ClosedRange<CGFloat>] = []
  private weak var list: UICollectionView?
  private let buttons: CardButtonProbe
  /// How many frames in a row have had live answers.
  private var liveFrames = 0
  private var wasLive = false

  /// What to do once the first card is taller than `from`.
  private var whenGrowing: (from: CGFloat, action: () -> Void)?
  /// What to do once `threadId`'s new card owes a growth, the list having had `cards` before it.
  private var whenOwed: (threadId: String, cards: Int, action: () -> Void)?

  init(buttons: CardButtonProbe) { self.buttons = buttons }

  /// Runs `action` once the first card has begun to grow.
  func onceGrowing(_ action: @escaping () -> Void) {
    whenGrowing = (last.first.map { $0.upperBound - $0.lowerBound } ?? 0, action)
  }

  /// Runs `action` once a new card for `threadId` owes a growth: it is drawn, and ends above the answers
  /// it has already been laid out with.
  func onceOwed(by threadId: String, _ action: @escaping () -> Void) {
    whenOwed = (threadId, last.count, action)
  }

  /// Takes the list to where no card is on the screen, in one frame, and back 0.75 s later. A `List` keeps
  /// the cells it has until its rows have moved, so an earlier return would find the card still there. No
  /// answer comes alive in that time: the second that holds them has only begun.
  func scrollAwayAndBack() {
    guard let list else { return }
    let (offset, inset) = (list.contentOffset, list.contentInset)
    list.contentInset.bottom = inset.bottom + list.contentSize.height
    list.setContentOffset(CGPoint(x: offset.x, y: offset.y + list.contentSize.height), animated: false)
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.75) {
      list.contentInset = inset
      list.setContentOffset(offset, animated: false)
    }
  }

  func start() {
    guard link == nil else { return }
    link = CADisplayLink(target: self, selector: #selector(tick))
    link?.add(to: .main, forMode: .common)
  }

  @objc private func tick(_ link: CADisplayLink) {
    let now = link.timestamp
    defer { frames = [frames.last ?? now, now] }
    if list?.window == nil { list = Self.list() }
    let cards = list.map(Self.cards) ?? []
    if let owed = whenOwed, cards.count > owed.cards, let card = cards.first,
      let button = buttons.buttons.last(where: { $0.threadId == owed.threadId }),
      button.frame.maxY > card.upperBound
    {
      whenOwed = nil
      owed.action()
    }
    // A button is told of before what was drawn with it is on the screen, which the frame after is.
    liveFrames = buttons.answersLive ? liveFrames + 1 : 0
    let live = liveFrames > 1
    guard cards != last || live != wasLive, let before = frames.last, let earlier = frames.first else {
      return
    }
    last = cards
    wasLive = live
    if let growing = whenGrowing, let card = cards.first,
      card.upperBound - card.lowerBound > growing.from + 4
    {
      whenGrowing = nil
      growing.action()
    }
    let times = [now, now - before, now - earlier].map { String(format: "%.1f", $0 * 1000) }
    let places = cards.map { String(format: "%.2f:%.2f", $0.lowerBound, $0.upperBound) }
    log.append((times + [live ? "live" : "held"] + places).joined(separator: " "))
  }

  private static func list() -> UICollectionView? {
    func find(in view: UIView) -> UICollectionView? {
      (view as? UICollectionView) ?? view.subviews.lazy.compactMap { find(in: $0) }.first
    }
    return UIApplication.shared.connectedScenes.lazy.compactMap { $0 as? UIWindowScene }
      .flatMap(\.windows).lazy.compactMap { find(in: $0) }.first
  }

  /// The cards on screen: in a cell, the filled layer as wide as a card.
  private static func cards(in list: UICollectionView) -> [ClosedRange<CGFloat>] {
    let top = list.convert(CGPoint.zero, to: nil).y
    return list.visibleCells.compactMap { cell in
      card(in: cell.layer, width: list.bounds.width - 32)
        .map { ($0.lowerBound + top)...($0.upperBound + top) }
    }
    .sorted { $0.lowerBound < $1.lowerBound }
  }

  /// The card's fill in `layer`, from the top of what `layer` is in.
  private static func card(in layer: CALayer, width: CGFloat) -> ClosedRange<CGFloat>? {
    let frame = (layer.presentation() ?? layer).frame
    if layer.backgroundColor != nil, abs(frame.width - width) < 1 { return frame.minY...frame.maxY }
    let inside = layer.sublayers?.lazy.compactMap { card(in: $0, width: width) }.first
    return inside.map { ($0.lowerBound + frame.minY)...($0.upperBound + frame.minY) }
  }
}

/// The probe's log as an accessibility element. A view of its own, which gives its value only when it is
/// asked for: drawing the log would take time from the frames it is about.
struct CardMotionMark: UIViewRepresentable {
  let probe: CardMotionProbe

  func makeUIView(context: Context) -> Mark {
    probe.start()
    return Mark(probe: probe)
  }
  func updateUIView(_ view: Mark, context: Context) {}

  final class Mark: UIView {
    private let probe: CardMotionProbe

    init(probe: CardMotionProbe) {
      self.probe = probe
      super.init(frame: .zero)
      isAccessibilityElement = true
      accessibilityIdentifier = "fixture.card-motion"
      accessibilityLabel = "fixture.card-motion"
    }
    required init?(coder: NSCoder) { nil }

    override var accessibilityValue: String? {
      get { probe.log.joined(separator: "\n") }
      set {}
    }
  }
}
