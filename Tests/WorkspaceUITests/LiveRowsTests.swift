import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceUI

@Suite struct LiveRowsTests {
  private let thread = ConversationThread(id: "th", connectionId: "c", nativeThreadId: "n")

  private func item(_ id: String, _ version: Int, sequence: Int = 1) -> DisplayItem {
    DisplayItem(
      id: id, threadId: "th", role: .assistant, type: "agentMessage",
      payload: ["v": .number(Double(version))], sequence: sequence, provenance: .live,
      createdAt: PhoneFixture.at(0))
  }

  private func read(_ items: [DisplayItem], _ history: ThreadHistoryState = .local) -> ThreadRead.Result {
    ThreadRead.Result(thread: thread, turns: [], items: items, requests: [], history: history)
  }

  @Test func aRowHeardAfterTheReadStands() {
    var live = LiveRows()
    #expect(live.hear(item("a", 2), at: 5, .ended) == true)
    #expect(live.hear(item("new", 1, sequence: 2), at: 6, .open) == true)
    let adopted = live.adopt(read([item("a", 1)]), at: 4, over: [])
    #expect(adopted?.items == [item("a", 2), item("new", 1, sequence: 2)])
    #expect(adopted?.keptNewer == true)
  }

  @Test func aRowTheReadCoversIsTheReads() {
    var live = LiveRows()
    _ = live.hear(item("a", 1), at: 5, .open)
    let adopted = live.adopt(read([item("a", 2)]), at: 5, over: [])
    #expect(adopted?.items == [item("a", 2)] && adopted?.keptNewer == false)
    #expect(live.hear(item("a", 1), at: 5, .open) == false)
    #expect(live.hear(item("a", 3), at: 6, .open) == true)
  }

  @Test func aRowTheReadRepeatsIsNotANewerOne() {
    var live = LiveRows()
    _ = live.hear(item("a", 2), at: 5, .ended)
    #expect(live.adopt(read([item("a", 2)]), at: 4, over: [])?.keptNewer == false)
  }

  /// D-031: the history merge removes rows, and they must not linger.
  @Test func aRowTheReadLacksGoes() {
    var live = LiveRows()
    _ = live.hear(item("a", 1), at: 3, .ended)
    #expect(live.adopt(read([]), at: 3, over: [])?.items == [])
  }

  @Test func anOlderReadIsRefusedAndAnEqualOneTaken() {
    var live = LiveRows()
    #expect(live.adopt(read([item("a", 2)]), at: 5, over: []) != nil)
    #expect(live.adopt(read([item("a", 1)]), at: 4, over: []) == nil)
    #expect(live.adopt(read([item("a", 3)]), at: 5, over: [])?.items == [item("a", 3)])
  }

  /// A refused read leaves what is known: the last read's items, with what was heard since.
  @Test(arguments: [ThreadHistoryState.local, .onMac])
  func whatIsKnownOutlivesARefusedRead(history: ThreadHistoryState) {
    var live = LiveRows()
    let (a, b, c) = (item("a", 1), item("b", 1, sequence: 2), item("c", 1, sequence: 3))
    _ = live.adopt(read([a, b], history), at: 5, over: [])
    _ = live.hear(c, at: 6, .open)
    #expect(live.adopt(read([item("a", 0)], history), at: 4, over: []) == nil)
    #expect(live.over([]) == [a, b, c])
  }

  @Test func anUnplacedEventIsAlwaysWrittenAndTheNextReadDecides() {
    var live = LiveRows()
    _ = live.adopt(read([item("a", 1)]), at: 5, over: [])
    #expect(live.hear(item("a", 2), at: 5, .ended, unplaced: true) == true)
    #expect(live.adopt(read([item("a", 1)]), at: 5, over: [])?.items == [item("a", 1)])
  }

  @Test func aLocalReadForgetsWhatItCovers() {
    var live = LiveRows()
    for n in 1...100 { _ = live.hear(item("i\(n)", 1, sequence: n), at: n, .ended) }
    _ = live.adopt(read([]), at: 98, over: [])
    #expect(live.count == 2)
  }

  /// An `unfinished` event leaves the row's `heardAt` alone, so only its own sequence says it is covered.
  @Test func anUnfinishedEventIsCoveredByItsOwnSequence() {
    var live = LiveRows()
    _ = live.adopt(read([item("a", 3)]), at: 5, over: [])
    #expect(live.hear(item("a", 1), at: 4, .unfinished) == false)
  }

  // MARK: Pages

  @Test(arguments: [
    (LiveRows.End.open, 5, 1), (.open, 4, 2), (.ended, 9, 2), (.unfinished, 0, 1),
  ])
  func aPageAgainstALiveItemHeardAtFive(end: LiveRows.End, askedAt: Int, expected: Int) {
    var live = LiveRows()
    _ = live.hear(item("a", 2), at: 5, end)
    #expect(live.over([.init(item: item("a", 1), askedAt: askedAt)]) == [item("a", expected)])
  }

  /// A gap restates an old row: the row is replaced and is no longer ended, but it was heard when it was.
  @Test func aRestatedRowKeepsWhenItWasHeard() {
    var live = LiveRows()
    _ = live.hear(item("a", 1), at: 3, .ended)
    #expect(live.hear(item("a", 2), at: 9, .unfinished) == true)
    #expect(live.over([.init(item: item("a", 7), askedAt: 3)]) == [item("a", 7)])
    #expect(live.over([.init(item: item("a", 7), askedAt: 2)]) == [item("a", 2)])
  }

