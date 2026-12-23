#if os(iOS)
  import SwiftUI

  /// Eases a card's change of height in the phone's `List`, which takes a row's new height in one frame
  /// whatever animation it is given: what is under the card would jump. Here the height is itself what
  /// animates, so the `List` is given another one at every frame, and the card, its edge and all that is
  /// under it move together. It goes on the card's content, inside the clip, the fill and the edge.
  ///
  /// New content is laid out at its own height from the first and is cut at the height the card has. While
  /// the `List` moves its own rows it takes no new height from one, so a growth waits for that to end
  /// (`ListMotion`). Nothing eases on a card's first drawing, when the list gets another room, or while
  /// the list itself does not animate: under Reduce Motion, or as it comes back in front.
  struct EasedHeight: ViewModifier {
    /// A height, and the room the list had for it: in another room it says nothing.
    private nonisolated struct Measure: Equatable {
      var height: CGFloat
      var room: ListRoom?
    }

    /// The height drawn last, on its way or not. Kept outside the view's state: it is noted while the card
    /// is drawn.
    fileprivate final class Drawn {
      var height: CGFloat?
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
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
      let height = given?.room == room && !reduceMotion ? given?.height : nil
      content
        .fixedSize(horizontal: false, vertical: true)
        .onGeometryChange(for: Measure.self, of: { Measure(height: $0.size.height, room: room) }) { new in
          natural = new
          if given?.room != new.room || !eases { take(new) }
        }
        .modifier(HeightFrame(height: height, drawn: drawn))
        // A card that is given its first height does not open from nothing.
        .animation(nil, value: height == nil)
        .onChange(of: listMotion?.moves) { rest() }
        .task(id: Trigger(natural: natural, moves: listMotion?.moves ?? 0)) { await ease() }
    }

    private var eases: Bool { !reduceMotion && listMotion?.animates == true }

    /// Goes to the content's height, once the `List` has moved its rows.
    private func ease() async {
      if let wait = listMotion?.endsAt.timeIntervalSinceNow, wait > 0 {
        try? await Task.sleep(for: .seconds(wait))
      }
      guard !Task.isCancelled, let natural, natural != given else { return }
      guard eases else { return take(natural) }
      withAnimation(SidebarMotion.animation(reduceMotion: false)) { given = natural }
    }

    /// The `List` began to move its rows while the card was on its way: it stays as tall as it is until they
    /// have moved.
    private func rest() {
      guard let height = drawn.height, let given, height != given.height else { return }
      take(Measure(height: height, room: given.room))
    }

    private func take(_ measure: Measure) {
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

  /// When the `List`'s own motion ends, for the cards whose height waits for it. The list notes what it
  /// draws in the same pass as the change.
  @Observable final class ListMotion {
    /// How long a `List` takes to insert, remove or move rows, whatever animation it is given: 0.45 to
    /// 0.48 s, measured.
    static let duration: TimeInterval = 0.5

    @ObservationIgnored private var identities: [String]?
    @ObservationIgnored private(set) var endsAt = Date.distantPast
    /// Whether what the list drew last was animated, where it was a change.
    @ObservationIgnored private(set) var animates = false
    /// How many times the list has moved its rows.
    private(set) var moves = 0

    /// Notes the items the list draws, by identity and in order, and whether a change animates.
    func note(_ identities: [String], animated: Bool) {
      if let before = self.identities, before != identities, animated {
        endsAt = .now.addingTimeInterval(Self.duration)
      }
      self.identities = identities
      animates = animated
    }

    /// Tells the cards that the list moves its rows. Not said in the pass that `note` is in.
    func moved() { moves += 1 }
  }

  extension EnvironmentValues {
    /// The phone's list's; nil for a card drawn on its own.
    @Entry var listMotion: ListMotion?
    /// The room the phone's list has now.
    @Entry var listRoom: ListRoom?
  }
#endif
