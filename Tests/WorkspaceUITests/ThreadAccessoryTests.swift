import CoreText
import Foundation
import SwiftUI
import Testing

@testable import WorkspaceUI

private func item(_ id: String, _ priority: Int, _ text: String) -> ThreadAccessory {
  ThreadAccessory(id: id, priority: priority, symbol: "play.fill", text: text, tint: .muted, spokenLabel: id)
}
private let mac = ThreadRowMetrics.mac
private var three: [ThreadAccessory] {
  [item("c", 10, "+48 −6"), item("a", 30, "failed"), item("b", 20, "12")]
}
private func ids(_ line: CGFloat, reserves: Bool = true) -> [String] {
  ThreadAccessoryLayout.kept(three, line: line, metrics: mac, reservesStatus: reserves).map(\.id)
}

@Suite struct ThreadAccessoryTests {
  @Test func anItemIsItsGlyphAGapAndItsMonoText() {
    // Mac: 9 + 3 + 0.6 * 10.5 per character, rounded up.
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, "2"), metrics: mac) == 19)  // 18.3
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, "12"), metrics: mac) == 25)  // 24.6
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, "failed"), metrics: mac) == 50)  // 49.8
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, ""), metrics: mac) == 9)  // the glyph alone
    // iPhone: 10 + 3 + 0.6 * 12 per character; Dynamic Type scales the whole item.
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, "2"), metrics: .phone) == 21)  // 20.2
    #expect(ThreadAccessoryLayout.width(of: item("x", 0, "2"), metrics: .phone, scale: 1.5) == 31)  // 30.3
    #expect(ThreadAccessoryLayout.run(three, metrics: mac) == CGFloat(50 + 50 + 25 + 16))
    #expect(ThreadAccessoryLayout.run([], metrics: mac) == 0)
  }

  @Test func theLowestPriorityDropsUntilTheStatusKeepsFortyPercent() {
    // The Mac's line is 208 (x 16 to 224): the run may take 208 * 0.6 - 8 = 116.8.
    #expect(ids(208) == ["b", "a"])  // all three are 141; without c, 83
    #expect(ids(250) == ["c", "b", "a"])  // 250 * 0.6 - 8 = 142
    #expect(ids(120) == ["a"])  // budget 64: a is 50, a and b 83
    #expect(ids(1000) == ["c", "b", "a"])
  }

  @Test func aHighPriorityItemThatCannotFitDropsEverything() {
    // Budget 46: a (50) does not fit, and b (25) is not drawn in its place.
    #expect(ids(90) == [])
  }

  @Test func aLineWithNoWidthKeepsNothing() {
    #expect(ids(0) == [] && ids(-10) == [] && ids(13) == [])
    #expect(ThreadAccessoryLayout.kept([], line: 208, metrics: mac) == [])
  }

  @Test func aRepeatedIdIsKeptOnce() {
    let twice = [item("a", 30, "2"), item("a", 5, "9999")]
    #expect(ThreadAccessoryLayout.kept(twice, line: 208, metrics: mac) == [twice[0]])
  }

  @Test func equalPrioritiesKeepTheSmallerIdAndTheOrderIsStable() {
    let pair = [item("z", 1, "failed"), item("m", 1, "failed")]
    // Budget 64 holds one 50 pt item: "m".
    #expect(ThreadAccessoryLayout.kept(pair, line: 120, metrics: mac).map(\.id) == ["m"])
    #expect(ThreadAccessoryLayout.kept(pair.reversed(), line: 120, metrics: mac).map(\.id) == ["m"])
  }

  @Test func onItsOwnLineTheRunMayFillIt() {
    #expect(ids(141, reserves: false) == ["c", "b", "a"])
    #expect(ids(140, reserves: false) == ["b", "a"])
  }

  @Test func theStatusAlwaysKeepsItsShareAndNoItemIsNarrowed() {
    let byPriority = three.sorted { ($0.priority, $1.id) > ($1.priority, $0.id) }
    for metrics in [ThreadRowMetrics.mac, .phone] {
      for line in stride(from: CGFloat(0), through: 430, by: 1) {
        let kept = ThreadAccessoryLayout.kept(three, line: line, metrics: metrics)
        // Leading to trailing, the kept run is the highest priorities, reversed.
        #expect(kept.reversed() == Array(byPriority.prefix(kept.count)), "\(line)")
        guard !kept.isEmpty else { continue }
        let run = ThreadAccessoryLayout.run(kept, metrics: metrics)
        #expect(line - metrics.columnGap - run >= ThreadAccessoryLayout.statusShare * line, "\(line)")
      }
    }
  }

  /// The arithmetic stands on the bundled face: every glyph the accessories use is 0.6 em wide.
  @Test func jetBrainsMonoAdvancesSixTenthsOfAnEm() {
    #expect(LLAFonts.register())
    for name in [LLAFonts.monoRegular, LLAFonts.monoSemiBold] where LLAFonts.isAvailable(name) {
      let font = CTFontCreateWithName(name as CFString, 100, nil)
      for character in "0189+−failed" {
        var glyph = CGGlyph()
        var unit = Array(String(character).utf16)
        #expect(CTFontGetGlyphsForCharacters(font, &unit, &glyph, 1), "\(character)")
        let advance = CTFontGetAdvancesForGlyphs(font, .horizontal, &glyph, nil, 1)
        #expect(abs(advance - 100 * ThreadAccessoryLayout.monoAdvance) < 0.01, "\(name) \(character)")
      }
    }
  }

  @MainActor @Test func noThreadHasAnAccessoryYet() async throws {
    let model = try await ListFixture.model(extra: [ListFixture.approving])
    #expect(model.threads.allSatisfy { model.accessories(for: $0).isEmpty })
  }
}
