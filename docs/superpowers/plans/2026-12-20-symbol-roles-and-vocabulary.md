# Symbol Roles and Vocabulary Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every system symbol in the app takes its name from one type and its size, weight and colour from a role, with one symbol per meaning and a test that fails when an icon is added outside the rule.

**Architecture:** A `Glyph` enum names every symbol by meaning and a `GlyphRole` enum fixes size and weight per platform; `GlyphImage` draws a glyph in a role, and system-drawn sites (menus, bar items, swipe actions) take `glyph.symbol` only. The work goes in three visible stages: move every name into `Glyph` with nothing changing on screen, then apply the roles surface by surface, then change the seven symbols whose meaning had two drawings. A source-scanning test keeps string literals out.

**Tech Stack:** Swift 6, SwiftUI, SF Symbols, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-19-icon-system-design.md`, sections "The roles", "One symbol per meaning", "How it is enforced" and "What changes in tests and records". The status marks and step glyphs are a separate plan, `docs/superpowers/plans/2026-12-20-status-marks-and-step-glyphs.md`; the two do not depend on each other. If that plan has landed, `StepRowView` and `TaskListRow` no longer name `checkmark`, `xmark` or `minus`, and `LLAStatusIcon` names no symbol; skip those sites.

## Global Constraints

- Roles, in points (Mac / iPhone): Control 14 / 18 regular; Control on a fill, the button style's own size, semibold; Inline, the label's size and weight in an 18 pt column; Indicator 10 / 13 semibold; Key cap 10.5 medium (unchanged, D-221); Accessory `ThreadRowMetrics.accessoryGlyph` (9 / 10, unchanged, D-307); Fitted, a fraction of its container, regular.
- On iOS, sizes scale with Dynamic Type the way `LLAFont` does (`relativeTo`).
- System-drawn icons (menus and context menus on both platforms, the iPhone's navigation-bar items, swipe actions, the tab strip's menu) take only the symbol: no size or weight is set on them.
- Colour: a control is ink when it is its surface's one main action, muted otherwise, and ink while it reports a state that is on. An inline icon beside an ink label is muted. Danger is for delete and failure only; an icon whose label is in the accent or in danger takes that colour.
- No button's target size, action, label, shortcut, accessibility label or identifier changes.
- Not touched: the runtime marks' drawings, the app icon, the LLA mark, the widget, key caps, `ProgressView` for the app's short waits.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift` passes before every commit.
- Commit only on this branch; do not push or open a pull request unless the owner asks.

## Review Focus

1. **A symbol name that does not exist on one platform** (a typo, or a name newer than the deployment target, macOS 26 and iOS 26): the icon silently draws nothing. Pinned in Task 1 (`everyGlyphIsARealSymbol`) and by the iOS launch assertion in Task 1.
2. **A new icon added with a string literal next month**: it must fail a test, not slip in. Pinned in Task 2 (`noSymbolIsNamedOutsideGlyph`).
3. **An accessibility text size on the iPhone**: role sizes grow with the text and a row's lead column grows with them, so icons and labels do not collide. Pinned in Task 3 (`rolesGrowWithTheText`).
4. **Right-to-left layouts**: "Open elsewhere" must mirror; `arrow.up.forward.square` does and `arrow.up.right.square` does not. Pinned in Task 4 (`theVocabularyIsTheSpecs`).
5. **A row's width arithmetic** (the thread row's accessories, the palette's lead column): a role change must not make text that fitted truncate. Pinned by `ThreadAccessoryTests` (unchanged, must stay green) and Task 3 (`theLeadColumnIsEighteenEverywhere`).

## File Structure

| File | Responsibility |
|---|---|
| `Sources/WorkspaceUI/Theme/Glyph.swift` (new) | Every symbol the app uses, named by meaning. |
| `Sources/WorkspaceUI/Theme/GlyphRole.swift` (new) | The roles, their numbers per platform, and `GlyphImage`. |
| About 40 files under `Sources/WorkspaceUI` and `Apps` (modify) | Take glyphs and roles instead of string literals and hand-set fonts. |
| `Apps/iOS/B4App/AppDelegate.swift` (modify) | A debug-only check at launch that every glyph resolves on iOS. |
| `Tests/WorkspaceUITests/GlyphTests.swift` (new); `MacTopBarTests.swift`, `InspectorTests.swift`, `RemediationTests.swift`, `PaletteTests.swift` (modify) | Tests. |

