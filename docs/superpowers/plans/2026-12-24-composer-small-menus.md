# Composer Small Menus Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The folder, provider, model and permission under the Mac's message field, and under the iPhone's new-thread field, become small menus that open with one click or tap.

**Architecture:** One new view, `ComposerChoicesRow`, draws both platforms' rows in two styles from one pure value, `ComposerChoices` (what each choice says and whether it opens). The menus' items stay `ComposerPickerMenu`'s, from `PickerMenus`, so every menu in the app offers the same things; `ComposerPickerRow` is left to the iPad and is not changed. The Mac's `ComposerSummaryLine` is deleted, and the iPhone's glass ＋ leaves the new-thread screen only.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing, XCUITest.

**Spec:** `docs/superpowers/specs/2026-12-24-composer-small-menus-design.md` (approved by the owner, 2026-12-24)

## Global Constraints

- Before Task 1: merge `origin/main` into `blove/clickable-composer-line` (never rebase, never force-push).
- Never stage these scratch files: `Tests/macOSSmoke/Harness/SmokeApp.swift` (modified), `Tests/macOSSmoke/Harness/SmokeScript.swift`, `Tests/macOSSmoke/UITests/SidebarLookSmokeTests.swift`. Stage by file name.
- Words when nothing is chosen, Mac: "No folder", "No runtime", "Default model", "Permissions". iPhone: "No folder", "Default", "Permissions".
- The permission is never cut (on the iPhone: at the standard text sizes).
- Mac line: 432 pt at its narrowest; the folder keeps 120 pt with its icon and arrow. iPhone: the folder keeps 110 pt.
- Each iPhone target is 44 pt tall.
- "The current provider chosen again changes nothing."
- Unchanged: the iPad's row at a regular width, the iPhone's composer inside a thread, the `/` commands, everything stored or synced.
- Colours, fonts and marks come from `LLA`, `LLAFont` and `RuntimeMark`; no new colour or size outside `ChoiceLabel`.
- Nothing may launch the app or a coordinator on the owner's real data; use the repo's harnesses. This checkout's own Simulator only, never "B4 Tab Preview".
- `swift format lint --strict --recursive Sources Tests Apps Package.swift` passes before each commit.

## Review Focus

1. No runtime is connected: the row says "No runtime" as plain text, draws no model or permission, and the folder still opens. (Task 1, Task 2)
2. A thread's connection was removed: "No runtime" as text, and nothing to open. (Task 1)
3. Two connections of one runtime ("Claude Code", "Claude Code (work)"): each is its own item, and going from one to the other resets the model and the permission. (Task 1)
4. The chosen model is no longer in the runtime's list: its id is shown and checked, and cut at its end when long. (Task 1, Task 2)
5. A choice is made while a draft is being written: the text and the cursor stay, and typing goes on without a click. (Task 3)

---

### Task 1: What each choice says, and the provider's own menu

**Files:**
- Create: `Sources/WorkspaceUI/NewThread/ComposerChoices.swift`
- Modify: `Sources/WorkspaceUI/NewThread/ComposerPickerRow.swift` (`ComposerPickerMenu`, `PickerMenus`)
- Modify: `Sources/WorkspaceUI/NewThread/NewThreadDraft.swift` (after `selectRuntime`)
- Test: `Tests/WorkspaceUITests/ComposerChoicesTests.swift` (create), `Tests/WorkspaceUITests/NewThreadDraftTests.swift`

**Interfaces:**
- Consumes: `ComposerSummary.placeText`, `ComposerSummary.noRuntime`, `ComposerPickerRow.modelName`, `RuntimeOptions`, `ComposerPickerRow.Source`.
- Produces:

