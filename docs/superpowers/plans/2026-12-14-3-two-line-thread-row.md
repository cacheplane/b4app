# Two-Line Thread Row Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Full-size thread rows draw on two lines (title and mark, then a status phrase and an empty, tested accessories slot) on the Mac and the iPhone, with the new `LLA.Color.subtle` token for the status.

**Architecture:** Row size becomes a pure function of the thread (`ThreadRowSize.of`), not of where the list draws it, so `ThreadListView`'s place-based `tiny` goes. The row's drawing moves into `ThreadRowContent`, a view of plain values that tests host directly; `ThreadRow` keeps the button, fill, hover, trace and menus. The accessories slot is a value type (`ThreadAccessory`), a pure fitting function (`ThreadAccessoryLayout.kept`) that works from arithmetic widths (JetBrains Mono is monospaced), and a run view; the model returns no accessories yet.

**Tech Stack:** Swift 6, SwiftUI (macOS 26, iOS 26), Swift Testing (`Tests/WorkspaceUITests`, runs on the Mac), XCUITest (`Tests/iOSLayout`, runs on the iPhone Simulator).

**Spec:** `docs/superpowers/specs/2026-12-14-background-tasks-design.md`, sections "The thread row", "What the owner decided" and "Order of work" step 1; mockups `docs/superpowers/specs/2026-12-14-background-tasks/thread-rows-polished.html` and `thread-rows-status-grey.html` (the text wins). Shared names: `docs/superpowers/plans/2026-12-14-background-tasks-interfaces.md`.

## Global Constraints

- **Assumes `docs/superpowers/specs/2026-12-14-remove-density-setting-design.md` has landed.** Dense is the only layout: on the Mac a quiet thread is a tiny row (20 pt, 11 pt title, 8 pt mark). Before Task 1, check: `grep -rn 'viewSettings.density' Sources/WorkspaceUI` prints nothing. If it prints anything, stop; this plan is out of order.
- The density plan (`docs/superpowers/plans/2026-12-14-1-remove-density-setting.md`) deletes `WorkspaceModel.tightQuietRows`, makes `ThreadListView.tiny(_ place: RowPlace)` a function of the place alone (macOS only), renames `DisplaySettingsTests` to `QuietRowsTests` and `denseSidebarDrawsQuietRowsTight` to `sidebarDrawsQuietRowsTight`, and rewrites `ThreadListHeightTests`. This plan starts from that tree and removes `RowPlace` and `tiny(_:)` altogether: which list draws a row (the Mac's stacks, or the phone's `FlatThreadRows`) says only whether a quiet row is tiny (`ThreadRow.quietIsTiny`); the thread says whether it is quiet.
- Line numbers in this plan are from commit dfcefc4b, before the density removal. The symbol names are what to go by.
- This is step 1 only. `runningTasks`, `failedTasks`, `BackgroundTask` and every real accessory belong to later plans. `WorkspaceModel.accessories(for:)` returns `[]`.
- Never rename a name from the interfaces file: `LLA.Color.subtle`, `LLA.Palette.subtle`, `ThreadAccessory` (its six fields and `Tint`), `WorkspaceModel.accessories(for:)`.
- Mac full-size row: 44 pt = 6 + 16 (title, Hanken 13) + 2 + 14 (status, Hanken 11) + 6. Content spans x 16 to 224 of the 240 pt sidebar; 8 pt between the columns.
- iPhone full-size row: 60 pt at the default text size = 9 + 22 (title) + 2 + 18 (status, Hanken 13) + 9, inside the 16 pt margins; 10 pt between the columns.
- Quiet rows stay one line: the Mac's 20 pt tiny row, the iPhone's 44 pt row.
- The fill, the hover, the arrival trace, the shimmer, the quiet fade and the title's weight rules do not change.
- Status colour: `subtle`, light `#6F6F73`, dark `#86868A`. The accessories' text and the tiny rows keep `muted`.
- `Sources/WorkspaceUI` rules (AGENTS.md): no literal colour or font name outside `Theme/`; the UI never touches processes, sockets, files or secrets.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift` passes before every commit.
- One pull request. The decision number is taken when it opens: `Scripts/docs-index.sh --next`.

**Rulings this plan makes where the spec, the mockups and the code disagree** (each goes in the decision file, Task 6):

1. *The iPhone title stays 17 pt.* The spec's "title 16" and the mockup's 16 px do not match the code: `LLATypeScale.phone.row` is 17 (pinned by `ThemeTests.phoneTypeScaleMeetsTheHIG`), and the quiet row the spec calls "unchanged" uses it. The title keeps `LLAFont.row` in the 22 pt line; the 60 pt sum is unchanged.
2. *Size is by state, everywhere.* Today tiny is by place (`ThreadListView.RowPlace`): a working thread in the lower list is tiny, and quiet threads under "By environment" and in the archived block are 28 pt. The spec's rule is by state, so on the Mac a working row is 44 pt wherever it is drawn, and a quiet row is 20 pt in every arrangement and in the archived block.
3. *A held selected thread keeps its size.* Size follows the state the list ranks the thread by (`ListLayout.rank`), so the thread the owner is reading does not shrink from 44 to 20 pt and pull the rows below it up when it is marked read. Its mark, title and status show the real state ("Read").
4. *Two lines, not a CSS grid.* The mockup's `grid-template-columns: minmax(0,1fr) auto` would shorten the title by the accessories' width. Each line is its own leading/trailing pair sharing both edges, so the title only gives way to the mark.
5. *"Working · 3 agents" is the mockup's.* The status is `model.reasonLine(for:)` as it is today.
6. *Only the glyph is coloured.* The mockup colours the word "failed"; the text says the glyph only.

## Review Focus

1. A long title with a long status ("Not confirmed while your Mac is offline") in a 208 pt line: both truncate on one line, the row stays 44 pt. Test in Task 4 (`aFullRowIsFortyFourPointsWhateverItHolds`).
2. Accessories that cannot fit (one item wider than 60% of the line, a zero or negative line width, two items with one id): nothing truncates, nothing overlaps the status, no crash. Tests in Task 3 (`aHighPriorityItemThatCannotFitDropsEverything`, `aLineWithNoWidthKeepsNothing`, `aRepeatedIdIsKeptOnce`).
3. The selected thread is read while the owner looks at it: its row keeps its height. Test in Task 2 (`aHeldSelectedThreadKeepsItsSize`).
4. The iPhone at the largest accessibility text size: the row grows, the status is not clipped to nothing, the row can still be tapped. Test in Task 5 (`testLargestTextGrowsTheRow`).
5. An archived thread with an unread reply, and a quiet thread under "By environment": sized by state like any other row. Tests in Task 4 (`archivedRowsAreSizedByState`, `byEnvironmentSizesRowsByState`).

---

## File Structure

| File | Change | Responsibility |
|---|---|---|
| `Sources/WorkspaceUI/Theme/LLATheme.swift` | modify | `subtle` and `workingGlyph` tokens |
| `Sources/WorkspaceUI/Theme/ThreadRowMetrics.swift` | create | the row's numbers for both platforms; `ThreadRowSize` and its one rule |
| `Sources/WorkspaceUI/Theme/LLAFonts.swift` | modify | `rowStatus`, `rowAccessory` |
| `Sources/WorkspaceUI/ThreadAccessory.swift` | create | `ThreadAccessory`, `ThreadAccessoryLayout`, `WorkspaceModel.accessories(for:)` |
| `Sources/WorkspaceUI/ThreadRowContent.swift` | create | what a row draws inside its fill: one line or two, and the accessories run |
| `Sources/WorkspaceUI/ThreadListView.swift` | modify | `ThreadRow` hosts `ThreadRowContent`; `RowPlace`, `tiny(_:tight:)` and the `tiny` parameters go; the spoken label |
| `Tests/WorkspaceUITests/ThreadAccessoryTests.swift` | create | the fitting rule, widths, the mono advance |
| `Tests/WorkspaceUITests/ThreadRowTests.swift`, `ThemeTests.swift`, `ThreadListHeightTests.swift`, `SnapshotTests.swift` | modify | metrics, contrast, drawn heights, renders |
| `Tests/iOSLayout/Harness/LayoutApp.swift`, `Tests/iOSLayout/UITests/ThreadRowLayoutTests.swift`, `Tests/iOSLayout/README.md` | modify, create, modify | the iPhone's 60 and 44 pt rows on the Simulator |
| `docs/decisions/D-NNN-the-thread-row-has-two-lines.md`, `docs/verification/YYYY-MM-DD-two-line-thread-row.md`, `AGENTS.md`, `docs/milestones.md` | create, create, modify, modify | the record |

---

### Task 1: The `subtle` and `workingGlyph` tokens

**Files:**
- Modify: `Sources/WorkspaceUI/Theme/LLATheme.swift:51-97` (`Palette`, `Color`)
- Test: `Tests/WorkspaceUITests/ThemeTests.swift` (`contrast` at 165-180, `dynamicColorsResolveOffTheMainActor` at 26-44)

**Interfaces:**
- Produces: `LLA.Palette.subtle = Dynamic(light: 0x6F6F73, dark: 0x86868A)`, `LLA.Color.subtle`; `LLA.Palette.workingGlyph = Dynamic(light: 0x5F7A10, dark: 0xB4CE37)`, `LLA.Color.workingGlyph` (the running accessory's glyph: the lime is 1.66:1 on the light surface, so light mode takes the mockup's darker lime).

- [ ] **Step 1: Write the failing tests** in `ThemeTests`

```swift
/// The status line's grey: a step lighter than `muted`, still 4.5:1 on the sidebar's surface and on
/// the phone's list background. On the selected row's fill it falls short; that pair is accepted.
@Test func subtleIsAStepLighterThanMutedAndClearsTextContrastOnSurface() {
  let p = LLA.Palette.self
  #expect(p.subtle.light == 0x6F6F73 && p.subtle.dark == 0x86868A)
  for bg in [p.surface, p.bg] {
    #expect(LLA.contrast(p.subtle.light, bg.light) >= 4.5)
    #expect(LLA.contrast(p.subtle.dark, bg.dark) >= 4.5)
    #expect(LLA.contrast(p.subtle.light, bg.light) < LLA.contrast(p.muted.light, bg.light))
    #expect(LLA.contrast(p.subtle.dark, bg.dark) < LLA.contrast(p.muted.dark, bg.dark))
  }
  // The accepted exception: the selected fill (`surfaceRaised`). Under 4.5:1, never under 4:1.
  // A palette change that moves either bound must come back to this test and the decision.
  for (fg, bg) in [(p.subtle.light, p.surfaceRaised.light), (p.subtle.dark, p.surfaceRaised.dark)] {
    #expect(LLA.contrast(fg, bg) < 4.5)
    #expect(LLA.contrast(fg, bg) >= 4.0)
  }
}

