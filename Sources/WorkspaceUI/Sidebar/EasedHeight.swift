import SwiftUI

#if os(iOS)
  /// Eases a card's change of height in the phone's `List`, which takes a row's new height in one frame
  /// whatever animation it is given: what is under the card would jump. Here the height is itself what
  /// animates, so the `List` is given another one at every frame, and the card, its edge and all that is
  /// under it move together. It goes on the card's content, inside the clip, the fill and the edge.
  ///
  /// New content is laid out at its own height from the first and is cut at the height the card has. While
  /// the `List` moves its own rows it takes no new height from one, so a growth waits for that to end
  /// (`ListMotion`, then `ListRows`). Nothing eases on a card's first drawing, when the list gets another
  /// room, or while the list itself does not animate: under Reduce Motion, or as Back shows it.
  ///
  /// From the pass that measures another height until the card has been drawn at it, the card is one of
  /// `growths`, so no answer can be pressed while it is still to move. That does not go by a clock: a main
  /// thread that is late makes the growth late too. A card that is no longer drawn owes nothing.
  struct EasedHeight: ViewModifier {
    /// The list's; nil for a card drawn on its own.
    let growths: OwedGrowths?

    /// A height, and the room the list had for it: in another room it says nothing.
    private nonisolated struct Measure: Equatable {
      var height: CGFloat
      var room: ListRoom?
    }

    /// The height drawn last, on its way or not, and what is owed. Kept outside the view's state: it is
    /// noted while the card is drawn.
    fileprivate final class Drawn {
      var height: CGFloat?
      /// The growths begun so far, and whether the last of them is still running.
      private(set) var begun = 0
      private(set) var isGrowing = false
      private var owedTo: OwedGrowths?

      func owe(_ growths: OwedGrowths?) {
        owedTo = growths
        growths?.add(ObjectIdentifier(self))
      }

      func begin() -> Int {
        begun += 1
        isGrowing = true
        return begun
      }

      /// The growth that runs is cut short: its end says nothing any more.
      func stop() {
        begun += 1
        isGrowing = false
      }

      func settle() {
        stop()
        owedTo?.remove(ObjectIdentifier(self))
        owedTo = nil
      }

      // The last resort, for a card that went without a word.
      isolated deinit { settle() }
    }

    /// What starts an easing, or starts its wait again.
    private struct Trigger: Equatable {
      var natural: Measure?
      var moves: Int
    }

    /// What the content takes, as it was last laid out.
    @State private var natural: Measure?
    /// What the card is given; the content's own height without one.
    @State private var given: Measure?
    @State private var drawn = Drawn()
    @Environment(\.listMotion) private var listMotion
    @Environment(\.listRoom) private var room
    @Environment(\.cardGrowthDuration) private var growthDuration
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    // A snapshot must measure the current content even if a growth was waiting for the rows.
    private var immediate: Bool { reduceMotion || scenePhase != .active }

    func body(content: Content) -> some View {
      let height = given?.room == room && !immediate ? given?.height : nil
      content
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: Measure.self, of: { Measure(height: $0.size.height, room: room) }) { new in
          natural = new
          if given?.room != new.room || !eases {
            settle(at: new)
          } else if new != given {
            drawn.owe(growths)
          } else if !drawn.isGrowing {
            // Back at the height it still has, before it left it.
            drawn.settle()
          }
        }
        .modifier(HeightFrame(height: height, drawn: drawn))
        .background { if let listMotion { ListRowsWatch(rows: listMotion.rows) } }
        // A card that is given its first height does not open from nothing.
        .animation(nil, value: height == nil)
        .onChange(of: listMotion?.moves) { rest() }
        .onChange(of: immediate) { if immediate, let natural { settle(at: natural) } }
        // Off the screen, scrolled away or under a thread. A card that had a height still to come to is as
        // tall as its content when it is seen again. One that was at rest keeps its height, and eases from
        // it as it scrolls back in when it says something of another height by then.
        .onDisappear {
          if given != natural || drawn.isGrowing { take(nil) }
          drawn.settle()
        }
        .onAppear { if given == nil { take(natural) } }
        .task(id: Trigger(natural: natural, moves: listMotion?.moves ?? 0)) { await ease() }
    }

    private var eases: Bool { !immediate && listMotion?.animates == true }

    /// Goes to the content's height, once the `List` has moved its rows.
    private func ease() async {
      if let end = listMotion?.endsAt { try? await Task.sleep(until: end, clock: .continuous) }
      if natural != given { await listMotion?.rows.settle() }
      // Cancelled, it has gone off the screen, or another of these has begun for a newer height or move.
      guard !Task.isCancelled, let natural else { return }
      guard natural != given else {
        if drawn.isGrowing { await seeOut(to: natural) } else { drawn.settle() }
        return
      }
      guard eases else { return settle(at: natural) }
      let growth = drawn.begin()
      withAnimation(SidebarMotion.animation(reduceMotion: false, duration: growthDuration)) {
        given = natural
      } completion: {
        ended(growth)
      }
      await seeOut(to: natural)
    }

    /// Ends the growth that runs once the card has been drawn at its new height, where SwiftUI has not: in a slow app,
    /// after Back, it can draw an animation to its end and call its completion many seconds later or not at
    /// all, and the answers would be held all that time. One that is not there after ten looks, each a growth's
    /// time apart, never will be, and has its height at once: counted and not timed, so a main thread that is
    /// stuck has not used them up.
    private func seeOut(to measure: Measure) async {
      let growth = drawn.begun
      for _ in 0..<10 {
        try? await Task.sleep(for: .seconds(growthDuration))
        guard !Task.isCancelled, drawn.isGrowing, drawn.begun == growth else { return }
        if drawn.height == measure.height { return ended(growth) }
      }
      settle(at: measure)
    }

    /// The card was drawn at the height `growth` went to. With yet another one to go to it still owes.
    private func ended(_ growth: Int) {
      guard drawn.isGrowing, drawn.begun == growth else { return }
      if natural == given { drawn.settle() } else { drawn.stop() }
    }

    /// The `List` began to move its rows while the card was on its way: it stays as tall as it is until they
    /// have moved.
    private func rest() {
      guard let height = drawn.height, let given, height != given.height else { return }
      drawn.stop()
      take(Measure(height: height, room: given.room))
    }

    /// Has the height at once, and owes nothing.
    private func settle(at measure: Measure) {
      take(measure)
      drawn.settle()
    }

    private func take(_ measure: Measure?) {
      var still = Transaction(animation: nil)
      still.disablesAnimations = true
      withTransaction(still) { given = measure }
    }
  }

  /// A frame `height` tall, or its content's height for nil, which animates by being laid out anew at every
  /// step.
  private struct HeightFrame: ViewModifier, Animatable {
    private var height: CGFloat
    private let isGiven: Bool
    private let drawn: EasedHeight.Drawn

    init(height: CGFloat?, drawn: EasedHeight.Drawn) {
      self.height = height ?? 0
      isGiven = height != nil
      self.drawn = drawn
    }

    nonisolated var animatableData: CGFloat {
      get { height }
      set { height = newValue }
    }

    func body(content: Content) -> some View {
      let height = isGiven ? height : nil
      let _ = drawn.height = height
      content.frame(height: height, alignment: .top)
    }
  }

  /// The `List`'s rows, as UIKit moves them. The `List` starts to move them only once it has been laid out,
  /// which a main thread that is late does well after the pass that `ListMotion` counts from: a growth begun
  /// by that time alone would be drawn over the next card, and jump, and an answer that came back by it would
  /// still be on its way under the finger.
  final class ListRows {
    /// Neither a growth nor an answer is held back for longer, whatever the rows do.
    private static let longest: Duration = .seconds(2)

    /// Known once a card has been in it; without one there is no answer to hold.
    fileprivate weak var list: UICollectionView?

    private var areMoving: Bool {
      list?.visibleCells.contains { $0.layer.animationKeys()?.isEmpty == false } ?? false
    }

    /// Returns once no row moves, or the task is cancelled.
    func settle() async {
      let limit = ContinuousClock.now + Self.longest
      while areMoving, !Task.isCancelled, .now < limit { try? await Task.sleep(for: .milliseconds(8)) }
    }
  }

  /// Behind a card, tells `rows` which `List` it is in.
  private struct ListRowsWatch: UIViewRepresentable {
    let rows: ListRows

    func makeUIView(context: Context) -> Watch {
      let view = Watch()
      view.isUserInteractionEnabled = false
      return view
    }

    func updateUIView(_ view: Watch, context: Context) { view.rows = rows }

    final class Watch: UIView {
      var rows: ListRows? { didSet { tell() } }

      override func didMoveToWindow() {
        super.didMoveToWindow()
        tell()
      }

      private func tell() {
        var above = superview
        while let view = above, !(view is UICollectionView) { above = view.superview }
        if let list = above as? UICollectionView { rows?.list = list }
      }
    }
  }

  extension EnvironmentValues {
    /// The phone's list's; nil for a card drawn on its own.
    @Entry var listMotion: ListMotion?
    /// The room the phone's list has now.
    @Entry var listRoom: ListRoom?
  }