```swift
struct ComposerChoices: Equatable {
  struct Choice: Equatable {
    var text: String      // drawn; full words, the iPhone's shorter model is `short`
    var short: String     // equal to `text` unless noted
    var spoken: String    // the accessibility value
    var opens: Bool       // false: plain text, no arrow, no hover
  }
  var folder: Choice?     // nil in a thread
  var provider: Choice
  var providerKind: ConnectionKind?   // the logo; nil with no connection
  var model: Choice?      // nil for a B4 agent and with no connection
  var permission: Choice? // same rule as model
  @MainActor static func of(_ source: ComposerPickerRow.Source, in model: WorkspaceModel) -> ComposerChoices
}
extension NewThreadDraft { func selectProvider(connectionId: String) }
extension PickerMenus {
  static func providers(_ offered: [Connection], chosen: String?)
    -> (harness: [PickerChoice], local: [PickerChoice], remote: [PickerChoice])  // value = connection id
}
extension ComposerPickerMenu {
  @ViewBuilder var providerItems: some View   // a draft's providers, B4 agents under today's headings
  @ViewBuilder var modelItems: some View      // the chosen connection's models only; nil item reads "Default model"
}
```

- [ ] **Step 1: Write the failing tests**

`ComposerChoicesTests` (drafts and threads made as `ComposerSummaryTests` makes them, on `Phone.macModel`):

```swift
// aDraftWithNothingChosenUsesTheDefaultWords: Claude Code, no folder, no model, no permission
#expect(c.folder == .init(text: "No folder", short: "No folder", spoken: "No folder", opens: true))
#expect(c.provider == .init(text: "Claude Code", short: "Claude Code", spoken: "Claude Code", opens: true))
#expect(c.model == .init(text: "Default model", short: "Default", spoken: "Default model", opens: true))
#expect(c.permission == .init(text: "Permissions", short: "Permissions", spoken: "As configured", opens: true))
// aDraftsChoicesAreNamed: folder /work/atlas in p1, opus, plan
#expect(c.folder?.text == "Atlas · atlas"); #expect(c.folder?.spoken == "Atlas, atlas")
#expect(c.model?.text == "Opus"); #expect(c.permission?.text == "Plan mode")
// aB4AgentShowsOnlyItsNameAndFolder: b4-p1
#expect(c.provider.text == model.startLabel(for: agent)); #expect(c.model == nil); #expect(c.permission == nil)
// aThreadsProviderIsFixed: claude-1, sonnet
#expect(c.folder == nil); #expect(c.provider.opens == false); #expect(c.model?.opens == true)
#expect(c.permission?.opens == true)
// noConnectionSaysNoRuntime: a draft with connections [], and a thread on "deleted"
#expect(c.provider == .init(text: "No runtime", short: "No runtime", spoken: "No runtime", opens: false))
#expect(c.providerKind == nil); #expect(c.model == nil); #expect(c.permission == nil)
// aModelTheRuntimeNoLongerListsIsShownByItsId: "claude-old-1"
#expect(c.model?.text == "claude-old-1")
```

`NewThreadDraftTests`:

```swift
// choosingTheCurrentProviderAgainChangesNothing: claude-1, opus, plan
draft.selectProvider(connectionId: "claude-1")
#expect(draft.model == "opus"); #expect(draft.permission == "plan")
// anotherProviderStartsOnItsDefaults: from claude-1/opus/plan to claude-2, then set again and to codex-1
#expect(draft.connectionId == "claude-2"); #expect(draft.model == nil); #expect(draft.permission == nil)
// theProviderMenuListsClaudeCodeThenCodexThenAgents, on draft.connections in p1
#expect(p.harness.map(\.title) == ["Claude Code", "Claude Code (work)", "Codex"])
#expect(p.harness.filter(\.selected).map(\.value) == ["claude-1"])
#expect(p.local.map(\.value) == ["b4-p1"])
```

- [ ] **Step 2: Run them and see them fail**

Run: `swift test --filter "ComposerChoicesTests|NewThreadDraftTests"`
Expected: FAIL, `ComposerChoices` and `selectProvider` not found.

- [ ] **Step 3: Implement the interfaces above**

`selectProvider` returns at once for the connection already chosen or one not offered; otherwise it calls `selectRuntime(connectionId:model: nil)` and sets `permission = nil`. `PickerMenus.providers` is `runtimeSections` as `PickerChoice`s; an agent's title comes from `model.startLabel(for:)`, so `providers` takes titles from `Connection.label` and `providerItems` replaces an agent's title. `providerItems` puts the runtime's mark (`MenuMark`) on Claude Code and Codex, and uses today's headings "B4 agents in <environment>" and "Remote B4". The palette's own word "Default" (`RuntimeOptions.defaultModelLabel`) does not change.