---

### Task 1: The glyph and role types

**Files:**
- Create: `Sources/WorkspaceUI/Theme/Glyph.swift`, `Sources/WorkspaceUI/Theme/GlyphRole.swift`
- Modify: `Apps/iOS/B4App/AppDelegate.swift`
- Test: `Tests/WorkspaceUITests/GlyphTests.swift`

**Interfaces:**
- Produces:

```swift
/// Every system symbol the app draws, named for what it means.
public enum Glyph: String, CaseIterable, Sendable {
  // One case per meaning. Cases the later tasks name:
  case viewOptions, viewOptionsFiltered, editEnvironment, rename, rightPanel, backgroundTasks,
    backgroundTasksAccessory, play, stop, markUnread, close, clearField, abandonTurn, openElsewhere,
    add, warning, search, newThread, send, more, disclosureClosed, disclosureOpen, tick, back
  // ... and one case for every other meaning the inventory finds.
  public var symbol: String { get }
}

public enum GlyphRole: Equatable, Sendable {
  case control, controlOnFill(CGFloat), inline, indicator, keyCap, accessory, fitted(CGFloat)

  /// The role's point size and weight on a platform; `nil` size means "the surrounding label's font".
  struct Spec: Equatable { var size: CGFloat?; var weight: Font.Weight?; var textStyle: Font.TextStyle }
  func spec(phone: Bool) -> Spec
  /// The lead column an inline glyph is centred in.
  static let leadColumn: CGFloat = 18
}

/// A glyph drawn in a role. `inline` inherits the font around it and centres in the 18 pt column.
public struct GlyphImage: View {
  public init(_ glyph: Glyph, role: GlyphRole)
}
```

- [ ] **Step 1: Take the inventory**

Run: `grep -rnE 'systemName:|systemImage:|symbol: "|glyph = "|systemImage = "' Sources/WorkspaceUI Apps --include='*.swift'`
Expected: about 130 lines naming 76 distinct symbols. This list is the source for the enum's cases; keep it open for Task 2.

- [ ] **Step 2: Write the failing tests**

```swift
@Suite struct GlyphTests {
  @Test func everyGlyphIsARealSymbol() {
    for glyph in Glyph.allCases {
      #expect(NSImage(systemSymbolName: glyph.symbol, accessibilityDescription: nil) != nil, "\(glyph): \(glyph.symbol)")
    }
  }

  @Test func theRolesAreTheSpecs() {
    #expect(GlyphRole.control.spec(phone: false) == .init(size: 14, weight: .regular, textStyle: .body))
    #expect(GlyphRole.control.spec(phone: true) == .init(size: 18, weight: .regular, textStyle: .body))
    #expect(GlyphRole.indicator.spec(phone: false) == .init(size: 10, weight: .semibold, textStyle: .caption2))
    #expect(GlyphRole.indicator.spec(phone: true) == .init(size: 13, weight: .semibold, textStyle: .footnote))
    #expect(GlyphRole.controlOnFill(15).spec(phone: false) == .init(size: 15, weight: .semibold, textStyle: .body))
    #expect(GlyphRole.keyCap.spec(phone: false) == .init(size: 10.5, weight: .medium, textStyle: .caption2))
    #expect(GlyphRole.accessory.spec(phone: false).size == ThreadRowMetrics.mac.accessoryGlyph)
    #expect(GlyphRole.accessory.spec(phone: true).size == ThreadRowMetrics.phone.accessoryGlyph)
    #expect(GlyphRole.inline.spec(phone: false).size == nil)
    #expect(GlyphRole.fitted(9.6).spec(phone: true) == .init(size: 9.6, weight: .regular, textStyle: .body))
    #expect(GlyphRole.leadColumn == 18)
  }
}
```

- [ ] **Step 3: Run them to see them fail**

Run: `swift test --filter GlyphTests`
Expected: does not compile ("cannot find 'Glyph' in scope").

- [ ] **Step 4: Implement `Glyph`**

