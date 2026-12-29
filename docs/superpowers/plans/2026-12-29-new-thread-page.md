# New-Thread Page Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A new-thread page that is quiet at rest, greets the owner by the hour and by what their agents are doing, and gathers its light under the field as they start.

**Architecture:** Three pure rules: what the greeting says (`Greeter`), whether the page is started (`NewThreadStage`), and the light's shape on its way (`HorizonGather`). `NewThreadView` draws from them. The iPhone's options move into `GlassComposer`.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing, XCUITest for the iPhone.

**Spec:** `docs/superpowers/specs/2026-12-29-new-thread-page-design.md` (approved), all but "Capsules (the Mac)". Mockup beside it.

## Global Constraints

- Starts once [#510](https://github.com/cacheplane/b4app/pull/510) (the horizon) and [#504](https://github.com/cacheplane/b4app/pull/504) (plan progress) are on `main`. Branch `blove/new-thread-page`, with `origin/main` merged in.
- One pull request. **The owner sees it running before it merges**, so auto-merge stays off until they say so.
- Each test is seen to fail first. `./Scripts/test-swift.sh --filter '<Suites>'`, one heavy run at a time. Commits: files staged by name, trailer `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`, `swift format lint --strict --recursive Sources Tests Apps Package.swift` clean.
- Colours only as `LLA` tokens, symbols only from `Glyph`. `WorkspaceUI` talks only to `WorkspaceClient`. No greeting, project name or draft in a log. Never the owner's app or data directory.
- "Compact" is the iPhone and an iPad at compact width. Everything else is "the Mac" in the spec.
- Greetings: at most 18 characters from the clock, 22 about the work, name included. Exact words are the spec's tables, with `’` for an apostrophe.
- Gather takes 0.9 s. Reduce Motion: a 0.2 s fade, nothing travels. No light with Increase Contrast or Reduce Transparency. Nothing loops.
- The screen's `navigationTitle` stays "New thread" (the window's name, the Back button's, the UI tests' `navigationBars["New thread"]`).

## Review Focus

1. A long draft on the iPhone leaves the horizon no room: the light stays under the field. Task 5.
2. A folder sheet or a menu opens and the keyboard leaves: the page does not rewind. Tasks 3, 4.
3. "hub needs you" is answered on the phone while the page is open on the Mac: the words fade to the hour's plain greeting, once. Tasks 1, 2.
4. A refused start after a press outside: the options are there to fix it. Task 3.
5. The clock passes midnight, or the time zone has a half-hour offset: the right set, from the device's own calendar. Task 1.

---

### Task 1: What the greeting says

**Files:** Create `Sources/WorkspaceUI/NewThread/NewThreadGreeting.swift`, `Sources/WorkspaceUI/NewThread/WorkNow.swift`, `Tests/WorkspaceUITests/NewThreadGreetingTests.swift`. Modify `WorkspaceModel.swift` (holds the greeter; emptied where `forgetBriefs()` is called).

**Produces:**

```swift
/// What the owner's agents are doing, from the states the list shows.
struct WorkNow: Equatable {
  struct Item: Equatable { var threadId: String; var turnId: String?; var project: String?; var asks = false
    var at: Date?; var progress: Double? }
  var waiting: [Item]; var failed: [Item]; var finished: [Item]; var working: [Item]
  static func of(_ threads: [ConversationThread], environments: [WorkEnvironment], dismissed: Set<String>,
    isOffline: (ConversationThread) -> Bool) -> WorkNow
}
extension WorkspaceModel { var workNow: WorkNow? }   // nil until the link is ready, or while the phone's hub link is down

struct Greeting: Equatable {
  var text: String
  var claim: Claim?                                  // nil for the clock's
  func isTrue(of work: WorkNow?) -> Bool
}
@MainActor final class Greeter {
  init(random: @escaping (Range<Int>) -> Int = { Int.random(in: $0) })
  func next(at now: Date, calendar: Calendar, work: WorkNow?) -> Greeting
  static func plain(at now: Date, calendar: Calendar) -> Greeting   // the first of the hour's set
  func forget()
}
```

- `waiting`: approve or reply. `asks`: reply with a pending request. `failed`: `Attention.needsOwner` and failed. `finished`: state finished with outcome `.completed`. `working`: state working and not offline (`activeTurnLabel(for:) == nil`). Archived and deleted threads are in none; `dismissed` ones are not in `waiting` or `failed`. `project` is nil for "No folder". `progress` is `planProgress`'s share.
- `next`: news, then the day's own, then one in three the work, then the hour's set shuffled. News is told by `threadId + turnId + kind`: a kind is news when any of its items is untold, and telling it marks all of that kind told.
- Names: said when all the items share one project and the words fit 22 characters; else the counted form.
- `Claim` is the kind, the thread ids and whether it was counted. Named: true while one of those threads is still of that kind. Counted: while the kind has that many. Quiet: while all four are empty. Any claim is false of `nil`.