- [ ] **Step 4: Run the tests again**

Run: `swift test --filter "ComposerChoicesTests|NewThreadDraftTests|ComposerSummaryTests|PaletteTests"`
Expected: PASS.

- [ ] **Step 5: Commit**: "Name the composer's four choices and give the provider its own menu"

---

### Task 2: The row, on both platforms' rules

**Files:**
- Create: `Sources/WorkspaceUI/NewThread/ChoiceLabel.swift`, `Sources/WorkspaceUI/NewThread/ComposerChoicesRow.swift`
- Create: `Tests/WorkspaceUITests/HostedScreen.swift` (moved unchanged from `ComposerSummaryLineTests.swift`; nine other suites use it)
- Test: `Tests/WorkspaceUITests/ComposerChoicesRowTests.swift` (create, macOS)

**Interfaces:**
- Consumes: Task 1's `ComposerChoices.of`, `providerItems`, `modelItems`; today's `permissionItems`, `runtimeItems`.
- Produces:

```swift
struct ComposerChoicesRow: View {
  enum Style { case mac, phone }
  init(model: WorkspaceModel, _ source: ComposerPickerRow.Source, style: Style,
       openPlaces: @escaping () -> Void = {})
}
// identifiers: composer-choices (the row); picker-place, picker-permission (both styles);
// picker-provider, picker-model (mac); picker-runtime (phone)
```

- [ ] **Step 1: Write the failing tests**

Hosted with `HostedScreen`. Measure each choice's natural width once at 2,000 pt, then lay the row out at the width under test. Use the macModel fixture; "long folder" is `chooseFolder("/tmp/" + String(repeating: "a-very-long-folder-name-", count: 5))`.

```swift
// macDrawsFourChoices: roles are menu buttons (the folder a button); labels and values
#expect(label("picker-place") == "Folder"); #expect(label("picker-provider") == "Provider")
#expect(label("picker-model") == "Model"); #expect(label("picker-permission") == "Permissions")
#expect(value("picker-model") == "Default model"); #expect(value("picker-permission") == "As configured")
// macKeepsThePermissionWholeAt432: long folder, Claude Code, "Default model", "Bypass permissions"
#expect(abs(width("picker-permission") - natural("picker-permission")) < 0.5)
#expect(width("picker-place") >= 119.5)
#expect(width("picker-provider") < natural("picker-provider") - 20)   // its logo and arrow only
#expect(value("picker-provider") == "Claude Code")
// macCutsOnlyTheFolderFirst: offered = 120 + the other three's natural widths + 60
#expect(width("picker-provider") == natural("picker-provider")) // and the model, and the permission
// macCutsALongModelLast: model id of 60 characters, at 432: permission whole, model < natural
// aThreadsProviderIsText: role .staticText; model and permission are menu buttons; no picker-place
// noRuntimeStillOpensTheFolder: picker-provider is static text "No runtime"; picker-place is a button
// phoneIsOneLineWhenItFits: offered = 110 + natural(runtime) + natural(permission) + 40, long folder:
//   one midY for all three; width("picker-place") >= 109.5; the other two whole
// phonePutsTheFolderOnItsOwnLine: offered = 100 + natural(runtime) + natural(permission):
//   picker-place above the others, whole up to the row's width; the other two whole, on one midY
// phoneCutsALongModelLast: model id of 60 characters, offered 343: permission whole, runtime < natural
// phoneSpeaksTheProvider: value("picker-runtime") == "Claude Code, Default"; label "Runtime and model"
// phoneTargetsAre44: each choice's frame height >= 44, in one line and in two
// openPlacesIsCalled: a click on picker-place calls the closure once
```

- [ ] **Step 2: Run them and see them fail**

Run: `swift test --filter ComposerChoicesRowTests`
Expected: FAIL, `ComposerChoicesRow` not found.

- [ ] **Step 3: Implement `ChoiceLabel` and `ComposerChoicesRow`**