One case per meaning in the inventory, named for the action or thing it labels (`.pin`, `.archive`, `.delete`), never for the drawing. Where today one meaning has two symbols, keep both symbols for now under two cases whose names say where they are used (for example `.editEnvironmentPhone`); Task 4 removes them. The named cases above map to: `viewOptions` `line.3.horizontal.decrease`; `viewOptionsFiltered` `line.3.horizontal.decrease.circle.fill`; `editEnvironment` `slider.horizontal.3`; `rename` `pencil`; `rightPanel` `sidebar.trailing`; `backgroundTasks` `play.circle`; `backgroundTasksAccessory` `play.fill`; `play` `play.fill`; `stop` `stop.fill`; `markUnread` `circle.fill`; `close` `xmark`; `clearField` `xmark.circle.fill`; `abandonTurn` `xmark.circle`; `openElsewhere` `arrow.up.forward.square`; `add` `plus`; `warning` `exclamationmark.triangle`; `search` `magnifyingglass`; `newThread` `square.and.pencil`; `send` `arrow.up`; `disclosureClosed` `chevron.right`; `disclosureOpen` `chevron.down`; `tick` `checkmark`; `back` `chevron.backward`. `more` and every other case take the symbol the inventory shows.

- [ ] **Step 5: Implement `GlyphRole` and `GlyphImage`**