  /// An item that ended and then began again is open, so a page asked for since is the newer one.
  @Test func aLaterStartIsNoLongerEnded() {
    var live = LiveRows()
    _ = live.hear(item("a", 1), at: 3, .ended)
    _ = live.hear(item("a", 2), at: 4, .open)
    #expect(live.over([.init(item: item("a", 7), askedAt: 4)]) == [item("a", 7)])
  }

  /// Unless the history is local, the read holds only what was heard live: what it lacks stays, and what
  /// only it knows gives way to a page.
  @Test(arguments: [ThreadHistoryState.onMac, .loading])
  func aReadThatIsNotWholeRemovesNothing(history: ThreadHistoryState) {
    var live = LiveRows()
    _ = live.hear(item("heard", 1, sequence: 2), at: 3, .ended)
    let pages = [
      LiveRows.Page(item: item("old", 1), askedAt: 2),
      .init(item: item("only-read", 2, sequence: 3), askedAt: 2),
    ]
    let adopted = live.adopt(read([item("only-read", 1, sequence: 3)], history), at: 4, over: pages)
    #expect(
      adopted?.items == [item("old", 1), item("heard", 1, sequence: 2), item("only-read", 2, sequence: 3)])
  }

  @Test(arguments: [ThreadHistoryState.onMac, .loading])
  func aReadThatIsNotWholeDoesNotUndoANewerRow(history: ThreadHistoryState) {
    var live = LiveRows()
    _ = live.hear(item("a", 2), at: 5, .open)
    let adopted = live.adopt(read([item("a", 1)], history), at: 4, over: [])
    #expect(adopted?.items == [item("a", 2)])
    #expect(adopted?.keptNewer == true)
  }

  /// A covered event writes nothing, but that it ended still counts against a page.
  @Test func aCoveredEndStillCountsAgainstAPage() {
    var live = LiveRows()
    _ = live.adopt(read([item("a", 3)], .onMac), at: 5, over: [])
    #expect(live.hear(item("a", 2), at: 4, .ended) == false)
    #expect(live.over([.init(item: item("a", 1), askedAt: 9)]) == [item("a", 3)])
  }

  /// A read that is not whole can lack an item it covers. Its end must not leave the row as it began.
  @Test func aCoveredEndOfAnItemTheReadLacksBringsItsRow() {
    var live = LiveRows()
    _ = live.hear(item("a", 1), at: 3, .open)
    _ = live.adopt(read([], .onMac), at: 5, over: [])
    #expect(live.hear(item("a", 2), at: 4, .ended) == false)
    #expect(live.over([.init(item: item("a", 1), askedAt: 9)]) == [item("a", 2)])
  }

  @Test func aLocalReadIgnoresPages() {
    var live = LiveRows()
    let pages = [LiveRows.Page(item: item("old", 1), askedAt: 0)]
    #expect(live.adopt(read([item("a", 1)]), at: 1, over: pages)?.items == [item("a", 1)])
  }

  // MARK: The property

  /// A store writes versions and publishes them later, in order; reads are taken at random and delivered
  /// late. Not asserted: that a row never goes back, since a read may show a write before its event.
  @Test(arguments: UInt64(0)..<200)
  func aShownRowIsNeverBehindWhatWasHeardOrRead(seed: UInt64) {
    var random = SplitMix64(seed: seed)
    var live = LiveRows()
    var store: [String: Int] = [:]
    var shown: [String: Int] = [:]
    var unpublished: [DisplayItem] = []
    var published: [DisplayItem] = []
    var reads: [(rows: ThreadRead.Result, at: Int)] = []
    var (applied, taken) = (0, 0)
    func version(_ item: DisplayItem) -> Int { Int(item.payload["v"]?.numberValue ?? 0) }

    func applyNext() {
      guard applied < published.count else { return }
      let row = published[applied]
      applied += 1
      if live.hear(row, at: applied, .open) { shown[row.id] = version(row) }
    }
    func deliver(_ index: Int) {
      let read = reads.remove(at: index)
      guard let adopted = live.adopt(read.rows, at: read.at, over: []) else { return }
      taken = read.at
      shown = Dictionary(uniqueKeysWithValues: adopted.items.map { ($0.id, version($0)) })
    }

    for _ in 0..<200 {
      switch Int.random(in: 0..<5, using: &random) {
      case 0:
        let id = ["a", "b", "c"][Int.random(in: 0..<3, using: &random)]
        store[id, default: 0] += 1
        unpublished.append(item(id, store[id]!))
      case 1: if !unpublished.isEmpty { published.append(unpublished.removeFirst()) }
      case 2: reads.append((read(store.map { item($0.key, $0.value) }), published.count))
      case 3: if !reads.isEmpty { deliver(Int.random(in: 0..<reads.count, using: &random)) }
      default: applyNext()
      }
      let behind = published.prefix(max(applied, taken)).filter { shown[$0.id, default: 0] < version($0) }
      #expect(behind.isEmpty, "seed \(seed)")
      // What is known is always what shows, so a refused read can fall back to it.
      let known = Dictionary(uniqueKeysWithValues: live.over([]).map { ($0.id, version($0)) })
      #expect(known == shown, "seed \(seed)")
    }
    published += unpublished
    while applied < published.count { applyNext() }
    while !reads.isEmpty { deliver(0) }
    #expect(shown == store, "seed \(seed)")
  }
}