#endif

extension EnvironmentValues {
  /// How long after Back the phone's list catches up without easing. Only the layout harness sets it: a slow
  /// Mac draws what the list missed later than half a second after Back.
  @Entry var listCatchUp: TimeInterval = ListMotion.duration
  /// Only the layout harness stretches a growth to see it across slow frames. Row motion stays at system speed.
  @Entry var cardGrowthDuration: TimeInterval = SidebarMotion.height
}

/// When the `List`'s own motion ends, for the cards whose height waits for it. The list notes what it
/// draws in the same pass as the change.
@Observable final class ListMotion {
  /// How long a `List` takes to insert, remove or move rows, whatever animation it is given: 0.45 to
  /// 0.48 s, measured from when it starts: `ListRows` sees to one that starts late.
  static let duration: TimeInterval = 0.5

  @ObservationIgnored private var identities: [String]?
  /// On a clock that nobody sets.
  @ObservationIgnored private(set) var endsAt = ContinuousClock.now
  /// Whether what the list drew last was animated, where it was a change.
  @ObservationIgnored private(set) var animates = false
  /// How many times the list has moved its rows.
  private(set) var moves = 0
  @ObservationIgnored private var chosen: ListChoices?
  /// The Back after which the owner has already changed what the list shows.
  @ObservationIgnored private var changedAfter: Date?