`spec(phone:)` returns the numbers in the test. `GlyphImage` applies `LLAFont`-style scaling (`Font.system(size:weight:)` on the Mac; on iOS a size scaled `relativeTo` the spec's text style) and, for `inline`, sets no font and a `@ScaledMetric` frame of width `leadColumn`.

- [ ] **Step 6: Add the iOS launch check**

In `AppDelegate`'s launch, inside `#if DEBUG`: `for glyph in Glyph.allCases { assert(UIImage(systemName: glyph.symbol) != nil, "missing symbol \(glyph.symbol)") }`. The iOS layout tests launch a Debug build, so a missing symbol fails them.

- [ ] **Step 7: Run the tests and commit**

Run: `swift test --filter GlyphTests`
Expected: 2 tests pass.

```bash
git add Sources/WorkspaceUI/Theme/Glyph.swift Sources/WorkspaceUI/Theme/GlyphRole.swift Apps/iOS/B4App/AppDelegate.swift Tests/WorkspaceUITests/GlyphTests.swift
git commit -m "feat(icons): one type names every symbol, one names the roles"
```

---

### Task 2: Move every symbol name into `Glyph`, with nothing changing on screen

**Files:**
- Modify: every file the Task 1 inventory lists, and the types that carry a symbol as a `String`
- Test: `Tests/WorkspaceUITests/GlyphTests.swift`, `MacTopBarTests.swift`, `InspectorTests.swift`, `RemediationTests.swift`, `PaletteTests.swift`

**Interfaces:**
- Consumes: `Glyph` (Task 1).
- Produces: these stored names change type from `String` to `Glyph`, keeping their property names: `CommandDefinition.symbol`, `PaletteModel`'s item `symbol`, `SlashCommands`' `symbol`, `ThreadAccessory.symbol`, `InspectorPane.systemImage` (renamed `glyph`), `InspectorButton.glyph`, `BackgroundPage`'s `glyph`, `TaskBadgeLabel.glyph`, `TopBar`'s `systemImage` and `face(filtered:)` (its tuple's first member becomes `glyph: Glyph`), `SidebarRowLabel` and `ProfileMenuItem`'s `systemImage`, `WorkspaceModel.systemImage` (line 54), the sign-in pills' `systemImage`. Their call sites pass `.case` and read `.symbol` only where SwiftUI needs a string.

- [ ] **Step 1: Write the failing test**

```swift
  /// A string literal passed as a symbol name anywhere but `Glyph.swift` is an icon outside the rule.
  @Test func noSymbolIsNamedOutsideGlyph() throws {
    let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    let pattern = try Regex(#"(systemName|systemImage|symbol|glyph)\s*[:=]\s*""#)
    var offenders: [String] = []
    for directory in ["Sources/WorkspaceUI", "Apps"] {
      let files = FileManager.default.enumerator(at: root.appendingPathComponent(directory), includingPropertiesForKeys: nil)!
      for case let file as URL in files where file.pathExtension == "swift" && file.lastPathComponent != "Glyph.swift" {
        for (number, line) in try String(contentsOf: file, encoding: .utf8).split(separator: "\n", omittingEmptySubsequences: false).enumerated()
        where line.contains(pattern) {
          offenders.append("\(file.lastPathComponent):\(number + 1)")
        }
      }
    }
    #expect(offenders.isEmpty, "\(offenders.joined(separator: ", "))")
  }
```

`KeyCap.symbol` returns names computed from a key, not literals at a call site; if the pattern catches its `switch`, move those names into `Glyph` cases too (`.keyCommand`, `.keyShift`, and so on) so the rule has no hole.

- [ ] **Step 2: Run it to see it fail**

Run: `swift test --filter GlyphTests`
Expected: `noSymbolIsNamedOutsideGlyph` fails, listing about 130 sites.

- [ ] **Step 3: Migrate, one group per commit, changing no font, colour or frame**

`Image(systemName: "x")` becomes `Image(systemName: Glyph.x.symbol)`; `Label("…", systemImage: "x")` and `Button("…", systemImage: "x")` take `Glyph.x.symbol`. Groups:

1. Lists and menus: `ThreadListView`, `SidebarView`, `ThreadsView`, `ThreadRowContent`, `ThreadAccessory`, `ProfileMenu`, `Tabs/ThreadTabStrip`, `TopBar`.
2. Palette, commands and pickers: `Palette/*`, `Theme/PickerList`, `NewThread/*`, `Inspector/*`, `BackgroundTasks/*`, `WorkspaceModel`.
3. Everything else: `SignIn/*`, `SessionImport/*`, `SettingsView`, `ConnectionsView`, `ConnectionCardView`, `B4ProjectsView`, `ComposerView`, `Tabs/GlassComposer`, `Questions/*`, `PhoneEnvironmentSheet`, `HostNotice`, `Markdown/MarkdownText`, `Theme/LLAForm`, `Theme/KeyCap`, `Theme/RuntimeMark`, `Theme/LLAStatusIcon`, `TaskListRow`, `StepRowView`, and `Apps/`.

After each group run `swift build` and the tests named below, then commit (`refactor(icons): <group> take their symbols from Glyph`).

- [ ] **Step 4: Point the tests that pin names at the type**

`MacTopBarTests` lines 14, 45, 48; `InspectorTests` lines 62, 93, 125; `RemediationTests` line 126; `PaletteTests`: compare against `Glyph` cases (`#expect(plain.glyph == .viewOptions)`), not strings.

- [ ] **Step 5: Run everything**

Run: `swift test --filter "GlyphTests|MacTopBarTests|InspectorTests|RemediationTests|PaletteTests|ThreadAccessoryTests"` then `swift test`
Expected: all pass; `noSymbolIsNamedOutsideGlyph` reports no offenders.

- [ ] **Step 6: Confirm nothing moved**

Run: `B4APP_SNAPSHOT_DIR="$TMPDIR/b4app-icons-before" swift test --filter SnapshotTests` on the commit before this task, and again into `b4app-icons-after` now. Compare the two directories file by file (`cmp`).
Expected: every capture is identical. A difference is a mistake in the migration; fix it before going on.

---

### Task 3: Apply the roles

**Files:**
- Modify: the call sites below
- Test: `Tests/WorkspaceUITests/GlyphTests.swift`

**Interfaces:**
- Consumes: `GlyphImage`, `GlyphRole` (Task 1), the `Glyph` call sites (Task 2).

- [ ] **Step 1: Write the failing tests**

```swift
  @Test func rolesGrowWithTheText() {
    // Hosted at .accessibility2 the control glyph's fitting height is greater than at .large (iOS scaling is
    // `relativeTo`; on the Mac host this pins that GlyphImage does not fix a frame that would clip).
    let large = NSHostingView(rootView: GlyphImage(.search, role: .control).environment(\.dynamicTypeSize, .large)).fittingSize
    let big = NSHostingView(rootView: GlyphImage(.search, role: .control).environment(\.dynamicTypeSize, .accessibility2)).fittingSize
    #expect(big.height >= large.height)
  }

  @Test func theLeadColumnIsEighteenEverywhere() {
    let inline = NSHostingView(rootView: GlyphImage(.rename, role: .inline).font(LLAFont.row)).fittingSize
    #expect(inline.width == 18)
    #expect(PickerRowMetrics.leadColumn == GlyphRole.leadColumn)
    #expect(PaletteMetrics.leadColumn == GlyphRole.leadColumn)
  }
```

`PickerRowMetrics.leadColumn` and `PaletteMetrics.leadColumn` stand for wherever `Theme/PickerList.swift` and `Palette/PaletteView.swift` hold their 16 pt lead column today; give each a named constant if it is a bare number, and make it `GlyphRole.leadColumn`.

- [ ] **Step 2: Run them to see them fail**

Run: `swift test --filter GlyphTests`
Expected: `theLeadColumnIsEighteenEverywhere` fails (16 is not 18).

- [ ] **Step 3: Apply each role, one commit per role**

Replace `Image(systemName:)` plus its hand-set `.font` with `GlyphImage(_, role:)` at app-drawn sites only. Leave every `Label`/`Button(_, systemImage:)` in a menu, context menu, navigation bar or swipe action alone.

| Role | Sites |
|---|---|
| `.control` | `TopBar`'s three buttons; the hover buttons in `ThreadListView` (`hoverButton`); `Inspector/InspectorPanel`'s header buttons; the "more" and "add" buttons in `ConnectionCardView`, `ConnectionsView` and `B4ProjectsView`; `HostNotice`'s close button. |
| `.controlOnFill(size)` | Send and Stop in `ComposerView` (`ComposerCircleStyle`: sizes 15 and 11 stay, weight goes from bold to semibold); the glass ＋ in `Tabs/GlassComposer` (17, already semibold); the hidden-question capsule in `Tabs/ThreadTabStrip`. |
| `.inline` | Lead icons in `Palette/PaletteView`, `Theme/PickerList`, `NewThread/PlacePaletteView`, `SidebarRowLabel`, `SettingsView`'s rows, the sign-in buttons, `Theme/LLAForm`'s notes. Beside an ink label the icon is `LLA.Color.muted`: this changes the five settings rows that draw it ink. |
| `.indicator` | Every chevron and tick the app draws: `ThreadListView:660`, `Theme/PickerList:104,113`, `Palette/PaletteView:188,523`, `NewThread/PlacePaletteView:270`, `ProfileMenu:412`, `Questions/QuestionChip:15`. |
| `.keyCap` | `Theme/KeyCap` (numbers unchanged). |
| `.accessory` | `ThreadAccessory`'s glyph (numbers unchanged). |
| `.fitted(size)` | The avatar's person, `BackgroundTaskTile`'s Stop (`LLA.Metrics.tileStop * 0.4`), `Theme/RuntimeMark`'s `network`. |

- [ ] **Step 4: Run the tests**

Run: `swift test`
Expected: all pass, including `ThreadAccessoryTests` untouched. A test that measured a width that legitimately changed (a 13 pt control now 14, a 9 pt indicator now 10, a 16 pt column now 18) is updated to the new number, named in the commit message.

- [ ] **Step 5: Commit** (if not already committed per role)

```bash
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "feat(icons): every app-drawn icon takes its size and weight from a role"
```

---

### Task 4: One symbol per meaning

**Files:**
- Modify: `Sources/WorkspaceUI/Theme/Glyph.swift` and the seven sites below
- Test: `Tests/WorkspaceUITests/GlyphTests.swift`

- [ ] **Step 1: Write the failing test**

```swift
  @Test func theVocabularyIsTheSpecs() {
    #expect(Glyph.viewOptions.symbol == "line.3.horizontal.decrease")
    #expect(Glyph.viewOptionsFiltered.symbol == "line.3.horizontal.decrease.circle.fill")
    #expect(Glyph.editEnvironment.symbol == "slider.horizontal.3")
    #expect(Glyph.rename.symbol == "pencil")
    #expect(Glyph.stop.symbol == "stop.fill")
    #expect(Glyph.markUnread.symbol == "circle.fill")
    #expect(Glyph.close.symbol == "xmark")
    #expect(Glyph.clearField.symbol == "xmark.circle.fill")
    #expect(Glyph.abandonTurn.symbol == "xmark.circle")
    #expect(Glyph.openElsewhere.symbol == "arrow.up.forward.square")
    #expect(Glyph.add.symbol == "plus")
    #expect(Glyph.rightPanel.symbol == "sidebar.trailing")
    #expect(Glyph.backgroundTasks.symbol == "play.circle")
    #expect(Glyph.backgroundTasksAccessory.symbol == "play.fill")
    #expect(Glyph.warning.symbol == "exclamationmark.triangle")
    // The second drawings are gone.
    let retired = ["line.3.horizontal.decrease.circle", "stop", "circle", "xmark.square", "arrow.up.right.square", "plus.circle"]
    for symbol in retired { #expect(!Glyph.allCases.map(\.symbol).contains(symbol), "\(symbol)") }
    #expect(CommandCatalog.definition(.threadStop).symbol == .stop)
    #expect(CommandCatalog.definition(.threadMarkUnread).symbol == .markUnread)
  }
```

`circle` stays if `Questions/AsyncQuestionCard`'s unchosen radio uses it (line 117): that is the radio pair, a different meaning, under its own case; then drop `"circle"` from `retired`. Use the catalog's real lookup in the last two lines.

- [ ] **Step 2: Run it to see it fail**

Run: `swift test --filter GlyphTests`
Expected: fails on the retired symbols.

- [ ] **Step 3: Make the seven changes, deleting each temporary case from Task 2**

| Site | Today | Becomes |
|---|---|---|
| `SidebarView.swift:306` (the iPhone's view options bar item) | hollow `.circle` unfiltered, `.circle.fill` filtered | `.viewOptions` unfiltered, `.viewOptionsFiltered` filtered |
| `SidebarView.swift:376` (the iPhone's Edit Environment menu) | `pencil` | `.editEnvironment` |
| `Palette/CommandCatalog.swift:172` (Stop turn) | `stop` | `.stop` |
| `Palette/CommandCatalog.swift:161` (Mark as unread) | `circle` | `.markUnread` |
| `ThreadsView.swift:183`, `Tabs/ThreadTabStrip.swift:248` (Close tab) | `xmark.square` | `.close` |
| `ProfileMenu.swift:236` | `arrow.up.right.square` | `.openElsewhere` |
| `PhoneEnvironmentSheet.swift:300` | `plus.circle` | `.add` |

- [ ] **Step 4: Run the tests and commit**

Run: `swift test --filter "GlyphTests|PaletteTests|MacTopBarTests"` then `swift test`
Expected: all pass.

```bash
git add Sources/WorkspaceUI Tests/WorkspaceUITests
git commit -m "feat(icons): one symbol per meaning on the Mac and the iPhone"
```

---

### Task 5: The gate, and the records

**Files:**
- Create: `docs/decisions/D-NNN-one-rule-for-icons.md`, `docs/verification/YYYY-MM-DD-one-rule-for-icons.md`, captures under `docs/screenshots/`
- Modify: `docs/milestones.md`

- [ ] **Step 1: Run the whole gate**

```bash
swift build
swift test
swift format lint --strict --recursive Sources Tests Apps Package.swift
./Scripts/generate-project.sh
xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'
xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'
./Scripts/test-ios-layout.sh
B4APP_SNAPSHOT_DIR="$TMPDIR/b4app-icons" swift test --filter SnapshotTests
```
Expected: every command succeeds; the layout tests launch the Debug iOS app, so the launch check of Task 1 has run on iOS.

- [ ] **Step 2: Look at it running, on both platforms, in both appearances**

The spec says these numbers must be looked at before they are recorded: the iPhone's 18, 17 and 13; the Mac's 14 pt control; semibold for Send and Stop. Look at the Mac's top bar, the sidebar's hover buttons, the command palette, a picker, a thread's context menu, Settings, the composer; and on the iPhone the thread list's bar items and swipe actions, the composer cluster and the tab strip. Check: no icon reads heavier or lighter than the text beside it; the palette's and pickers' lead icons are muted; nothing truncates that fitted before. The iPhone's sizes may move by a point; change `GlyphRole.spec` and its test together, and record it.

- [ ] **Step 3: Write the records**

- `docs/decisions/D-NNN-one-rule-for-icons.md`, numbered with `Scripts/docs-index.sh --next` when the pull request is opened, in the log's one-bullet style: the roles and their numbers as built, the vocabulary table, how it is enforced, that it refines D-036 and keeps D-221 and D-307, and the calls the spec lists as made without the owner (system-drawn icons take only the symbol; the system spinner stays for short waits; inline icons are muted and take their label's weight; lead columns are 18 pt).
- `docs/verification/YYYY-MM-DD-one-rule-for-icons.md`, first line `## YYYY-MM-DD: <title>`: Step 1's commands and results, what Step 2 found, what was not checked.
- `docs/milestones.md`: one line in the file's style.

- [ ] **Step 4: Check and commit**

Run: `Scripts/docs-index.sh --check`
Expected: passes.

```bash
git add docs/decisions docs/verification docs/milestones.md docs/screenshots
git commit -m "docs: record the icon rule, with captures"
```