/// The accessory glyph's running tint clears the 3:1 graphics floor on the row and on its selected fill.
@Test func theRunningGlyphClearsTheGraphicsFloor() {
  let p = LLA.Palette.self
  #expect(p.workingGlyph.light == 0x5F7A10 && p.workingGlyph.dark == 0xB4CE37)
  for bg in [p.surface, p.surfaceRaised, p.bg] {
    #expect(LLA.contrast(p.workingGlyph.light, bg.light) >= 3)
    #expect(LLA.contrast(p.workingGlyph.dark, bg.dark) >= 3)
  }
}
```

Also add `LLA.Palette.subtle` and `LLA.Palette.workingGlyph` to the list in `dynamicColorsResolveOffTheMainActor` and change its count to `15`.

Expected ratios, for the reviewer: subtle on surface 4.67 light and 4.99 dark; on `bg` 5.00 and 5.36; on `surfaceRaised` 4.24 and 4.49. The spec's "nudged as dark as needed" needs no nudge: `#6F6F73` already clears 4.5:1.

- [ ] **Step 2: Run to see them fail**

Run: `swift test --filter ThemeTests`
Expected: FAIL to compile, "type 'LLA.Palette' has no member 'subtle'".

- [ ] **Step 3: Add the two tokens** to `LLA.Palette` (after `muted` and after `working`) and `LLA.Color`, each with a one-line doc comment saying what draws with it.

- [ ] **Step 4: Run to see them pass**

Run: `swift test --filter ThemeTests`
Expected: PASS.

- [ ] **Step 5: Commit**

```bash
git add Sources/WorkspaceUI/Theme/LLATheme.swift Tests/WorkspaceUITests/ThemeTests.swift
git commit -m "feat(theme): subtle, the status line's grey, and the running glyph's tint"
```

---

### Task 2: Row metrics, the size rule and the two fonts

**Files:**
- Create: `Sources/WorkspaceUI/Theme/ThreadRowMetrics.swift`
- Modify: `Sources/WorkspaceUI/Theme/LLAFonts.swift:187-193` (beside `row` and `rowTiny`)
- Modify: `Sources/WorkspaceUI/ThreadListView.swift:16-50` (the `WorkspaceModel` extension under "Presentation logic")
- Test: `Tests/WorkspaceUITests/ThreadRowTests.swift`

**Interfaces:**
- Consumes: `ListLayout.rank(_:selection:)`, `ListLayout.Selection` (`Sources/WorkspaceUI/ListLayout.swift:18-21, 145-149`); `WorkspaceModel.selectionHold` (`WorkspaceModel.swift:282`).
- Produces:

