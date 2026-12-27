import CoreGraphics
import Testing

@testable import WorkspaceUI

/// The rule of the docked scroll over long walks of changes, against what an owner has had in view and what stood
/// under their finger. A card is drawn as the real one is: a heading, its words, and its buttons at its end. Nothing
/// here asks the rule what it counts as seen.
@Suite struct DockedRuleTests {
  private struct Card {
    var id: Int
    var top: CGFloat = 0
    var height: CGFloat
    /// The first line of what it asks, and its buttons.
    var words: ClosedRange<CGFloat> { top + 44...top + 62 }
    var buttons: ClosedRange<CGFloat> { top + height - 46...top + height - 16 }
  }

  /// What the scroll shows: the cards, some height over the last of them, a line and an error under them all.
  private struct Page {
    var cards: [Card] = []
    var over: CGFloat = 0
    var line: CGFloat = 0
    var error: CGFloat?
    var errorIsNew = false
    var room: CGFloat = 240
    var offset: CGFloat = 0
    var view: ClosedRange<CGFloat> { offset...offset + room }

    mutating func place() -> DockedDrawing {
      var y: CGFloat = 16
      for index in cards.indices {
        if index == cards.count - 1 { y += over }
        cards[index].top = y
        y += cards[index].height + 12
      }
      y += 4 + line
      return DockedDrawing(
        requests: cards.map { .init(id: "\($0.id)", top: $0.top, bottom: $0.top + $0.height) },
        newError: errorIsNew ? y : nil, height: y + (error ?? 0), room: room, offset: offset)
    }
  }

  /// Where the view ends up, and whether it moved itself, which holds the answers.
  private static func draw(
    _ new: DockedDrawing, after old: DockedDrawing, _ memory: inout DockedMemory
  ) -> (offset: CGFloat, moved: Bool) {
    let move = memory.move(from: old, to: new)
    if case .goes(let to) = move { return (to, true) }
    return (min(max(new.offset, 0), new.end), move == .rests)
  }

  private static func overlap(_ a: ClosedRange<CGFloat>, _ b: ClosedRange<CGFloat>) -> CGFloat {
    min(a.upperBound, b.upperBound) - max(a.lowerBound, b.lowerBound)
  }