- `ChoiceLabel`: icon (`folder`, `shield`, or `RuntimeMark` at 12 pt), one line of text, and `chevron.down` at 8 pt when `opens`; icons in `LLA.Color.ghost`; horizontal inset `LLA.Space.s`; an `iconOnly` flag. Hover (Mac, only when `opens`): ink words on a `LLA.Color.surfaceRaised` rounded rectangle, radius 6, as `QuietPicker` draws. Mac words are `LLAFont.caption`, iPhone words `LLAFont.small`.
- The row's horizontal padding is `ComposerField.textLeading - LLA.Space.s`, so words line up under the field's text and end as far from its right edge.
- The folder is cut in the middle; the model at its tail.
- Mac: `ViewThatFits(in: .horizontal)` over the row with the provider's name, then with its logo alone. The folder's ideal width there is `min(natural, 120)`: `keepsWidth` reports the whole natural width as its ideal, so add a layout beside it that answers an unspecified proposal with the floor and otherwise takes what it is offered between the floor and its natural width. `permission` has layout priority 2 and the provider 1. The provider carries `.help(<its name>)`, so its name is there when only the logo is.
- iPhone: `ViewThatFits` over one line (folder floor 110, by the same layout), then the folder over the other two, where a model too long for its line is cut at its tail and the permission stays whole. At `dynamicTypeSize.isAccessibilitySize`, one choice a line. Every choice has `frame(minHeight: 44)`.
- The iPhone's model choice opens `runtimeItems` (today's list of every provider and its models) and draws the provider's logo with `model.short`; a B4 agent draws its name there. The Mac's provider and model open `providerItems` and `modelItems`.

- [ ] **Step 4: Run the tests, and every suite that uses `HostedScreen`**

Run: `swift test --filter "ComposerChoicesRowTests|ComposerSummaryLineTests|SidebarViewsTests|SidebarPopoverTests|SidebarCardTests|PhoneListViewsTests|MarkdownViewTests|StepRowTests|DenseTranscriptViewTests|ImportJourneyTests"`
Expected: PASS.

- [ ] **Step 5: Commit**: "Draw the composer's choices as small menus"

---

### Task 3: The Mac draws the row