```swift
/// A full-size thread row's numbers. `current` is this platform's.
struct ThreadRowMetrics: Equatable, Sendable {
  var height: CGFloat            // 44 mac, 60 phone
  var verticalPadding: CGFloat   // 6, 9
  var titleLine: CGFloat         // 16, 22
  var lineGap: CGFloat           // 2, 2
  var statusLine: CGFloat        // 14, 18
  var columnGap: CGFloat         // 8, 10
  var statusSize: CGFloat        // 11, 13
  var statusStyle: Font.TextStyle     // .caption2, .footnote
  var accessoryGlyph: CGFloat    // 9, 10
  var accessoryText: CGFloat     // 10.5, 12
  var accessoryStyle: Font.TextStyle  // .caption2, .caption
  var accessoryInnerGap: CGFloat // 3, 3 (glyph to text)
  var accessorySpacing: CGFloat  // 8, 8 (item to item)
  static let mac: ThreadRowMetrics
  static let phone: ThreadRowMetrics
  static var current: ThreadRowMetrics { get }   // #if os(iOS) .phone, else .mac
}

enum ThreadRowSize: Equatable, Sendable {
  case full, quiet
  /// The one place that decides which rows are full-size. `rank` is the state the list ranks the
  /// thread by (`ListLayout.rank`), so a held selected thread keeps its size.
  static func of(_ thread: ConversationThread, selection: ListLayout.Selection?) -> ThreadRowSize
}

extension LLAFont {
  static var rowStatus: Font      // sans(metrics.statusSize, relativeTo: metrics.statusStyle)
  static var rowAccessory: Font   // mono(metrics.accessoryText, relativeTo: metrics.accessoryStyle)
}

extension WorkspaceModel {
  func rowSize(for thread: ConversationThread) -> ThreadRowSize
}
```

- [ ] **Step 1: Write the failing tests** in `ThreadRowTests`

```swift
@Test func theFullRowsLinesAddUpOnBothPlatforms() {
  let mac = ThreadRowMetrics.mac
  #expect([mac.verticalPadding, mac.titleLine, mac.lineGap, mac.statusLine] == [6, 16, 2, 14])
  #expect(mac.verticalPadding * 2 + mac.titleLine + mac.lineGap + mac.statusLine == 44)
  #expect(mac.height == 44 && mac.columnGap == 8 && mac.statusSize == 11)
  let phone = ThreadRowMetrics.phone
  #expect([phone.verticalPadding, phone.titleLine, phone.lineGap, phone.statusLine] == [9, 22, 2, 18])
  #expect(phone.verticalPadding * 2 + phone.titleLine + phone.lineGap + phone.statusLine == 60)
  #expect(phone.height == 60 && phone.columnGap == 10 && phone.statusSize == 13)
  // The accessories: a 9 pt glyph and 10.5 pt mono on the Mac, 10 and 12 on the phone, 8 pt apart.
  #expect(mac.accessoryGlyph == 9 && mac.accessoryText == 10.5 && mac.accessorySpacing == 8)
  #expect(phone.accessoryGlyph == 10 && phone.accessoryText == 12 && phone.accessorySpacing == 8)
  // Apple's 11 pt floor holds on the phone; the Mac's row is on the 2 pt grid.
  #expect(phone.statusSize >= 11 && phone.accessoryText >= 11)
  #expect(ThreadRowMetrics.current == .mac)  // this target runs on the Mac
  // The quiet rows are unchanged.
  #expect(LLA.Metrics.threadRowTiny == 20 && LLA.Metrics.threadRow == 28)
}

@Test func everyStateButQuietIsFullSize() {
  for state in ThreadState.allCases {
    let thread = Self.thread(in: state)   // one ListFixture.thread per state; see ThreadListHeightTests' helpers
    #expect(Attention.state(of: thread) == state)
    #expect(ThreadRowSize.of(thread, selection: nil) == (state == .quiet ? .quiet : .full), "\(state)")
  }
}

@Test func aHeldSelectedThreadKeepsItsSize() {
  let read = Self.thread(in: .quiet)
  let held = ListLayout.Selection(threadId: read.id, held: .finished)
  #expect(ThreadRowSize.of(read, selection: held) == .full)
  // Selected with no hold, or another thread selected: quiet.
  #expect(ThreadRowSize.of(read, selection: ListLayout.Selection(threadId: read.id, held: nil)) == .quiet)
  #expect(ThreadRowSize.of(read, selection: ListLayout.Selection(threadId: "other", held: .approve)) == .quiet)
}
```

`Self.thread(in:)` builds, with `ListFixture.thread`: approve (`status: .waitingForUser, pending: 1` with `pendingApprovals` as `ListFixture.approving` sets it), reply (`.waitingForUser, pending: 1`), failed (`.terminal`, `.failed`), finished (`.terminal`, `.completed`, unread), working (`.running`), quiet (`.terminal`, `.completed`, `read:` the turn).

- [ ] **Step 2: Run to see them fail**

Run: `swift test --filter ThreadRowTests`
Expected: FAIL to compile, "cannot find 'ThreadRowMetrics' in scope".

- [ ] **Step 3: Write `ThreadRowMetrics.swift`** with the values above. `ThreadRowSize.of` is `ListLayout.rank(thread, selection: selection) == .quiet ? .quiet : .full`, with this comment on that line: `// Background tasks (a later plan) add: || runningTasks > 0 || failedTasks > 0`.

- [ ] **Step 4: Add `LLAFont.rowStatus` and `LLAFont.rowAccessory`** (internal, computed from `ThreadRowMetrics.current`), and `WorkspaceModel.rowSize(for:)`, which passes `selectedThreadId.map { ListLayout.Selection(threadId: $0, held: selectionHold) }`, the same selection `listLayout` builds (`WorkspaceModel.swift:518-523`).

- [ ] **Step 5: Run to see them pass**

Run: `swift test --filter ThreadRowTests`
Expected: PASS.

- [ ] **Step 6: Commit**

```bash
git add Sources/WorkspaceUI/Theme/ThreadRowMetrics.swift Sources/WorkspaceUI/Theme/LLAFonts.swift \
  Sources/WorkspaceUI/ThreadListView.swift Tests/WorkspaceUITests/ThreadRowTests.swift
git commit -m "feat(ui): the two-line row's metrics and the rule for which rows are full-size"
```

---

### Task 3: `ThreadAccessory` and the fitting rule

**Files:**
- Create: `Sources/WorkspaceUI/ThreadAccessory.swift`
- Test: `Tests/WorkspaceUITests/ThreadAccessoryTests.swift` (create)

**Interfaces:**
- Consumes: `ThreadRowMetrics` (Task 2).
- Produces:

```swift
struct ThreadAccessory: Identifiable, Equatable, Sendable {
  enum Tint: Sendable { case running, danger, muted }
  var id: String
  /// Larger is kept longer. Ties are broken by `id`, smaller first.
  var priority: Int
  var symbol: String        // an SF Symbol name
  var text: String          // a figure or one word, drawn in JetBrains Mono; may be empty
  var tint: Tint            // the glyph's colour; the text is always muted
  var spokenLabel: String   // "2 background tasks running"
}

enum ThreadAccessoryLayout {
  /// The least share of line two the status keeps while any accessory is drawn.
  static let statusShare: CGFloat = 0.4
  /// JetBrains Mono's advance, in ems: every glyph is 600 of 1000 units wide.
  static let monoAdvance: CGFloat = 0.6

  /// One item's width: the glyph, and for a non-empty text the inner gap and `text.count` advances,
  /// times `scale` (Dynamic Type; 1 on the Mac), rounded up to a whole point.
  static func width(of item: ThreadAccessory, metrics: ThreadRowMetrics, scale: CGFloat = 1) -> CGFloat

  /// The run's width: the items' widths and `accessorySpacing * scale` between them; 0 for none.
  static func run(_ items: [ThreadAccessory], metrics: ThreadRowMetrics, scale: CGFloat = 1) -> CGFloat

  /// The accessories line two draws on a line `line` wide, leading to trailing (lowest priority
  /// first, so the highest sits on the trailing edge and stays put as others drop).
  /// With `reservesStatus`, the run and `columnGap` must leave the status `statusShare` of the line;
  /// without it (accessibility text sizes, where the run has its own line) the run may fill the line.
  static func kept(
    _ items: [ThreadAccessory], line: CGFloat, metrics: ThreadRowMetrics, scale: CGFloat = 1,
    reservesStatus: Bool = true
  ) -> [ThreadAccessory]
}

extension WorkspaceModel {
  /// What a thread's row carries in its accessories slot, any order. None yet: background tasks add
  /// the running and failed markers.
  func accessories(for thread: ConversationThread) -> [ThreadAccessory]   // returns []
}
```

The algorithm of `kept`, which the signature does not fix: drop every item whose `id` an earlier item had; sort by `priority` descending, then `id` ascending; take the longest prefix whose `run` is at most the budget, where the budget is `line * (1 - statusShare) - metrics.columnGap` with `reservesStatus` and `line` without; return that prefix reversed. Priority is strict: when the first item alone is over the budget, nothing is kept, even if a later, narrower one would fit. No item is ever narrowed.

- [ ] **Step 1: Write the failing tests** in `ThreadAccessoryTests` (`@Suite struct`, `@testable import WorkspaceUI`)

```swift
private func item(_ id: String, _ priority: Int, _ text: String) -> ThreadAccessory {
  ThreadAccessory(id: id, priority: priority, symbol: "play.fill", text: text, tint: .muted, spokenLabel: id)
}
private let mac = ThreadRowMetrics.mac
private var three: [ThreadAccessory] { [item("c", 10, "+48 −6"), item("a", 30, "failed"), item("b", 20, "12")] }
private func ids(_ line: CGFloat, reserves: Bool = true) -> [String] {
  ThreadAccessoryLayout.kept(three, line: line, metrics: mac, reservesStatus: reserves).map(\.id)
}

@Test func anItemIsItsGlyphAGapAndItsMonoText() {
  // Mac: 9 + 3 + 0.6 * 10.5 per character, rounded up.
  #expect(ThreadAccessoryLayout.width(of: item("x", 0, "2"), metrics: mac) == 19)        // 18.3
  #expect(ThreadAccessoryLayout.width(of: item("x", 0, "12"), metrics: mac) == 25)       // 24.6
  #expect(ThreadAccessoryLayout.width(of: item("x", 0, "failed"), metrics: mac) == 50)   // 49.8
  #expect(ThreadAccessoryLayout.width(of: item("x", 0, ""), metrics: mac) == 9)          // the glyph alone
  // iPhone: 10 + 3 + 0.6 * 12 per character; Dynamic Type scales the whole item.
  #expect(ThreadAccessoryLayout.width(of: item("x", 0, "2"), metrics: .phone) == 21)     // 20.2
  #expect(ThreadAccessoryLayout.width(of: item("x", 0, "2"), metrics: .phone, scale: 1.5) == 31)  // 30.3
  #expect(ThreadAccessoryLayout.run(three, metrics: mac) == 50 + 50 + 25 + 16)
  #expect(ThreadAccessoryLayout.run([], metrics: mac) == 0)
}

@Test func theLowestPriorityDropsUntilTheStatusKeepsFortyPercent() {
  // The Mac's line is 208 (x 16 to 224): the run may take 208 * 0.6 - 8 = 116.8.
  #expect(ids(208) == ["b", "a"])           // all three are 141; without c, 83
  #expect(ids(250) == ["c", "b", "a"])      // 250 * 0.6 - 8 = 142
  #expect(ids(120) == ["a"])                // budget 64: a is 50, a and b 83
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
  for metrics in [ThreadRowMetrics.mac, .phone] {
    for line in stride(from: CGFloat(0), through: 430, by: 1) {
      let kept = ThreadAccessoryLayout.kept(three, line: line, metrics: metrics)
      guard !kept.isEmpty else { continue }
      let run = ThreadAccessoryLayout.run(kept, metrics: metrics)
      #expect(line - metrics.columnGap - run >= ThreadAccessoryLayout.statusShare * line, "\(line)")
      #expect(kept.allSatisfy { three.contains($0) })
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
```

- [ ] **Step 2: Run to see them fail**

Run: `swift test --filter ThreadAccessoryTests`
Expected: FAIL to compile, "cannot find 'ThreadAccessory' in scope".

- [ ] **Step 3: Write `ThreadAccessory.swift`**: the value type, `ThreadAccessoryLayout` by the algorithm above, and `WorkspaceModel.accessories(for:)` returning `[]`.

- [ ] **Step 4: Run to see them pass**

Run: `swift test --filter ThreadAccessoryTests`
Expected: PASS, 10 tests.

- [ ] **Step 5: Commit**

```bash
git add Sources/WorkspaceUI/ThreadAccessory.swift Tests/WorkspaceUITests/ThreadAccessoryTests.swift
git commit -m "feat(ui): thread accessories and the rule that fits them beside the status"
```

---

### Task 4: The row draws two lines

**Files:**
- Create: `Sources/WorkspaceUI/ThreadRowContent.swift`
- Modify: `Sources/WorkspaceUI/ThreadListView.swift`: `ThreadRow` (93-245), `ThreadListView.RowPlace` and `tiny(_:)` (326-351, 377-379), `macList` and `macLower` (381-436), `ThreadRows` (441-453), `EnvironmentGroupsView` (787), the comment at 505
- Modify: `Sources/WorkspaceUI/ListLayout.swift:41-42` (the `Lower` comment)
- Test: `Tests/WorkspaceUITests/ThreadRowTests.swift`, `Tests/WorkspaceUITests/ThreadListHeightTests.swift`, `Tests/WorkspaceUITests/ThreadListTests.swift`, `Tests/WorkspaceUITests/SnapshotTests.swift`, `Tests/WorkspaceUITests/QuietRowsTests.swift` (`onlyTheQuietPlacesAreTight`)

