import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

/// What of the capsules is open, held still and just finished.
@Suite struct CapsuleShelfTests {
  private static func capsule(_ id: String, _ agents: String..., needs: ThreadState? = nil) -> ProjectCapsule
  {
    ProjectCapsule(
      id: id, title: id,
      agents: agents.map { ProjectCapsule.Agent(id: $0, title: $0, state: needs ?? .working) })
  }

  private static func shelf(_ capsules: ProjectCapsule...) -> CapsuleShelf {
    var shelf = CapsuleShelf()
    shelf.update(capsules, finished: [])
    return shelf
  }

  @Test func nothingMovesUnderThePointer() {
    var shelf = Self.shelf(Self.capsule("a", "1"), Self.capsule("b", "2"))
    shelf.hover(true)
    shelf.update(
      [Self.capsule("b", "2", needs: .approve), Self.capsule("a", "1"), Self.capsule("aa", "3")], finished: []
    )
    #expect(shelf.capsules.map(\.id) == ["a", "b"])
    #expect(shelf.capsules[1].needs == .approve)
    shelf.hover(false)
    #expect(shelf.capsules.map(\.id) == ["b", "a", "aa"])
  }

  /// One that left would move the others too, and so would a capsule widening to say what finished.
  @Test func noneGoesUnderThePointer() {
    var shelf = Self.shelf(Self.capsule("a", "1"), Self.capsule("b", "2"), Self.capsule("c", "3"))
    shelf.hover(true)
    shelf.update([Self.capsule("c", "3")], finished: ["1"])
    #expect(shelf.capsules.map(\.id) == ["a", "b", "c"] && shelf.notes.isEmpty)
    shelf.press("a")
    #expect(shelf.open == nil, "Nothing is in it")
    shelf.hover(false)
    #expect(shelf.capsules.map(\.id) == ["a", "c"] && shelf.notes == ["a": "1 finished"])
  }

  /// Taking it back would narrow its capsule, and the row is centred.
  @Test func whatIsBeingSaidStaysUnderThePointer() {
    var shelf = Self.shelf(Self.capsule("a", "1", "2", "3"), Self.capsule("b", "4"))
    shelf.update([Self.capsule("a", "2", "3"), Self.capsule("b", "4")], finished: ["1"])
    shelf.hover(true)
    #expect(shelf.notes == ["a": "1 finished"])
    shelf.update([Self.capsule("a", "3"), Self.capsule("b", "4")], finished: ["1", "2"])
    #expect(shelf.notes == ["a": "1 finished"], "What is new is said afterwards")
    shelf.endNote("a")
    #expect(shelf.notes == ["a": "1 finished"], "Its time is up, but the pointer is there")
    shelf.hover(false)
    #expect(shelf.notes == ["a": "2 finished"])
    shelf.endNote("a")
    #expect(shelf.notes.isEmpty)
  }

  /// The note's clock goes by its turn: another in the same words has a time of its own.
  @Test func aNoteInTheSameWordsIsAnother() {
    var shelf = Self.shelf(Self.capsule("a", "Fix it", "2", "3"))
    shelf.update([Self.capsule("a", "2", "3")], finished: ["Fix it"])
    shelf.hover(true)
    var again = Self.capsule("a", "2", "3")
    again.agents[0].title = "Fix it"
    shelf.update([again], finished: ["Fix it"])
    shelf.update([Self.capsule("a", "3")], finished: ["Fix it", "2"])
    let first = shelf.turn(of: "a")
    shelf.endNote("a")
    shelf.endNote("a")
    #expect(shelf.notes == ["a": "Fix it finished"])
    shelf.hover(false)
    #expect(shelf.notes == ["a": "Fix it finished"], "The other's")
    #expect(shelf.turn(of: "a") != first)
    shelf.endNote("a")
    #expect(shelf.notes.isEmpty)
  }

  /// Nor does a capsule grow or shrink with how many agents it counts.
  @Test func theCountStaysUnderThePointer() {
    var shelf = Self.shelf(Self.capsule("a", "1", "2"), Self.capsule("b", "3"))
    shelf.hover(true)
    shelf.update([Self.capsule("a", "2"), Self.capsule("b", "3", "4")], finished: ["1"])
    #expect(shelf.capsules.map(\.label) == ["a 2", "b"])
    shelf.hover(false)
    #expect(shelf.capsules.map(\.label) == ["a", "b 2"])
  }

  /// A press meant for one agent never opens another.
  @Test func anOpenOnesRowsStayInPlace() {
    var shelf = Self.shelf(Self.capsule("a", "1", "2", "3", "4"))
    shelf.press("a")
    var now = Self.capsule("a", "3", "2", "5")
    now.agents[0].state = .approve
    shelf.update([now], finished: ["1"])
    #expect(shelf.capsules[0].agents.map(\.id) == ["1", "2", "3", "4", "5"])
    #expect(shelf.capsules[0].agents.map(\.state) == [.finished, .working, .approve, .quiet, .working])
    #expect(shelf.capsules[0].needs == .approve)
    #expect(shelf.capsules[0].spoken == "a, 3 agents, one needs you")
    shelf.update([now], finished: ["1"])
    shelf.close()
    #expect(shelf.capsules[0].agents.map(\.id) == ["3", "2", "5"])
    #expect(shelf.notes == ["a": "1 finished"], "Said once")
  }

