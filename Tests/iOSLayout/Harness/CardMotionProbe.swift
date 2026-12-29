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
  /// How many longer asks the phone's row has, which is later than when the Mac sent them. Read on demand, so
  /// that saying it cannot itself redraw the list.
  var arrivedGrowths = 0
  private var link: CADisplayLink?
  private var frames: [CFTimeInterval] = []
  private var last: [ClosedRange<CGFloat>] = []
  private weak var list: UICollectionView?
  private let buttons: CardButtonProbe
  /// How many frames in a row have had live answers, and the holds there had been by the last of them: a slow
  /// app can draw no frame while the answers are held.
  private var liveFrames = 0
  private var holds = 0
  private var wasLive = false

  /// What to do once the first card is taller than `from`.
  private var whenGrowing: (from: CGFloat, action: () -> Void)?
  /// What to do once `threadId`'s new card owes a growth, the list having had `cards` before it.
  private var whenOwed: (threadId: String, cards: Int, action: () -> Void)?

  /// What to do once the list has no card.
  private var whenGone: (() -> Void)?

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

  /// Takes the list to where no card is on the screen, in one frame, and back once it has none: a `List` keeps
  /// the cells it has until its rows have moved, however late that is, and a return before then would find the
  /// card still there.
  func scrollAwayAndBack() {
    guard let list else { return }
    let (offset, inset) = (list.contentOffset, list.contentInset)
    // A screen more than its content, whose height may not count the new card yet.
    let away = list.contentSize.height + list.bounds.height
    list.contentInset.bottom = inset.bottom + away
    list.setContentOffset(CGPoint(x: offset.x, y: offset.y + away), animated: false)
    whenGone = {
      list.contentInset = inset
      list.setContentOffset(offset, animated: false)
    }
  }

  /// Takes the list past its first card, in one frame, and leaves it there with the second still on the screen.
  func scrollPastTheFirstCard() {
    guard let list, last.count > 1 else { return }
    // Past what it may still grow by.
    let past = last[1].lowerBound - list.convert(list.bounds.origin, to: nil).y + 50
    list.contentInset.bottom += past
    list.setContentOffset(
      CGPoint(x: list.contentOffset.x, y: list.contentOffset.y + past), animated: false)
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
    if cards.isEmpty, let back = whenGone {
      whenGone = nil
      back()
    }
    // A button is told of before what was drawn with it is on the screen, which the frame after is.
    liveFrames = buttons.answersLive && buttons.holds == holds ? liveFrames + 1 : 0
    holds = buttons.holds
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

/// How many rows the list had as it first came on the screen, before anything could tell it that it had, and
/// when it last came on the screen, which the app tells it in the turn of the main thread after that.
enum FirstRows {
  private(set) static var count: Int?
  private(set) static var shownAt: TimeInterval?

  static func watch() {
    let selector = #selector(UIView.didMoveToWindow)
    guard let method = class_getInstanceMethod(UICollectionView.self, selector) else { return }
    typealias Move = @convention(c) (UICollectionView, Selector) -> Void
    let original = unsafeBitCast(method_getImplementation(method), to: Move.self)
    let watched: @convention(block) (UICollectionView) -> Void = { list in
      original(list, selector)
      func rows() -> Int { (0..<list.numberOfSections).reduce(0) { $0 + list.numberOfItems(inSection: $1) } }
      if list.window != nil { shownAt = ProcessInfo.processInfo.systemUptime }
      if list.window != nil, count == nil { count = rows() }
    }
    class_replaceMethod(
      UICollectionView.self, selector, imp_implementationWithBlock(watched), method_getTypeEncoding(method))
  }
}

/// The probe's log as an accessibility element (`fixture.card-motion`), and the first rows as another
/// (`fixture.first-rows`, and `fixture.list-shown` in milliseconds). Views of their own, which give their values only when they are asked for: drawing
/// the log would take time from the frames it is about.
struct CardMotionMark: UIViewRepresentable {
  let probe: CardMotionProbe
  var firstRows = false
  var listShown = false
  var growthCount = false
  var owedGrowths = false

  func makeUIView(context: Context) -> Mark {
    if firstRows { return Mark("fixture.first-rows") { FirstRows.count.map(String.init) ?? "" } }
    if listShown {
      return Mark("fixture.list-shown") { FirstRows.shownAt.map { "\(Int($0 * 1000))" } ?? "" }
    }
    if growthCount {
      return Mark("fixture.growth-count") { [probe] in String(probe.arrivedGrowths) }
    }
    if owedGrowths { return Mark("fixture.owed-growths") { String(CardMotionProbe.owedGrowths) } }
    probe.start()
    return Mark("fixture.card-motion") { [probe] in probe.log.joined(separator: "\n") }
  }
  func updateUIView(_ view: Mark, context: Context) {}

  final class Mark: UIView {
    private let read: () -> String

    init(_ identifier: String, read: @escaping () -> String) {
      self.read = read
      super.init(frame: .zero)
      isAccessibilityElement = true
      accessibilityIdentifier = identifier
      accessibilityLabel = identifier
    }
    required init?(coder: NSCoder) { nil }

    override var accessibilityValue: String? {
      get { read() }
      set {}
    }
  }
}
