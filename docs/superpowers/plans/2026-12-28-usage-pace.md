# Usage Against the Clock Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Each usage meter marks how much of its window had gone, and says when the allowance would run out if that is clearly before the reset; the Mac's line by the name says the soonest.

**Architecture:** One pure rule, `UsagePace`, from a window and its reading's time. `UsageMeter` draws its mark and words; `SidebarFooter` draws the soonest across connections. Nothing is stored or sent.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-28-usage-pace-design.md` (approved).

## Global Constraints

- Branch `blove/usage-pace` from a freshly fetched `origin/main`. One commit a task, files staged by name, trailer `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`. `swift format lint --strict --recursive Sources Tests Apps Package.swift` is clean before each.
- The owner, 2026-12-28: "build after plans are reviewed, pr, merge on green". Nothing is built before the owner's review of this plan. Then one pull request, merged once its own checks pass. The pictures go to the owner when it opens; merging does not wait for a reply to them, which replaces "the owner sees it before it merges" in the design.
- Colours only as `LLA` tokens. `WorkspaceUI` talks only to `WorkspaceClient`. No prompt, command or plan text in a log.
- Tests: `./Scripts/test-swift.sh --filter '<Suites>'`, one heavy run at a time on this Mac. Never the owner's app or data directory.
- `WorkspaceUI` only. `linkStatusText` and `AccountNotices` do not change.
- Words show only when all hold: 20% of the window had gone at the reading; it runs out at least 10% of the window before the reset; the reading is at most 10% of the window old; that moment is ahead; less than 100% used; not blocked (`ConnectionSummary.isBlocked`).
- Copy: "Runs out in about 1h 40m", "Runs out about Wed", "Codex runs out in about 1h 40m". Rounded to 5 minutes under an hour, 10 under a day.
- Ink, never the danger colour, which still means 90% used.

## A decision the space forced

At the default sidebar width the full line barely fits, and at 220 pt it does not. So where the full line does not fit, the footer says "Codex: about 1h 40m left" ("Codex: until about Wed"), and only then cuts the name. This short form is new copy the owner has not seen.

## Review Focus

1. A reading from the window before: its reset has passed, so no mark and no words. Task 1.
2. A clock that is wrong, so the reading is from the future or before the window opened: nothing drawn, no crash. Task 1.
3. 0% used, which would divide by zero. Task 1.
4. The estimate passing while Settings or the sidebar stays open: the words go within a minute. Task 2.
5. A lost coordinator while a warning is up: the link's words take the line at once. Task 2.

---

### Task 1: The rule

**Files:** Create `Sources/WorkspaceUI/UsagePace.swift`, `Tests/WorkspaceUITests/UsagePaceTests.swift`.

**Produces:**

```swift
struct UsagePace: Equatable, Sendable {
  /// The share of the window that had gone when the reading was taken, 0…1.
  var gone: Double
  /// Nil unless there is something to warn of.
  var runsOutAt: Date?
  static func of(_ window: UsageWindow, observedAt: String, blocked: Bool, now: Date) -> UsagePace?
  /// "in about 1h 40m", "about Wed".
  static func when(_ date: Date, now: Date, calendar: Calendar = .current) -> String
  struct Warning: Equatable, Sendable { var name: String; var when: String; var date: Date
    var full: String   // "Codex runs out in about 1h 40m"
    var short: String  // "Codex: about 1h 40m left"
  }
  static func soonest(_ connections: [Connection], usage: [String: ConnectionUsage], now: Date,
    calendar: Calendar = .current) -> Warning?
}
```

- [ ] **Step 1: Failing tests.** Helper `window(_ used: Double, minutes: Int? = 300, resetsIn: Double)` around `now` 18:00 UTC, resets in minutes.

```swift
@Test func theDesignsExample() throws {
  let pace = try #require(UsagePace.of(window(62, resetsIn: 134), observedAt: iso(0), blocked: false, now: now))
  #expect(abs(pace.gone - 166.0 / 300) < 0.001)
  #expect(UsagePace.when(try #require(pace.runsOutAt), now: now, calendar: utc) == "in about 1h 40m")
}
@Test(arguments: [(59.0, "in about 1h"), (52, "in about 50m"), (3, "in about 5m"), (102, "in about 1h 40m"), (1436, "about Mon")])
func whenIsRounded(minutes: Double, words: String) {
  #expect(UsagePace.when(now.addingTimeInterval(minutes * 60), now: now, calendar: utc) == words)
}
```