- [ ] **Step 1: Failing tests** (fixed `Calendar`, `America/Los_Angeles`; `random` scripted):

```swift
@Test(arguments: [(5, "Early start"), (6, "Early start"), (7, "Good morning"), (12, "What’s next?"),
  (16, "Wrapping up?"), (18, "Good evening"), (22, "Still up?"), (0, "Still up?"), (4, "Still up?")])
func eachHourHasItsPlainGreeting(_ hour: Int, _ words: String)
@Test func everyGreetingFitsThePhonesTitle()          // each clock set <= 18, no word twice across sets
@Test func aSetIsUsedUpBeforeAnyComesAgain()          // 6 opens at 13:00: 6 different; the 7th is not the 6th
@Test func aDaysOwnComesFirstAndOnce()                // Friday 19:00: "Happy Friday", then not again that evening; back a week later
@Test func theWeekendsIsOnceADayAcrossItsHours()      // Saturday 9:00 has it, 13:00 has not
@Test func whatNeedsTheOwnerIsNewsOnce()              // "hub needs you", then a clock greeting; a new turn: news again
@Test func aQuestionIsSaidAsOne()                     // asks: "hub needs you" or "hub has a question", by random; an approval only ever the first
@Test func newsComesMostPressingFirst()               // waiting, failed and finished together: three opens, in that order
@Test func severalProjectsAreCounted()                // 3 waiting in 2 projects: "3 need you"; 1 with none: "One needs you"
@Test func aNameTooLongIsNotSaid()                    // 30 letters: "One needs you"
@Test func whatFinishedSaysWhen()                     // 2 projects: 20 min ago "2 just landed"; 23:10, said 08:00 "2 finished overnight"; 3 h ago "2 finished"
@Test func aStoppedTurnAndAHiddenCardAreNotNews()
@Test func theWorkIsSaidAboutOneTimeInThree()         // random 0 of 0..<3: "4 agents on it"; 1 and 2: the clock's
@Test func nearlyThereNeedsAPlanThreeQuartersDone()   // 3 of 4 yes; 2 of 4 no; no plan no
@Test func quietIsSaidOnlyWhenAllIsQuiet()            // one unread finish: never "All quiet" or "All caught up"
@Test func withNothingKnownThereIsOnlyTheClock()      // work nil, 50 opens: no claim
@Test func aClaimEndsWithItsFact()                    // named, counted and quiet, each true, then false; nil false
@Test func anOfflineMacsAgentsAreNotWorking()
```

- [ ] **Step 2:** `./Scripts/test-swift.sh --filter 'NewThreadGreetingTests'`. Expected: does not compile, no `Greeter`.
- [ ] **Step 3:** Write both files and `model.greeter` (`@ObservationIgnored let`).
- [ ] **Step 4:** Same command. Expected: all pass.
- [ ] **Step 5:** Commit "Greet by the hour, and by what the agents are doing".

### Task 2: The greeting on the page

**Files:** Modify `NewThreadView.swift`. Test `NewThreadGreetingTests.swift`; `Tests/iOSLayout/UITests/{ErrorNoticeTests,GlassComposerTests,BannerLayoutTests}.swift`; `SnapshotTests.swift` (pins one).

**Consumes:** `model.greeter`, `model.workNow`. **Produces:** `NewThreadView.init(model:placesOpen:greeting: Greeting? = nil)`; identifier `new-thread-greeting`.

- Picked in `onAppear` into `@State`; not by ⌘N on an open page. On a change of `model.workNow`, a claim no longer true gives way to `Greeter.plain` with a 0.3 s fade (none moves, so Reduce Motion is the same).
- Regular width: `heading` over the field, as now. Compact: `ToolbarItem(placement: .principal)`, `.headline` weight, one line; the headline block over the field goes, and the empty space runs down to the field.
- Spoken: "New thread. Good morning", a heading.