  /// After every change that is not the owner's own scrolling: no request has its buttons in view whose words never
  /// were; and unless the answers are held, no request's buttons are at a point where another's stood. A change of
  /// the cards, of what is over them or of the error holds the answers by itself (`AnswerHold`); a line under them
  /// or the keyboard does not.
  @Test func noButtonsComeWithoutTheirWordsOrUnderAFingerOnAnothers() {
    var random = Seeded(state: 20_261_227)
    var steps = 0
    var kinds: [String: Int] = [:]
    var wrong: [String: Int] = [:]
    var first: [String: String] = [:]
    for _ in 0..<40_000 {
      var serial = 0
      func card() -> Card {
        serial += 1
        return Card(id: serial, height: [130, 200, 400].randomElement(using: &random)!)
      }
      var page = Page()
      page.cards = (0..<Int.random(in: 1...3, using: &random)).map { _ in card() }
      page.room = [100, 150, 200, 240].randomElement(using: &random)!
      var drawn = page.place()
      var memory = DockedMemory()
      var wordsShown: Set<Int> = []
      func look() {
        for card in page.cards where Self.overlap(card.words, page.view) > 17 { wordsShown.insert(card.id) }
      }
      look()
      var history: [String] = []
      for _ in 0..<8 {
        steps += 1
        let count = page.cards.count
        var held = true
        let kind: String
        switch Int.random(in: 0..<11, using: &random) {
        case 0 where count > 0:
          kind = "one goes"
          page.cards.remove(at: Int.random(in: 0..<count, using: &random))
        case 1 where count < 4:
          kind = "one comes"
          page.cards.insert(card(), at: Int.random(in: 0...count, using: &random))
        case 2 where count > 0:
          kind = "one for another"
          page.cards[Int.random(in: 0..<count, using: &random)] = card()
        case 3:
          kind = "over the last"
          page.over = [0, 60, 90].randomElement(using: &random)!
        case 4, 5:
          kind = "the room"
          held = false
          page.room = [80, 100, 150, 200, 240].randomElement(using: &random)!
        case 6:
          kind = "a line under them"
          held = false
          page.line = [0, 24, 48].randomElement(using: &random)!
        case 7 where page.error == nil:
          kind = "an error"
          page.error = [92, 160, 300].randomElement(using: &random)!
          page.errorIsNew = true
        case 8 where page.error != nil:
          kind = "the error goes"
          page.error = nil
        default:
          // By the owner's hand: all that is passed on the way was in view.
          let to = CGFloat.random(in: 0...max(0, drawn.end), using: &random)
          let passed = min(page.offset, to)...max(page.offset, to) + page.room
          for card in page.cards
          where Self.overlap(card.words, passed) > 17 || Self.overlap(card.buttons, passed) > 0 {
            wordsShown.insert(card.id)
          }
          page.offset = to
          let new = page.place()
          let (offset, moved) = Self.draw(new, after: drawn, &memory)
          if moved || offset != to { wrong["the owner's own", default: 0] += 1 }
          drawn = new
          look()
          history.append("scrolls to \(to)")
          continue
        }
        kinds[kind, default: 0] += 1
        let before = page
        var new = page.place()
        let (offset, moved) = Self.draw(new, after: drawn, &memory)
        page.offset = offset
        if page.errorIsNew {
          // The view goes there, and the error is no longer new, whichever is first.
          if Bool.random(using: &random) {
            page.errorIsNew = false
            page.offset = new.offset
          }
          let next = page.place()
          _ = Self.draw(next, after: new, &memory)
          page.errorIsNew = false
          page.offset = offset
          new = next
        }
        let last = drawn
        drawn = page.place()
        _ = Self.draw(drawn, after: new, &memory)
        look()
        history.append(
          "\(kind): \(page.cards.map { "\($0.id) at \($0.top)" }), room \(page.room), at \(offset)")
        func fail(_ what: String) {
          wrong["\(what), \(kind)", default: 0] += 1
          let story = history.joined(separator: "; ")
          if first[what].map({ $0.count > story.count }) ?? true { first[what] = story }
        }
        for card in page.cards where Self.overlap(card.buttons, page.view) > 0.5 {
          if !wordsShown.contains(card.id) { fail("buttons without words") }
          guard !held, !moved else { continue }
          let now = card.buttons.lowerBound - page.offset...card.buttons.upperBound - page.offset
          for other in before.cards where other.id != card.id {
            let was =
              other.buttons.lowerBound - last.offset...other.buttons.upperBound - last.offset
            if Self.overlap(was, 0...last.room) > 0.5, Self.overlap(was, now) > 0.5 {
              fail("another's place")
            }
          }
        }
      }
    }
    #expect(steps == 320_000 && kinds.count == 8 && kinds.values.allSatisfy { $0 > 5_000 }, "\(kinds)")
    #expect(wrong.isEmpty, "\(wrong), such as \(first)")
  }

  /// The owner's own scrolling is no change, wherever it stops, past the end too.
  @Test func theOwnersScrollingIsLeftAlone() {
    var old = DockedDrawing(
      requests: [.init(id: "a", top: 0, bottom: 400), .init(id: "b", top: 412, bottom: 812)],
      height: 812, room: 240, offset: 0)
    for offset in stride(from: -40, through: 640, by: 20) as StrideThrough<CGFloat> {
      var new = old
      new.offset = offset
      #expect(new.move(after: old, read: []) == nil)
      old = new
    }
  }

  /// Seen is whole in view, or filling it from its start or from further down: not a heading under another card, and
  /// not what a list of its own hides.
  @Test func aHeadingUnderAnotherIsNotSeen() {
    func shown(_ offset: CGFloat, list: ClosedRange<CGFloat> = -.infinity ... .infinity) -> Set<String> {
      DockedDrawing(
        requests: [
          .init(id: "long", top: 16, bottom: 616, list: list),
          .init(id: "short", top: 628, bottom: 758, list: list),
        ], height: 774, room: 200, offset: offset
      ).shown
    }
    #expect(shown(0) == ["long"], "From its start, but for the list's margin")
    #expect(shown(200) == ["long"], "From further down")
    #expect(shown(490) == [], "The end of one and the heading of the other")
    #expect(shown(556) == [], "All but two points of it")
    #expect(shown(558) == ["short"])
    #expect(shown(574) == ["short"])
    #expect(shown(0, list: 0...100) == ["long"])
    #expect(shown(574, list: 0...740) == [], "Its list hides its end")
  }
}

/// The same walk every time.
private struct Seeded: RandomNumberGenerator {
  var state: UInt64
  mutating func next() -> UInt64 {
    state &+= 0x9E37_79B9_7F4A_7C15
    var z = state
    z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
    z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
    return z ^ (z >> 31)
  }
}