  /// Whether what the list draws now is only what it had missed under a thread: for a moment after Back,
  /// `time`, until the owner chooses to see something else.
  func catchesUp(
    _ choices: ListChoices, after presence: ListPresence, within time: TimeInterval, now: Date = .now
  ) -> Bool {
    if let chosen, chosen != choices { changedAfter = presence.uncoveredAt }
    chosen = choices
    return presence.uncovered(within: time, now: now) && changedAfter != presence.uncoveredAt
  }

  /// Notes the items the list draws, by identity and in order, and whether a change animates.
  func note(_ identities: [String], animated: Bool) {
    if let before = self.identities, before != identities, animated {
      endsAt = .now + .seconds(Self.duration)
    }
    self.identities = identities
    animates = animated
  }

  /// Tells the cards that the list moves its rows. Not said in the pass that `note` is in.
  func moved() { moves += 1 }

  #if os(iOS)
    @ObservationIgnored let rows = ListRows()

    /// Returns once the rows have moved, or the task is cancelled.
    func settle() async {
      try? await Task.sleep(until: endsAt, clock: .continuous)
      await rows.settle()
    }
  #endif
}

/// What the owner has chosen to see in the list: the pressed tile, the folded projects, the hidden cards.
struct ListChoices: Equatable {
  var filter: SidebarFilter?
  var collapsed: String
  var hidden: [String: String]
}