- [ ] **Step 1: Failing tests.** Hosted: `thePageSaysItsGreeting` (label of `new-thread-greeting` is "New thread. Night owl" for a pinned one); `aClaimNoLongerTrueGivesWay` (model with `ListFixture.approving`, claim shown, thread goes quiet: the label becomes the hour's plain one; a second change leaves it). iPhone: every `staticTexts["Let's get started"]` becomes `["new-thread-greeting"]` in the navigation bar; `testTheHeadlineStaysWhereThereIsRoom` becomes `testTheGreetingIsTheTitle` (it is inside the bar's frame at the largest text size too, and nothing but the notice is over the field); `emptySpace(_:)` measures to the field's top.
- [ ] **Step 2:** `--filter 'NewThreadGreetingTests'`. Expected: the two hosted tests fail for want of the element.
- [ ] **Step 3:** Implement. Delete `NewThreadView.headline`.
- [ ] **Step 4:** `--filter 'NewThreadGreetingTests|NewThreadHorizonTests|ComposerRowPlacementTests|SlashListTests'`, then `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/GlassComposerTests -only-testing:WorkspaceLayoutTests/ErrorNoticeTests -only-testing:WorkspaceLayoutTests/BannerLayoutTests`. Expected: pass.
- [ ] **Step 5:** Commit "Put the greeting on the new-thread page, as the iPhone's title".

### Task 3: At rest, and started

**Files:** Create `Sources/WorkspaceUI/NewThread/NewThreadStage.swift`, `Sources/WorkspaceUI/Theme/PagePress.swift`, `Tests/WorkspaceUITests/NewThreadStageTests.swift`. Modify `NewThreadView.swift`, `KeyboardDismissal.swift`.

**Produces:**

```swift
struct NewThreadStage: Equatable {
  enum Event { case fieldPressed, typed, pressedOutside, escaped, keyboardPutAway }
  private(set) var isStarted: Bool
  init(draft: String)                               // started when it has text
  mutating func take(_ event: Event) -> Bool        // whether it changed anything
  static func showsOptions(isStarted: Bool, needsFixing: Bool, reachesByKey: Bool) -> Bool
}
extension View {
  /// The Mac: every left press in this view's window and bounds, with its place; it takes none.
  func watchesPagePresses(_ press: @escaping (CGPoint) -> Void) -> some View
}
```

- The Mac's text view takes its own clicks, so a press is watched as `PressWatch` does it (a local monitor, or `WindowPressState` in a test window). Presses in another window (a menu, a palette) never come. Field, choices, status lines and host notice are "inside"; anything else on the page is outside. None is read while the place palette, the folder panel or the `/` list is open.
- iOS: a simultaneous tap on the field starts it. The empty space's tap and drag down, "Hide keyboard", and a tap on the iPad's empty page rest it. **Losing the focus alone does not**: a sheet or a menu takes it.
- `typed`: a change of the draft that leaves text. Emptying the field changes nothing.
- Esc goes to the `/` list first; then it rests a started page; else it is not taken.
- The Mac keeps the cursor when it rests, so typing starts it again.
- `needsFixing`: `draft.statusIsFailure || draft.blockedReason != nil`. `reachesByKey`: VoiceOver on, or the Mac's Full Keyboard Access.
- Options at regular width: their room is kept. At rest they are clear, take no presses and are not spoken. They come in at 0.45, 0.53 and 0.61 s, 7 pt down into place over 0.55 s, and leave together in 0.2 s.

- [ ] **Step 1: Failing tests.** Pure: `aPressOrACharacterStartsIt`, `openingDoesNot`, `aDraftWithTextOpensStarted`, `outsideEscAndTheKeyboardRestIt`, `emptyingTheFieldDoesNot`, `theOptionsAreThereToFixAStart`, `andForVoiceOver`. Hosted: `aClickInTheFieldBringsTheOptions` (`HostedScreen.click` in `composer`; `picker-place` appears, and the field's frame is the same before and after), `aClickOutsideTakesThemAndKeepsTheWords`, `aClickInTheChoicesDoesNot`, `escClosesTheListFirst`.
- [ ] **Step 2:** `--filter 'NewThreadStageTests'`. Expected: does not compile.
- [ ] **Step 3:** Implement. The choices' existing tests open the page started (`ComposerRowPlacementTests`, snapshots: a draft with text, or a press first).
- [ ] **Step 4:** `--filter 'NewThreadStageTests|ComposerRowPlacementTests|SlashListTests|PaletteTests|ComposerChoicesRowTests'`. Expected: pass.
- [ ] **Step 5:** Commit "Keep the new-thread options away until the owner starts".

### Task 4: The iPhone's options in its field

**Files:** Modify `GlassComposer.swift` (a `footer`), `ComposerChoicesRow.swift` (`Style.field`), `ChoiceLabel.swift`, `NewThreadView.swift`. Test `ComposerChoicesRowTests.swift`, `Tests/iOSLayout/UITests/GlassComposerTests.swift`.

**Produces:** `GlassComposer.init(…, @ViewBuilder footer:trailing:)`, the footer under the text and beside the control, in the glass; a thread's composer passes none and is unchanged. `ComposerChoicesRow.Style.field`.

- One line: folder, runtime, permission. Short of room: the folder is cut to its floor, then the model, then the permission is its shield, unless `RuntimeOptions.neverAsks`, which is always in words. At the accessibility sizes, one choice a line, and they still step aside for the `/` list.
- The row is drawn 32 pt high and each choice takes touches 44 pt high. Send stays at the field's bottom right. The field grows upward as the footer comes, with Task 3's timing.
- "Starting…", failures and the tab strip stay under the field.

- [ ] **Step 1: Failing tests.** `theFieldsLineCutsInOrder` (widths 320, 280, 220 with a long folder and model), `aPermissionThatNeverAsksStaysInWords`. iPhone: `testTheOptionsComeIntoTheField` (at rest no `picker-place`; after a tap in the field all three are inside its glass, over the keyboard, and none overlaps `send`; a tap on the empty space takes them and the keyboard away), `testChoosingAFolderDoesNotRewind` (opens and closes "Start in": the options are there), `testThreeLinesOfDraftKeepTheOptions`. The helpers `newThread(_:)` and `pickTheProject(_:)` tap the field first; assertions that the choices are under the field become inside it.
- [ ] **Step 2:** `--filter 'ComposerChoicesRowTests'`. Expected: no `Style.field`.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** The same, then the iPhone's `GlassComposerTests`, `ErrorNoticeTests` and `TabStripTests` by `./Scripts/test-ios-layout.sh`. Expected: pass.
- [ ] **Step 5:** Commit "Put the iPhone's new-thread options inside its field".

### Task 5: The light gathers

**Files:** Create `Sources/WorkspaceUI/NewThread/HorizonGather.swift`, `Tests/WorkspaceUITests/HorizonGatherTests.swift`. Modify `NewThreadHorizon.swift`, `NewThreadView.swift`, `NewThreadHorizonTests.swift`.

**Produces:**

```swift
struct HorizonGather: Equatable {
  /// The line at `progress` (0 the horizon, 1 under the field) in the page's space.
  var middle: CGPoint; var width: CGFloat; var fall: CGFloat; var spot: CGFloat; var shade: Double
  static func at(_ progress: Double, top: CGFloat?, page: CGSize, field: CGRect, spot: Double) -> HorizonGather?
}
struct NewThreadHorizon: View { let top: CGFloat?; let field: CGRect?; let isGathered: Bool; … }
```

- At 0 it is today's curve exactly. At 1 it is on the field's lower edge, inside its rounded ends, with no fall and no shade. Between, the middle and width ease together, and the bright spot goes from the sun's place to the middle.
- One drawing at the page's level, at every width: the iPhone's moves out of its empty space, whose frame still gives `top(over:)`.
- `top` nil: nothing at rest; gathered, the light is under the field with no travel. Contrast or Reduce Transparency: never.
- An `Animatable` view, 0.9 s ease-in-out, turning round from where it is. Reduce Motion: the two ends cross-fade. A growing draft moves the gathered light with the field, unanimated. A page that opens started is drawn gathered from its first frame.

- [ ] **Step 1: Failing tests.** `itStartsAsTheHorizonAndEndsUnderTheField`, `itOnlyEverGoesTheOneWay` (middle's y is monotonic over 20 steps, for the Mac's page and the iPhone's), `withNoHorizonItIsOnlyUnderTheField`. Hosted, replacing `itIsThereWhileTheDraftIsEmpty` and the text half of `theLightAppearanceHasIt`: `itGathersUnderTheField` (typed: no line at 598 to 636, light within 12 pt under the field, in both appearances), `itGoesBack` (click outside), `theLightStaysUnderALongDraft`, `aDraftWithTextOpensGathered`.
- [ ] **Step 2:** `--filter 'HorizonGatherTests|NewThreadHorizonTests'`. Expected: does not compile.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Same command. Expected: pass, `itsBrightSpotIsWhereTheSunIs` unedited.
- [ ] **Step 5:** Look at it: recordings of start and back on the Mac, iPad and iPhone, both appearances, tuned to the mockup. Commit "Gather the new-thread light under the field".

### Task 6: Records and the pull request

- [ ] **Step 1:** `docs/decisions/D-NNN-the-new-thread-page.md` (number from `Scripts/docs-index.sh --next`; amends D-412, D-356), `docs/verification/`, `docs/milestones.md`, and the new-thread lines of `AGENTS.md`.
- [ ] **Step 2:** The full suite in its three parts, `./Scripts/test-ios-layout.sh`, both app builds, lint, `Scripts/docs-index.sh --check`. Expected: all pass.
- [ ] **Step 3:** One fresh reviewer over the branch, with Review Focus. Important findings fixed, a failing test first.
- [ ] **Step 4:** Pictures and recordings, at rest and started. Open the pull request, send them to the owner, and ask before merging.