**Interfaces:**
- Consumes: `ThreadRowMetrics`, `ThreadRowSize`, `LLAFont.rowStatus`, `LLAFont.rowAccessory`, `WorkspaceModel.rowSize(for:)` (Task 2); `ThreadAccessory`, `ThreadAccessoryLayout.kept`, `WorkspaceModel.accessories(for:)` (Task 3); `LLA.Color.subtle`, `LLA.Color.workingGlyph` (Task 1); `WorkspaceModel.reasonLine(for:)` (`WorkspaceModel.swift:548-571`).
- Produces:

```swift
/// What a thread row draws inside its fill, from plain values: `full` is the title and the mark over
/// the status and the accessories; `quiet` is the title and the mark on one line (`tiny` on the Mac).
struct ThreadRowContent: View {
  var title: String              // already "Untitled" when empty
  var state: ThreadState         // the real state: the mark, the title's weight, colour and shimmer
  var size: ThreadRowSize
  var tiny: Bool = false         // quiet rows only
  var status: String = ""
  var accessories: [ThreadAccessory] = []
  var acknowledged: Bool = false
  var quietOpacity: Double = 1
  var metrics: ThreadRowMetrics = .current
}

extension ThreadRow {
  // `var tiny` is replaced by `var quietIsTiny = false`: whether this list draws its quiet rows tiny.
  // The row sizes itself: `model.rowSize(for:)`, and tiny when that is `.quiet` and `quietIsTiny`.
  static func accessibilityLabel(
    model: WorkspaceModel, thread: ConversationThread, accessories: [ThreadAccessory]
  ) -> String
  static func accessibilityLabel(model: WorkspaceModel, thread: ConversationThread) -> String  // kept
}
```

**Layout decisions for `ThreadRowContent`:**

- Full, at a non-accessibility text size: a `VStack(alignment: .leading, spacing: lineGap)` of two `HStack(spacing: columnGap)`, padded `verticalPadding` top and bottom. Line one is the title (`maxWidth: .infinity`, leading) and `ThreadMark`, in a frame `titleLine` high. Line two is the status (`maxWidth: .infinity`, leading) and, when any accessory is kept, the run, in a frame `statusLine` high. On the Mac the content is a frame exactly `metrics.height` high; on the iPhone `minHeight: metrics.height`.
- The title is `ThreadRow`'s `title(state:)` and `titleFont` moved here unchanged (`LLAFont.row` or `rowMedium`, `rowTiny` or `rowTinyMedium` when tiny; `workingShimmer`; muted and `quietOpacity` when `state == .quiet`; `lineLimit` 3 at accessibility sizes, else 1).
- The status: `LLAFont.rowStatus`, `LLA.Color.subtle`, `lineLimit(1)`, tail truncation, lower `layoutPriority` than the run so it truncates first.
- The run: an `HStack(spacing: accessorySpacing * scale)` of the kept items. An item is `Image(systemName: symbol)` at `.system(size: accessoryGlyph * scale)` in a square frame of that side, tinted (`running` → `workingGlyph`, `danger` → `danger`, `muted` → `muted`), then the text in `LLAFont.rowAccessory`, `LLA.Color.muted`, `lineLimit(1)`, `fixedSize()`; the item's frame is exactly `ThreadAccessoryLayout.width(of:metrics:scale:)` wide, trailing-aligned.
- The line's width: `@State private var lineWidth: CGFloat = 0`, set by `.onGeometryChange(for: CGFloat.self) { $0.size.width }` on line two. Attach it only when `accessories` is not empty, so rows without accessories (every row in this pull request) hold no measurement.
- Dynamic Type (iPhone): `@ScaledMetric(relativeTo: .body)` for `titleLine`, `@ScaledMetric(relativeTo: metrics.statusStyle)` for `statusLine`, and a `@ScaledMetric(relativeTo: metrics.accessoryStyle) var scale: CGFloat = 1` passed to `width` and `kept`. The two line frames are fixed heights below the accessibility sizes, so the default size is exactly 60 pt and larger sizes grow by the scaled lines.
- At `dynamicTypeSize.isAccessibilitySize`: the line frames become `minHeight`, the status takes `lineLimit(2)`, and the run moves to a third line under the status, leading-aligned, fitted with `reservesStatus: false`.
- Quiet: one `HStack(spacing: metrics.columnGap)` of the title and the mark, as today. A tiny row's 8 pt mark is centred in a column `LLA.Metrics.mark` (12 pt) wide, so every mark in the list shares one column (centre x 218 on the Mac). Height: `LLA.Metrics.threadRowTiny` when tiny, else `minHeight: LLA.Metrics.threadRow` with the iPhone's 6 pt vertical padding, as today.
- `ThreadRowContent` sets no accessibility label; `ThreadRow`'s label on the button covers it.

**`ThreadRow`:** computes `let size = model.rowSize(for: thread)` and `let tiny = size == .quiet && quietIsTiny`, and hosts `ThreadRowContent(title:state:size:tiny:status: model.reasonLine(for: thread), accessories: model.accessories(for: thread), acknowledged:quietOpacity:)` inside the same `.padding(.horizontal, Self.contentInset)`, fill, `arrivalTrace`, `contentShape` and hover it has now. The `#if os(iOS) .padding(.vertical, 6)` and the `minHeight` frame move into the content's quiet branch. Everything from `.buttonStyle(.llaRow)` down is untouched; the identifier stays `thread-row` and the value `model.threadState(thread).rawValue`.

**The spoken label:** `[Pinned], title, [the state's spoken label unless the reason starts with it], the reason, each accessory's spokenLabel (highest priority first; every accessory, kept or dropped), the connection's label, [the connection's trouble]`. With no accessories it is today's string, character for character.