**Files:**
- Modify: `Sources/WorkspaceUI/NewThread/NewThreadView.swift` (`summaryLines`, the type's comment), `Sources/WorkspaceUI/ComposerView.swift:145-150`
- Modify: `Sources/WorkspaceUI/NewThread/ComposerSummary.swift` (keep only the statics `placeText`, `runtimeText`, `noRuntime`; it becomes an `enum`)
- Delete: `Sources/WorkspaceUI/NewThread/ComposerSummaryLine.swift`
- Rename: `Tests/WorkspaceUITests/ComposerSummaryLineTests.swift` to `ComposerRowPlacementTests.swift`
- Test: `Tests/WorkspaceUITests/ComposerSummaryTests.swift`, `Tests/WorkspaceUITests/SnapshotTests.swift` (`composerSummaryLines`), `Tests/macOSSmoke/UITests/ComposerMenusSmokeTests.swift` (create)

**Interfaces:**
- Consumes: `ComposerChoicesRow(model:_:style:openPlaces:)`, `NewThreadView.placesOpen`, `closePlaces()`.
- Produces: `composer-choices` on the Mac's new-thread screen and in a thread, in place of `composer-summary`.

- [ ] **Step 1: Turn the line's tests into the row's**

In `ComposerRowPlacementTests`, keep each test of where the row stands, asking for `composer-choices` instead of `composer-summary`: a thread, a stored normal density, the new-thread screen, "Starting…" taking the row's place and the row returning, a failure under the row, a blocked reason under the row. Read a changed choice from `value("picker-provider")` and `value("picker-model")` ("Claude Code", "Opus") in the two tests that follow a palette command. Delete `theLineIsNotAControl` and `aLongPlaceIsCutAndTheRuntimeIsWhole` (Task 2 covers the opposite). Add:

```swift
// theFolderOpensTheStartInList: click picker-place on the new-thread screen
try await screen.until("the list") { screen.has("place-palette") }
// aHiddenQuestionKeepsItsPlace: the question chip's frame ends left of picker-provider's, on one row
```

- [ ] **Step 2: Run them and see them fail**

Run: `swift test --filter ComposerRowPlacementTests`
Expected: FAIL, no `composer-choices`.

- [ ] **Step 3: Draw the row and remove the line**

The new-thread screen passes `openPlaces: { placesOpen = true }`; a thread passes nothing. In `ComposerSummaryTests` keep the `placeText` cases and drop those of the removed `text`, `spoken`, `draft` and `thread`, which `ComposerChoicesTests` now covers. Rename the captures `composer-choices-*`, keeping today's seven cases, and add the 432 pt case and a hovered choice.

- [ ] **Step 4: Run the unit tests in two parts at the same time**

Run together: `swift test --filter "ComposerRowPlacementTests|ComposerSummaryTests|DetailMinimumSizeTests"` and, once it has built, `swift test --skip-build --filter "PaletteTests|NewThreadDraftTests|SnapshotTests"`
Expected: PASS. `DetailMinimumSizeTests` proves the row does not raise the window's minimum size.

- [ ] **Step 5: Write the smoke test and run it**

`ComposerMenusSmokeTests.testTheMenusChangeTheDraftAndTypingGoesOn` (fixture and window as `PaletteSmokeTests`, 900 by 640), on the new-thread screen with "Hello" typed:

```swift
// model: click picker-model, click menu item "GPT Fake"; value becomes "GPT Fake"; type " a"; composer == "Hello a"
// permission: click picker-permission, click "Read only"; value "Read only"; type " b"; composer == "Hello a b"
// the same provider again: click picker-provider, click "Codex"; model still "GPT Fake", permission still "Read only"
// Escape: click picker-permission, press Escape; type " c"; composer == "Hello a b c"
// folder: click picker-place; place-palette appears; click no-folder; it closes; type " d"; composer ends " d"
// nothing sent: `fixture.resumeCount()` does not throw
```

If typing after a menu does not reach the composer, set the view's `focused = true` from a `chosen: () -> Void` closure on `ComposerChoicesRow`, called after each choice, and add the same assertion to the test.

Run: `./Scripts/test-macos-smoke.sh -only-testing:WorkspaceSmokeTests/ComposerMenusSmokeTests -only-testing:WorkspaceSmokeTests/PaletteSmokeTests`
Expected: PASS.

- [ ] **Step 6: Look at it**

Take captures of the new-thread screen and a thread, light and dark, each with one menu open, and compare them with `small-menus-cases-v4.html`. Fix what differs from the spec.

- [ ] **Step 7: Commit**: "Make the Mac composer's choices small menus"

---

### Task 4: The iPhone's new-thread screen draws the row

**Files:**
- Modify: `Sources/WorkspaceUI/Tabs/GlassComposer.swift`, `Sources/WorkspaceUI/NewThread/NewThreadView.swift` (the compact branch)
- Modify: `Sources/WorkspaceUI/NewThread/ComposerPickerRow.swift` (`ComposerPickerMenu.place`: only a thread's is left; `openPlaces` goes from that type)
- Modify: `Tests/iOSLayout/Harness/LayoutApp.swift` (`LAYOUT_WIDTH`: the root's width in points, centred; `LAYOUT_LONG_PLACE=1`: the environment is named "customer-portal-billing-service")
- Test: `Tests/iOSLayout/UITests/GlassComposerTests.swift`, `Tests/iOSLayout/UITests/BannerLayoutTests.swift` (`checkComposerAlignment`, `checkPlaceSheet`), `Tests/iOSLayout/UITests/TabStripTests.swift`

**Interfaces:**
- Consumes: `ComposerChoicesRow(model:_:style: .phone, openPlaces:)`.
- Produces: `GlassComposer.init` without `menu:` (an extension `where Menu == EmptyView`), which draws no ＋ and gives the capsule the whole width.

- [ ] **Step 1: Change the layout tests**

```swift
// testNewThreadComposerShowsItsChoices (replaces testNewThreadComposerIsAGlassCluster)
XCTAssertFalse(app.buttons["composer-plus"].exists)
XCTAssertEqual(place.value as? String, "No folder"); XCTAssertEqual(runtime.value as? String, "Codex, Default")
XCTAssertEqual(permission.value as? String, "As configured")
for choice in [place, runtime, permission] { XCTAssertTrue(hittable(choice)); XCTAssertGreaterThanOrEqual(choice.frame.height, 44) }
// permission: tap, tap "Read only": value "Read only", and the keyboard is still up
// testModelPickerSwitchesBetweenMirroredRuntimes: tap picker-runtime directly; after "Fable" the value is
//   "Claude Code, Fable", after "GPT-6.3-Astra" it is "Codex, GPT-6.3-Astra"
// testLongNamesPutTheFolderOnItsOwnLine: model-picker, LAYOUT_WIDTH 375, LAYOUT_LONG_PLACE 1, the environment
//   chosen, GPT-6.3-Astra, Full access: place.maxY <= runtime.minY; runtime and permission on one midY;
//   every frame inside the 375 pt
// testLargeTextKeepsTheChoices: XXXL and AccessibilityXXXL: each choice hittable and inside the screen;
//   at AccessibilityXXXL the three are on three lines
// testNewThreadShowsTheTabsUnderTheChoices (TabStripTests): open a thread, back, new thread, dismiss the
//   keyboard: permission.maxY <= the strip's minY; with the keyboard up the strip is not shown
// testThreadComposerIsAGlassCluster: unchanged
// checkComposerAlignment gains `plus: Bool`; without it editor.minX == 32
// checkPlaceSheet taps picker-place, and after the choice its value is "Layout environment"
```

- [ ] **Step 2: Run them and see them fail**

Run: `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/GlassComposerTests`
Expected: FAIL, no `picker-place`.

- [ ] **Step 3: Implement**

Under the field, in this order: the row, `statusLine`, the tab strip. `placeSheet` stays where it is, opened by the row's `openPlaces`.

- [ ] **Step 4: Run the layout suite**

Run: `./Scripts/test-ios-layout.sh` in the background, and meanwhile `swift test --filter "ComposerChoicesRowTests|ComposerChoicesTests|NewThreadDraftTests"`
Expected: PASS, no test skipped that ran before.

- [ ] **Step 5: Look at it**

From the run's attachments, compare the new-thread screen, light and dark (`LAYOUT_DARK`), with `iphone-new-thread-v3.html` and `iphone-row-cases-v3.html`: keyboard up and down, each menu open, long names at 375 pt, and both large text sizes.

- [ ] **Step 6: Commit**: "Show a new thread's choices under the iPhone's field"

---

### Task 5: Records, and the whole check

**Files:**
- Create: `docs/decisions/D-NNN-composer-small-menus.md` (number from `Scripts/docs-index.sh --next`, taken when the pull request opens; D-356 today), `docs/verification/<date>-composer-small-menus.md`
- Modify: `AGENTS.md` (the composer sentence in the `viewSettings` paragraph; the iPhone's composer paragraph), `docs/milestones.md:588` and `:899`, and stale comments in `ComposerPickerRow.swift` that name `ComposerSummaryLine`

- [ ] **Step 1: Write the decision**: the four choices are menus on the Mac and on the iPhone's new-thread screen; provider and model are two menus on the Mac and one on the iPhone, and why; the order in which things give way on each; the ＋ stays only inside a thread. It amends D-224, D-288 and D-298, without editing their files.
- [ ] **Step 2: Bring `AGENTS.md` and `docs/milestones.md` up to date** with the new names and tests.
- [ ] **Step 3: Run every check, the independent ones at the same time**

`swift test` (in CI's two parts, `WorkspaceStorageTests|CoordinatorTests` and the rest); `swift format lint --strict --recursive Sources Tests Apps Package.swift`; `Scripts/docs-index.sh --check` (in the background: it takes over a minute); both app builds (`B4App-macOS`, `B4App-iOS`); the whole macOS smoke suite. The iOS layout suite ran in Task 4 and runs again if anything it covers changed since.
Expected: all pass, and `grep -rn "ComposerSummaryLine\|composer-summary" Sources Tests AGENTS.md` finds nothing.

- [ ] **Step 4: Write the gate record**: what ran and its numbers, what was looked at on screen, and what was not checked (VoiceOver speaking the row, Tab with the Mac's full keyboard access on, a real iPhone).
- [ ] **Step 5: Commit**: "Record the composer's small menus"