(1 November 2026 is a Sunday.) `atEachLimit`: for a 5-hour and a weekly window, a case just inside and one just outside of the 20%, the 10% margin and the 10% age. `noWordsButAMark`: old, blocked, 100%, 120%, 0% and slow use each give `gone` and a nil `runsOutAt`. `nothingAtAll`: no reset, no length, a zero length, a reset that has passed, a reading before the window opened, one after its reset, and an unreadable time each give nil. A reading a minute ahead of `now` counts as fresh. `soonestAcrossConnections`: of two warnings the earlier is given, by the connection's own label; a connection of kind `.b4` or `.agentProtocol`, or one no longer in the list, never is.

- [ ] **Step 2: Run** `./Scripts/test-swift.sh --filter UsagePaceTests`. Expected: does not compile.
- [ ] **Step 3: Implement.** `opened = reset - length`, `elapsed = observed - opened`, `runsOut = observed + elapsed * (100 - used) / used`. `when` picks its form after rounding, so 59 minutes reads "1h" and 23h 56m names the day.
- [ ] **Step 4: Run** again. Expected: PASS.
- [ ] **Step 5: Commit** "Work out when a usage window would run out".

### Task 2: The meter and the line by the name

**Files:** Modify `UsageMeter.swift`, `ConnectionCardView.swift` (`meters`), `ProfileMenu.swift` (`SidebarFooter`). Test `UsagePaceTests.swift`, `ConnectionCardTests.swift`, `DetailMinimumSizeTests.swift`, `SnapshotTests.swift`.

**Consumes:** `UsagePace`. **Produces:** `UsageMeter(title:window:pace:now:)`; `static func spoken(window:pace:now:) -> String` on it; `func usageWarning(now: Date) -> UsagePace.Warning?` on `WorkspaceModel`, nil unless `link == .ready` and not `relaysThroughHub`.

- [ ] **Step 1: Failing tests.** `spoken` gives "62% used, 55% of the time gone, runs out in about 1h 40m, Resets in 2h 14m", and today's words without a pace. `aLostLinkTakesTheLine`: a model with a warning has none once its link is connecting or unavailable. `theWarningGoesWhenItsTimePasses`: nil with `now` past the estimate. `theFooterKeepsItsHeight`: `SidebarFooter` at 220 and 240 pt is as tall with a warning and a 60-character connection name as without.
- [ ] **Step 2: Run** `--filter 'UsagePaceTests|ConnectionCardTests|DetailMinimumSizeTests'`. Expected: FAIL.
- [ ] **Step 3: Implement the meter.** The mark is 2 pt wide and 12 tall, ink, with a 2 pt ring in the card's surface colour, centred on `gone` and kept inside the bar. The words are in ink on a line of their own over "Resets in…".
- [ ] **Step 4: Implement the footer.** Its second line is read again each minute; `ViewThatFits` of `full`, then `short`, then `short` with the name cut. Two lines at accessibility sizes, as now. The button's accessibility value is `full`.
- [ ] **Step 5: Run** again. Expected: PASS.
- [ ] **Step 6: Pictures,** light and dark: the design's two meters, one at 95% with a pace, a large text size, the footer at 220 and 240 pt with "Codex" and a long name, and the iPhone's card.
- [ ] **Step 7: Commit** "Mark the time gone on usage meters and warn by the name".

### Task 3: Record and pull request

- [ ] **Step 1:** Decision file (`Scripts/docs-index.sh --next`), verification file, one line in `AGENTS.md` naming `UsagePace` as the one rule.
- [ ] **Step 2: Run** `./Scripts/test-swift.sh`, both app builds, `Scripts/docs-index.sh --check`.
- [ ] **Step 3:** Review, fix, open the pull request, send the pictures, merge on green.