**The list:** delete `RowPlace` and `ThreadListView.tiny(_:)`, and the `tiny` parameter of `ThreadRows`. `ThreadRows` (used only by the Mac's stacks: `macList`, `macLower`, `EnvironmentGroupsView`) and the three direct `ThreadRow(...)` calls in `macList` and `macLower` pass `quietIsTiny: true`; `FlatThreadRows.rows` passes nothing, so the phone's quiet rows stay 44 pt. `StowedThreadsRow`, `HiddenWorkingRow` and `EnvironmentHeading` do not change. `ListLayout` does not change apart from the comment on `Lower`, which now says a row's size is `ThreadRowSize.of`.

- [ ] **Step 1: Write the failing row tests** in `ThreadRowTests` (inside `#if os(macOS)`, `import AppKit`)

```swift
/// The content's fitting height at the Mac's line width, x 16 to 224.
private static func height(_ content: ThreadRowContent) -> CGFloat {
  let host = NSHostingView(rootView: content.frame(width: 208))
  host.layoutSubtreeIfNeeded()
  return host.fittingSize.height
}

@Test func aFullRowIsFortyFourPointsWhateverItHolds() {
  let long = String(repeating: "Approve the hub migration and rerun the retention suite ", count: 4)
  let marks = [
    ThreadAccessory(id: "a", priority: 2, symbol: "play.fill", text: "2", tint: .running, spokenLabel: "a"),
    ThreadAccessory(id: "b", priority: 1, symbol: "play.fill", text: "failed", tint: .danger, spokenLabel: "b"),
  ]
  for state in ThreadState.allCases {
    #expect(Self.height(ThreadRowContent(title: "Short", state: state, size: .full, status: "Read")) == 44)
  }
  #expect(
    Self.height(
      ThreadRowContent(title: long, state: .reply, size: .full, status: RelayCopy.offlineTurn + long)) == 44)
  #expect(
    Self.height(
      ThreadRowContent(title: long, state: .working, size: .full, status: long, accessories: marks)) == 44)
  #expect(Self.height(ThreadRowContent(title: "Short", state: .finished, size: .full, status: "")) == 44)
}

@Test func aQuietRowIsOneLine() {
  #expect(Self.height(ThreadRowContent(title: "Quiet", state: .quiet, size: .quiet, tiny: true)) == 20)
  #expect(Self.height(ThreadRowContent(title: "Quiet", state: .quiet, size: .quiet)) == 28)
}

@Test func theRowSpeaksItsAccessoriesAfterTheReason() async throws {
  let model = try await ListFixture.model()
  let asks = try #require(model.threads.first { $0.id == "asks" })
  let connection = try #require(model.connection(id: asks.connectionId)?.label)
  let marks = [
    ThreadAccessory(
      id: "low", priority: 1, symbol: "play.fill", text: "1", tint: .muted, spokenLabel: "1 queued message"),
    ThreadAccessory(
      id: "high", priority: 9, symbol: "play.fill", text: "2", tint: .running,
      spokenLabel: "2 background tasks running"),
  ]
  #expect(
    ThreadRow.accessibilityLabel(model: model, thread: asks, accessories: marks)
      == "\(asks.title), Needs your reply, \(model.reasonLine(for: asks)), "
      + "2 background tasks running, 1 queued message, \(connection)")
  // None: the label is what it was.
  #expect(
    ThreadRow.accessibilityLabel(model: model, thread: asks, accessories: [])
      == ThreadRow.accessibilityLabel(model: model, thread: asks))
}
```

In `macRowMetricsAreOnTheGrid` (64-77), keep every assertion and add `#expect(ThreadRowMetrics.mac.height.truncatingRemainder(dividingBy: 4) == 0)` and `#expect(LLA.Metrics.sidebarWidth - 2 * (ThreadRow.fillInset + ThreadRow.contentInset) == 208)`.

- [ ] **Step 2: Rewrite `ThreadListHeightTests`** to pin drawn heights by state. Keep its `quiet`, `working`, `topList`, `archived`, `model` and `height` helpers; delete the density plan's `tight` and `regular` constants and its one-more-row comparisons, which measure rows by place. With `full = ThreadRowMetrics.mac.height`, `tiny = LLA.Metrics.threadRowTiny`, `gap = ThreadListView.gap`, `hair = LLA.Metrics.rowGap`:

```swift
@Test func shownDrawsFullRowsByStateAndQuietRowsTiny() async throws {
  // Top list: four full rows. Lower list: a working row (full) and two quiet rows (tiny).
  let threads = Self.topList + [Self.working("w", at: 30), Self.quiet("q0", at: 10), Self.quiet("q1", at: 11)]
  let (model, _) = try await Self.model(threads, ViewSettings())
  #expect(Self.height(model, open: false) == 5 * full + 2 * tiny + gap + 5 * hair)   // 289
  await model.disconnect()
}

@Test func collapsedOpenedSizesTheStowedRowsByState() async throws {
  // Selected quiet row (tiny), the "3 more, 1 working" row (28), then a working row and two quiet rows.
  let threads = (0..<3).map { Self.quiet("q\($0)", at: 10 + $0) } + [Self.working("w", at: 30)]
  let (model, _) = try await Self.model(threads, ViewSettings(quietThreads: .collapsed))
  model.selectedThreadId = "q0"
  #expect(
    Self.height(model, open: true) == tiny + LLA.Metrics.threadRow + full + 2 * tiny + 4 * hair)   // 136
  #expect(Self.height(model, open: false) == tiny + LLA.Metrics.threadRow + hair)                   // 49
  await model.disconnect()
}

@Test func hiddenOpenedDrawsTheWorkingRowsFullSize() async throws {
  let threads = (0..<3).map { Self.working("w\($0)", at: 30 + $0) } + [Self.quiet("q0", at: 10)]
  let (model, _) = try await Self.model(threads, ViewSettings(quietThreads: .hidden))
  #expect(Self.height(model, open: true) == 3 * full + 2 * hair)   // 134
  await model.disconnect()
}

@Test func byEnvironmentSizesRowsByState() async throws {
  // One environment with three quiet threads, and "No folder" with an unread reply.
  let threads =
    (0..<3).map { Self.quiet("q\($0)", at: 10 + $0, environment: ListFixture.b4app) }
    + [ListFixture.thread(
      "done", "Done", environment: nil, turn: "t-d", status: .terminal, outcome: .completed, at: 48)]
  let (model, _) = try await Self.model(threads, ViewSettings(arrangement: .byEnvironment))
  #expect(
    Self.height(model, open: false)
      == 2 * EnvironmentHeading.height + 3 * tiny + 2 * hair + EnvironmentHeading.groupGap + full)   // 170
  await model.disconnect()
}

@Test func archivedRowsAreSizedByState() async throws {
  var unread = ListFixture.thread(
    "old-reply", "Old reply", environment: nil, turn: "t-o", status: .terminal, outcome: .completed, at: 2)
  unread.archived = true
  let threads = [Self.quiet("q0", at: 10), Self.archived("a0", at: 1), unread]
  let (model, _) = try await Self.model(threads, ViewSettings(showArchived: true))
  #expect(Self.height(model, open: false) == tiny + gap + tiny + hair + full)   // 109
  await model.disconnect()
}
```

If a height is off by the collapsed row's own spacing (the `VStack(spacing: ThreadRows.spacing)` in `macLower`), correct the count of `hair` in the test from the view's stacks, not the view.

- [ ] **Step 3: Run to see them fail**

Run: `swift test --filter 'ThreadRowTests|ThreadListHeightTests'`
Expected: FAIL to compile, "cannot find 'ThreadRowContent' in scope".

- [ ] **Step 4: Write `ThreadRowContent.swift`** by the layout decisions above.

- [ ] **Step 5: Change `ThreadRow`, the spoken label and the list** as described, and remove every use of `RowPlace`, `ThreadListView.tiny(` and `tiny:` in `Tests` and `Sources`:

Run: `grep -rn 'RowPlace\|ThreadListView.tiny(\|tiny: tiny\|tiny(\.' Sources Tests`
Expected after the change: no output. Known sites: `QuietRowsTests.onlyTheQuietPlacesAreTight` (replace it with `quietRowsAreTinyOnlyWhereTheListSaysSo`: `ThreadRow(model:thread:)` has `quietIsTiny == false`, and `ThreadRows(model:threads:)` builds its rows with `true`; assert the first on the default and leave the second to `ThreadListHeightTests`), and `SnapshotTests.sidebarDrawsQuietRowsTight` (replace its `height(_ place:)` helper and assertions with `model.rowSize(for:)` on the named threads: `approving`, `asks`, `failed`, `unread`, `busy` and `pinned` are `.full`, since `pinned` is working; `quiet`, `copy`, `loose` and the archived `old` are `.quiet`; with `quiet` selected under Collapsed it is still `.quiet`).

In `ThreadListTests.rowsHaveAHairlineGapThatASectionGapReplaces` (104-118), change the comment "The row heights are unchanged." to "The one-line row heights are unchanged."; its assertions stay.

- [ ] **Step 6: Add a render for review** to `ListSnapshotTests` in `SnapshotTests.swift`, after `rowShowsEachStateMark` (703-733): `twoLineRows`, 240 by 420, a `VStack(spacing: LLA.Metrics.rowGap)` of `ThreadRowContent` in each of the six states at `.full` with that state's status phrase, one with a title and status that both truncate, one carrying a `running` "2" and one a `danger` "failed" accessory, then three tiny quiet rows, each padded `ThreadRow.fillInset + ThreadRow.contentInset` at the sides; and the same view under `.environment(\.dynamicTypeSize, .accessibility2)` as `twoLineRows-accessibility`. In `rowShowsEachStateMark` raise the render's height from 420 to 520.

- [ ] **Step 7: Run to see them pass**

Run: `swift test --filter 'ThreadRowTests|ThreadListHeightTests|ThreadListTests|ThreadAccessoryTests|ListLayoutTests|DetailMinimumSizeTests|ThreadMarkTests'`
Expected: PASS. `ListLayoutTests` and `DetailMinimumSizeTests` are unchanged and must stay green: the layout did not move a thread, and the sidebar's list scrolls, so taller rows do not raise the window's minimum.

- [ ] **Step 8: Render and look**

Run: `B4APP_SNAPSHOT_DIR="$TMPDIR/b4app-rows" swift test --filter ListSnapshotTests`
Expected: PASS; open `twoLineRows` (light and dark), `rowShowsEachStateMark`, `macSidebarDense-shown` and `iosQuietThreads-collapsed-open`. Check: the title and status share the leading edge at x 16; the mark and the accessories end at x 224; tiny marks sit under the full rows' marks; the status is lighter than the accessories' text.

- [ ] **Step 9: Commit**

```bash
git add Sources/WorkspaceUI/ThreadRowContent.swift Sources/WorkspaceUI/ThreadListView.swift \
  Sources/WorkspaceUI/ListLayout.swift Tests/WorkspaceUITests
git commit -m "feat(ui): full-size thread rows draw a status line and an accessories slot"
```

---

### Task 5: The iPhone's rows on the Simulator

**Files:**
- Modify: `Tests/iOSLayout/Harness/LayoutApp.swift:57-59` (`count`) and `:88` (the extra threads)
- Create: `Tests/iOSLayout/UITests/ThreadRowLayoutTests.swift`
- Modify: `Tests/iOSLayout/README.md` (the table, and the sentence that counts the journeys)

**Interfaces:**
- Consumes: the harness's `LAYOUT_SCREEN` and `LAYOUT_NOTICE` environment, the `thread-row` identifier, `XCUIElement.appears(within:)` (`Tests/iOSLayout/UITests/Waits.swift:8`).
- Produces: the fixture screen `rows`: `thread-1` ("Fix the login bug") with the fixture's first nine changes applied (a running turn and a pending command approval, so it is not quiet), and `thread-2` and `thread-3` ("Layout thread 02", "Layout thread 03") with no turn (quiet).

- [ ] **Step 1: Write the failing UI tests**

```swift
import XCTest

/// The iPhone's thread rows: a thread that is not quiet is 60 pt on two lines at the default text
/// size, a quiet thread stays 44 pt on one, and both share the list's 16 pt margins.
final class ThreadRowLayoutTests: XCTestCase {
  @MainActor private func launch(largestText: Bool = false) -> XCUIApplication  // "rows", "healthy"; as GlassComposerTests.launch
  @MainActor private func row(_ app: XCUIApplication, _ title: String) -> XCUIElement  // thread-row whose label CONTAINS title

  @MainActor func testFullRowIsSixtyPointsAndQuietRowFortyFour() {
    let app = launch()
    let full = row(app, "Fix the login bug")
    let quiet = row(app, "Layout thread 02")
    XCTAssertTrue(full.appears(within: 60))
    XCTAssertTrue(quiet.appears(within: 10))
    XCTAssertEqual(full.frame.height, 60, accuracy: 0.5)
    XCTAssertEqual(quiet.frame.height, 44, accuracy: 0.5)
    // One leading and one trailing edge for both kinds of row.
    XCTAssertEqual(full.frame.minX, quiet.frame.minX, accuracy: 0.5)
    XCTAssertEqual(full.frame.maxX, quiet.frame.maxX, accuracy: 0.5)
    XCTAssertFalse(quiet.label.contains("Fix the login bug"))
    // attach a screenshot named "rows"
  }

  @MainActor func testLargestTextGrowsTheRow() {
    let app = launch(largestText: true)
    let full = row(app, "Fix the login bug")
    XCTAssertTrue(full.appears(within: 60))
    XCTAssertGreaterThan(full.frame.height, 60)
    XCTAssertLessThan(full.frame.height, app.frame.height / 2, "one row does not take the screen")
    XCTAssertTrue(full.isHittable)
    XCTAssertGreaterThanOrEqual(row(app, "Layout thread 02").frame.height, 44)
    // attach a screenshot named "rows-largest-text"
  }
}
```

- [ ] **Step 2: Run to see them fail**

Run: `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/ThreadRowLayoutTests`
Expected: FAIL: "Fix the login bug" is 44 pt (the `rows` screen is unknown, so the thread has no turn), or 60 is not met.

- [ ] **Step 3: Add the `rows` screen to the harness**: `count` is 9 when `screen == "rows"`; the loop that adds threads runs `2...3` for `rows` as it does for `tabs` (the condition becomes `screen == "scrolling" || screen == "tabs" || screen == "rows"`). Nothing else in the harness changes.

- [ ] **Step 4: Run to see them pass**

Run: `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/ThreadRowLayoutTests`
Expected: PASS, 2 tests. Open the two screenshots in the `.xcresult`: at the default size the status sits under the title and nothing is clipped; at the largest size the title and status wrap and the row is taller.

- [ ] **Step 5: Run the whole layout suite**, since the list's rows changed under every journey

Run: `./Scripts/test-ios-layout.sh`
Expected: PASS. Then `./Scripts/test-ios-layout.sh --stop`.

- [ ] **Step 6: Update `Tests/iOSLayout/README.md`**: a table row "`ThreadRowLayoutTests` | A thread that is not quiet at 60 pt on two lines and a quiet one at 44 pt, on the same margins; the row growing, still hittable, at the largest text size", and name the suite in the sentence above the table.

- [ ] **Step 7: Commit**

```bash
git add Tests/iOSLayout
git commit -m "test(ios): the two-line row is 60 pt, the quiet row 44, and both grow with the text"
```

---

### Task 6: The record, and the pull request

**Files:**
- Create: `docs/decisions/D-NNN-the-thread-row-has-two-lines.md`
- Create: `docs/verification/YYYY-MM-DD-two-line-thread-row.md` (the day the checks are run)
- Modify: `AGENTS.md:28` (the layout paragraph on `ThreadState`, `ThreadMark` and `ThreadRow`)
- Modify: `docs/milestones.md` (a line under the lists at 321, and a table row after 732)

- [ ] **Step 1: Run every gate**

Run: `swift build && swift test && swift format lint --strict --recursive Sources Tests Apps Package.swift`
Expected: PASS, no lint output.
Run: `./Scripts/generate-project.sh && xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS' && xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'`
Expected: both `BUILD SUCCEEDED`.

- [ ] **Step 2: Look at the running Mac app** (Debug build, the owner's local data): a thread in each state it has, the hover fill, the selected row, an arrival if one happens, light and dark. Note what was and was not seen; nothing unseen is called verified.

- [ ] **Step 3: Write the verification record**, first line `## YYYY-MM-DD: The two-line thread row`: the commands above with their results, the renders looked at, the Simulator screenshots, what was seen in the running app, and what was not checked (a physical iPhone; VoiceOver by ear).

- [ ] **Step 4: Write the decision.** Take the number now: `Scripts/docs-index.sh --next`. First line `## YYYY-MM-DD (the thread row)`, then one bullet, **D-NNN A full-size thread row has two lines and an accessories slot (amends D-204, D-208, D-218, D-036).**, with nested lines for:
  - *The rule.* Full-size when the state the list ranks the thread by is not quiet; `ThreadRowSize.of` is the one place, and background tasks add their two conditions there.
  - *Amends D-204 ("The row").* One line becomes two for full-size rows: the Mac's 44 pt (6 + 16 + 2 + 14 + 6) and the iPhone's 60 pt (9 + 22 + 2 + 18 + 9) with their column gaps (8, 10); the 28 pt thread row is gone from the Mac's lists (the stowed row and the headings keep 28). The reason line is drawn again, as the status; the spoken label is unchanged without accessories.
  - *Amends D-208 and D-218.* Size is by state, not by place: a working row is full-size in the lower list and when opened from Collapsed or Hidden; quiet rows are tiny under "By environment" and in the archived block; a held selected thread keeps its size. `RowPlace` is removed. A tiny row's mark sits in the 12 pt column.
  - *Amends D-036.* `subtle` (`#6F6F73`, `#86868A`): 4.67:1 and 4.99:1 on `surface`; **the accepted exception**, 4.24:1 and 4.49:1 on the selected fill `surfaceRaised` (and 4.40:1 on the Mac's light hover fill), pinned by `ThemeTests.subtleIsAStepLighterThanMutedAndClearsTextContrastOnSurface`. `workingGlyph` (`#5F7A10` light): the list's second lime, for a glyph only.
  - *The accessories.* `ThreadAccessory`, larger priority kept longer, the highest on the trailing edge, widths by arithmetic on JetBrains Mono's 0.6 em advance, the 40% rule, and that the model returns none yet.
  - *Dynamic Type.* Fixed lines to the largest ordinary size, wrapping and a third line for the accessories at accessibility sizes.
  - *Rulings.* The six in this plan's Global Constraints, each in one sentence.
  - *Not checked.* Whatever Step 2 and 3 left unseen.

- [ ] **Step 5: Update `AGENTS.md` and `docs/milestones.md`.** In AGENTS.md line 28, replace "make the single-line row and its arrival trace" with a sentence naming `ThreadRowContent` (`Sources/WorkspaceUI/ThreadRowContent.swift`, one line or two), `ThreadRowSize.of` and `ThreadRowMetrics` (`Theme/ThreadRowMetrics.swift`, which rows are full-size and their numbers), and `ThreadAccessory` with `ThreadAccessoryLayout` (`Sources/WorkspaceUI/ThreadAccessory.swift`, the slot; `WorkspaceModel.accessories(for:)` returns none until background tasks). In `docs/milestones.md` add the item as `fixture-tested` (`ThreadRowTests`, `ThreadAccessoryTests`, `ThreadListHeightTests`, `ThreadRowLayoutTests`) and `implemented` only for what Step 2 did not see, and a table row "Two-line thread row (D-NNN)".

- [ ] **Step 6: Check the documents**

Run: `Scripts/docs-index.sh --check`
Expected: exit 0.

- [ ] **Step 7: Commit and open the pull request**

```bash
git add docs AGENTS.md
git commit -m "docs: the two-line thread row and its accessories slot (D-NNN)"
git push -u origin HEAD
gh pr create --title "The thread row has two lines and an accessories slot (D-NNN)" --body-file <(…)
```

The body: what changed, the six rulings, the contrast exception, and the two things the owner should look at (the iPhone title size; the held selected row). If main took the number before the merge, rename the file and the number inside it and push (AGENTS.md, "Decisions and gate records").

---

## Self-Review

1. **Spec coverage.** "Which rows": Task 2 (`ThreadRowSize.of`), Task 4 (the list). "Never stowed" and the two task conditions are a later plan's, by the task's scope; the rule is in one function for it. "The grid": Tasks 2, 4, 5. "Status": Task 1 (`subtle`), Task 4 (`reasonLine`, truncates first). "Accessories": Task 3 (the value, the rule), Task 4 (the run, the spoken label); the two shipped accessories are step 6 of the spec's order, not here. "Decisions and documents": Task 6. The owner's "polished, grid aligned, open to more details later": the metrics test, the shared-edge checks on both platforms, and the slot.
2. **Step scan.** Every test step names its tests and assertions; every code step names its file and signature. Two places leave the implementer a bounded choice on purpose: the exact SwiftUI modifiers inside `ThreadRowContent` (the hosted-height tests and the renders judge it), and the count of 1 pt gaps in the collapsed height test (the step says which side to correct).
3. **Type consistency.** `ThreadRowMetrics` (Task 2) is the `metrics:` of `ThreadAccessoryLayout` (Task 3) and of `ThreadRowContent` (Task 4). `ThreadRowSize.of(_:selection:)` is called by `WorkspaceModel.rowSize(for:)` and by the tests with the same labels. `ThreadAccessory`'s fields and `Tint` match the interfaces file. `accessibilityLabel(model:thread:accessories:)` is used by Task 4's test and by the two-argument form.
4. **Review Focus.** Five lines, each with its named test in the owning task.
5. **Proportion.** The spec's row section is 45 lines; this plan is long beside it because it rewrites one test suite the density removal leaves in an unknown state and fixes six disagreements between the spec, the mockups and the code. Code blocks are tests and signatures; no view body is written out.