  /// The projects behind "+3" are one under another: an agent more in one would move the rows of the next.
  @Test func theRestTakeNoNewRowsWhileOpen() {
    var shelf = Self.shelf(Self.capsule("a", "1"), Self.capsule("b", "2"))
    shelf.press(CapsuleShelf.more)
    shelf.update([Self.capsule("a", "1", "3"), Self.capsule("b", "2", "4")], finished: [])
    #expect(shelf.capsules.map { $0.agents.map(\.id) } == [["1"], ["2"]])
    shelf.close()
    #expect(shelf.capsules.map { $0.agents.map(\.id) } == [["1", "3"], ["2", "4"]])
  }

  @Test func norWhileOneIsOpen() {
    var shelf = Self.shelf(Self.capsule("a", "1"), Self.capsule("b", "2"))
    shelf.press("a")
    shelf.update([Self.capsule("b", "2", needs: .approve), Self.capsule("a", "1")], finished: [])
    #expect(shelf.capsules.map(\.id) == ["a", "b"] && shelf.open == "a")
  }

  @Test func theOrderIsPutRightAfter() {
    var shelf = Self.shelf(Self.capsule("a", "1"), Self.capsule("b", "2"))
    shelf.hover(true)
    shelf.press("a")
    shelf.update([Self.capsule("b", "2", needs: .approve), Self.capsule("a", "1")], finished: [])
    shelf.close()
    #expect(shelf.capsules.map(\.id) == ["a", "b"], "The pointer is still there")
    shelf.hover(false)
    #expect(shelf.capsules.map(\.id) == ["b", "a"])
  }

  @Test func aFinishIsSaid() {
    var shelf = Self.shelf(Self.capsule("a", "Fix the login bug", "2"))
    shelf.update([Self.capsule("a", "2")], finished: ["Fix the login bug"])
    #expect(shelf.notes == ["a": "Fix the login bug finished"])
    shelf.endNote("a")
    #expect(shelf.notes.isEmpty && shelf.capsules.map(\.id) == ["a"])
  }

  @Test func aLongTitleIsCutInItsNote() {
    let title = String(repeating: "x", count: 40)
    var shelf = Self.shelf(Self.capsule("a", title, "2"))
    shelf.update([Self.capsule("a", "2")], finished: [title])
    #expect(shelf.notes["a"] == String(repeating: "x", count: 31) + "… finished")
  }

  @Test func twoAtOnceAreCounted() {
    var shelf = Self.shelf(Self.capsule("a", "1", "2", "3", "4"))
    shelf.update([Self.capsule("a", "3", "4")], finished: ["1", "2"])
    #expect(shelf.notes == ["a": "2 finished"])
    shelf.update([Self.capsule("a", "4")], finished: ["1", "2", "3"])
    #expect(shelf.notes == ["a": "3 finished"])
  }

  @Test func theLastAgentsCapsuleStaysForItsNote() {
    var shelf = Self.shelf(Self.capsule("a", "1"), Self.capsule("b", "2"))
    shelf.update([Self.capsule("b", "2")], finished: ["1"])
    #expect(shelf.capsules.map(\.id) == ["a", "b"] && shelf.capsules[0].agents.isEmpty)
    #expect(shelf.notes == ["a": "1 finished"])
    shelf.update([Self.capsule("b", "2")], finished: ["1"])
    #expect(shelf.capsules.count == 2, "Another update does not take it")
    shelf.endNote("a")
    #expect(shelf.capsules.map(\.id) == ["b"] && shelf.notes.isEmpty)
  }

  @Test func openingThePageSaysNothing() {
    var shelf = CapsuleShelf()
    shelf.update([], finished: ["1", "2"])
    #expect(shelf.notes.isEmpty && shelf.capsules.isEmpty)
  }

  @Test func aStopOrAFailureIsNoFinish() {
    var shelf = Self.shelf(Self.capsule("a", "1", "2"), Self.capsule("b", "3"))
    shelf.update([Self.capsule("a", "2")], finished: [])
    #expect(shelf.notes.isEmpty && shelf.capsules.map(\.id) == ["a"])
  }

  /// Its box closes by itself, and what finished is still said.
  @Test func anEmptiedProjectCloses() {
    var shelf = Self.shelf(Self.capsule("a", "1"))
    shelf.press("a")
    shelf.update([], finished: ["1"])
    #expect(shelf.open == nil && shelf.notes == ["a": "1 finished"])
    shelf.press("a")
    #expect(shelf.open == nil, "Nothing is in it")
  }

  @Test func pressingAgainCloses() {
    var shelf = Self.shelf(Self.capsule("a", "1"))
    shelf.press("a")
    #expect(shelf.open == "a")
    shelf.press("a")
    #expect(shelf.open == nil)
  }

  @Test func pressingAnotherOpensThat() {
    var shelf = Self.shelf(Self.capsule("a", "1"), Self.capsule("b", "2"))
    shelf.press("a")
    shelf.press("b")
    #expect(shelf.open == "b")
    shelf.press(CapsuleShelf.more)
    #expect(shelf.open == CapsuleShelf.more)
  }
}
