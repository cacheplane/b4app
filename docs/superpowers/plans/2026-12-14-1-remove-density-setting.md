# Remove the density setting: implementation plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The Mac always draws as Dense does today (tight quiet rows, the composer's one-line summary), and the density setting, its Display page and its protocol field are gone.

**Architecture:** Three UI tasks delete the branches on `viewSettings.density` in `WorkspaceUI` (rows, composer, Display page) and leave its tests free of the field; one task then removes `ViewSettings.density`, `Density`, `impliedDensity` and the `density` parameter from the protocol and from every caller (the Mac's store, the phone's mirror, the router), which must change together to compile. The `density` column stays in all three stores, in `ArchiveCodec`'s column history and in `SyncColumns`; nothing reads or sets it. One pull request.

**Tech Stack:** Swift 6.2, SwiftUI, Swift Testing; PostgreSQL (coordinator store) and SQLite (mirror) untouched in schema; no new dependency, no migration, no hub change.

**Spec:** `docs/superpowers/specs/2026-12-14-remove-density-setting-design.md` (approved by the owner 2026-12-14; approach A)

## Global Constraints

- The Mac draws quiet threads in tiny rows, 20 pt with an 11 pt title (`LLA.Metrics.threadRowTiny`, `LLAFont.rowTiny`), in the places `ThreadListView.tiny` names today: the lower list, the rows Collapsed's and Hidden's rows open, and the selected row kept out of the stow. The top list, "By environment", archived rows and the "N more" row keep 28 pt.
- The Mac's composer draws `ComposerSummaryLine` in place of the picker row, in a thread and on the new-thread screen. The phone and the iPad are unchanged: 44 pt rows, `ComposerPickerRow` / `GlassComposer` (D-224, D-288).
- No migration is added and no applied migration is edited (D-178): `Sources/WorkspaceStorage/SQL/0015_density.sql`, `MirrorSchema.version10` and the hub's `0022` stay as they are.
- `Hub/` code is untouched. `Tests/Fixtures/sync/*.json` are not edited.
- `ArchiveCodec` keeps `density` (`ArchiveCodec.swift:79`, `:114`, `:350`).
- `SyncColumns.phoneWritable["viewSettings"]` keeps `"density"`: `OrganisationSchemaTests.theTriggerClockedListEqualsSyncColumns` requires the 0015 trigger's list and `SyncColumns.clocked` to be equal, and the trigger cannot change without a migration.
- `ViewSettings` still decodes leniently: a `density` key is ignored; `quietThreads` `small` and `tiny` read as `.shown`. Its encoder writes no `density` key.
- `DenseTranscript`, `StepRowView`, `DenseTranscriptTests`, `TaskListRowTests`, `TranscriptCorpusTests` and the `dense-thread-*` snapshot names are the transcript (D-255), not the setting. Do not touch or rename them.
- The Mac's place palette (`NewThreadView.placesOpen`, `PlacePaletteView`) and `ComposerPickerRow`'s macOS branches stay compiled; removing them is not in this plan.
- Every task ends green on `swift build` and its filtered tests; `swift format lint --strict --recursive Sources Tests Apps Package.swift` is clean before each commit.
- Decision number: take it with `Scripts/docs-index.sh --next` when the pull request is opened, not before. This plan writes `D-NNN`.

## Review Focus

1. A row that still says `density: "normal"` (an older Mac of the account, the hub's log): the Mac draws tight rows and the line anyway. Pinned in Task 2 (`aStoredNormalDensityStillDrawsTheLine`) and Task 4 (`aStoredDensityIsIgnoredAndNeverWritten`).
2. A stored `quietThreads` of `tiny` with no density, replaced by a sidebar change, locally or by a pull: `quietThreads` changes and nothing is written, logged or queued for `density`. Pinned in Task 4 (store, remote apply, mirror write).
3. A `density` change arriving from another device after the upgrade: it merges by clock into the column, and `viewSettings()` answers the same settings as before. Pinned in Task 4 (`aRemoteDensityIsStoredByClockAndReadByNothing`, `aPulledDensityIsStoredAndReadByNothing`).
4. A `viewSettings.set` from an older client naming only `density`, or naming it beside other fields: decodes to the other fields alone, never fails. Pinned in Task 4 (`aSetDecodesLeniently`).
5. An archive made before this change, whose `viewSettings` row carries `density`: it restores, and the column comes back. Pinned in Task 4 (`viewSettingsSurviveBackupAndRestore`).

---

### Task 1: The Mac's quiet rows are always tight

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift:1351-1353` (delete `tightQuietRows`)
- Modify: `Sources/WorkspaceUI/ThreadListView.swift:343-350` (`tiny`), `:378-379` (delete the instance wrapper), `:387-434` (call sites), comments at `:100` and `:505`
- Modify (comments only): `Sources/WorkspaceUI/ListLayout.swift:41-42`, `Sources/WorkspaceUI/Theme/LLAFonts.swift:191`, `Sources/WorkspaceUI/Theme/LLATheme.swift:138`
- Test: `Tests/WorkspaceUITests/ThreadListHeightTests.swift` (rewrite), `Tests/WorkspaceUITests/DisplaySettingsTests.swift:38-49`, `Tests/WorkspaceUITests/SnapshotTests.swift:494-514` and `:574-650`, `Tests/WorkspaceUITests/ViewSettingsModelTests.swift:301-323`

**Interfaces:**
- Produces: `static func tiny(_ place: ThreadListView.RowPlace) -> Bool` (macOS only, replaces `tiny(_:tight:)`): true for `.lower`, `.collapsedOpened`, `.hiddenOpened`, `.selected`; false for `.top`, `.archived`. `WorkspaceModel.tightQuietRows` no longer exists.

- [ ] **Step 1: Rewrite the tests (they fail to compile until Step 3).**
  - `DisplaySettingsTests.onlyTheQuietPlacesAreTight`: for every `RowPlace`, `#expect(ThreadListView.tiny(place) == [.lower, .collapsedOpened, .hiddenOpened, .selected].contains(place))`.
  - `ThreadListHeightTests`: there is no normal height to compare with, so each test measures what one more row adds. Replace `shrink` with `static let tight = LLA.Metrics.threadRowTiny + LLA.Metrics.rowGap` (21) and `static let regular = LLA.Metrics.threadRow + LLA.Metrics.rowGap` (29); replace `heights(...)` with `static func height(_ threads: [ConversationThread], _ settings: ViewSettings, open: Bool = false, selected: String? = nil) async throws -> CGFloat` (builds the model, measures, disconnects). Keep the fixtures (`quiet`, `working`, `topList`, `archived`) and the hosting helper. The six tests become:
    - `aShownQuietRowIsTight`: 6 quiet minus 5 quiet `== tight`.
    - `collapsedOpenedAndSelectedRowsAreTight`: Collapsed, open, `selected: "q0"`: (5 quiet + 1 working) minus (4 quiet + 1 working) `== tight`; Collapsed, closed, 4 quiet + 1 working: `selected: "q0"` minus no selection `== tight`.
    - `aHiddenOpenedWorkingRowIsTight`: Hidden, open: (3 working + 4 quiet) minus (2 working + 4 quiet) `== tight`.
    - `aTopRowKeepsItsHeight`: for each `QuietThreads` mode, (`topList` + one more `waitingForUser` thread) minus `topList` `== regular`.
    - `aByEnvironmentRowKeepsItsHeight`: `.byEnvironment`: (4 quiet in `ListFixture.b4app` + loose) minus (3 quiet in it + loose) `== regular`.
    - `anArchivedRowKeepsItsHeight`: `showArchived: true`: (`topList` + 2 quiet + 4 archived) minus (`topList` + 2 quiet + 3 archived) `== regular`.
  - `SnapshotTests.quietThreadsInEachMode`: delete the three lines that switch to dense and render `macQuietThreads-shown-dense` (`:512-514`); fix the doc comment.
  - `SnapshotTests.denseSidebarDrawsQuietRowsTight` → `sidebarDrawsQuietRowsTight`: every `ViewSettings(... density: .dense)` loses the argument; `height(_:)` uses `ThreadListView.tiny(place)`; delete `#expect(model.tightQuietRows)` and the closing "Normal: nothing is tight" block (`:646-649`); renders are named `macSidebar-shown`, `macSidebar-collapsed-open`, `macSidebar-hidden-open`, `macSidebar-byEnvironment`. The `28` / `20` expectations stay.
  - Delete `ViewSettingsModelTests.tightQuietRowsAreTheMacsAtDense`.
- [ ] **Step 2: Run** `swift build --build-tests` — Expected: FAIL to compile (`ThreadListView.tiny` still takes `tight:`).
- [ ] **Step 3: Implement.** Make `tiny` a function of the place alone; delete the instance wrapper and `tightQuietRows`; call sites pass `Self.tiny(.top)` and so on. Reword the five comments that say "under Dense" or "whatever the density" to say the Mac's quiet rows are always tight.
- [ ] **Step 4: Run** `swift test --filter "ThreadListHeightTests|DisplaySettingsTests|ViewSettingsModelTests|SnapshotTests"` — Expected: PASS.
- [ ] **Step 5: Commit** `refactor(ui): the Mac's quiet rows are always tight`

### Task 2: The Mac's composer always draws the summary line

**Files:**
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift:1355-1363` (delete `denseComposer`)
- Modify: `Sources/WorkspaceUI/ComposerView.swift:132-138`
- Modify: `Sources/WorkspaceUI/NewThread/NewThreadView.swift:6`, `:220`, `:232-263`
- Modify (comments only): `Sources/WorkspaceUI/NewThread/ComposerSummaryLine.swift:3`, `Sources/WorkspaceUI/NewThread/ComposerSummary.swift:5`, `Sources/WorkspaceUI/NewThread/ComposerPickerRow.swift:10-16`
- Test: rename `Tests/WorkspaceUITests/DenseComposerTests.swift` → `Tests/WorkspaceUITests/ComposerSummaryLineTests.swift` (`git mv`; `HostedScreen` stays in it), `Tests/WorkspaceUITests/SnapshotTests.swift:1109-1190`, `Tests/WorkspaceUITests/ViewSettingsModelTests.swift:325-338`

**Interfaces:**
- Produces: no new name. The choice is made at compile time: `#if os(macOS)` draws `ComposerSummaryLine`, `#else` draws `ComposerPickerRow`, in both views. `WorkspaceModel.denseComposer` no longer exists.

- [ ] **Step 1: Rewrite the tests.**
  - Suite `DenseComposerTests` → `ComposerSummaryLineTests`. `listModel()` and `macModel(connections:environments:)` lose their `density` parameter, the scripted `viewSettingsGet` and the density expectation.
  - Delete `denseComposerFollowsTheDensityOnTheMac`, `aNormalThreadComposerIsUnchanged`, `aNormalNewThreadIsUnchanged`.
  - Rename `aDenseThreadComposerDrawsTheLineAndNoPickers` → `aThreadComposerDrawsTheLineAndNoPickers` and `aDenseNewThreadDrawsTheLineAndNoPickers` → `aNewThreadDrawsTheLineAndNoPickers`; assertions unchanged (`composer-summary` present, none of `picker-place`, `picker-permission`, `picker-runtime`, `send` and `composer` present, the label equals `ComposerSummary...spoken`).
  - The other tests keep their names and assertions; only the helper calls change.
  - Add `aStoredNormalDensityStillDrawsTheLine` (Review Focus 1): script `.viewSettingsGet` with the raw object `["arrangement": "needsYouFirst", "quietThreads": "shown", "showArchived": false, "density": "normal"]`, host the thread composer, expect `screen.has("composer-summary")` and no picker.
  - `SnapshotTests.denseComposers` → `composerSummaryLines`: `model(_ transport:)` loses density; delete the `normal` model and its `dense-composer-new-thread-normal` render (`:1140-1144`) and the blocked transport's `viewSettingsGet` script (`:1178-1179`); rename every `dense-composer-*` render to `composer-line-*`.
  - Delete `ViewSettingsModelTests.aDenseComposerIsTheMacsAlone`.
- [ ] **Step 2: Run** `swift test --filter ComposerSummaryLineTests` — Expected: FAIL. With no dense row scripted the model's density is normal, so the tests that look for `composer-summary` find the pickers, `aStoredNormalDensityStillDrawsTheLine` among them.
- [ ] **Step 3: Implement.**
  - `ComposerView`: under the field, `#if os(macOS)` `ComposerSummaryLine(summary: .thread(detail.thread, in: model))`, `#else` `ComposerPickerRow(model: model, .thread(detail.thread))`.
  - `NewThreadView.field`: `#if os(macOS)` `summaryLines(draft)`, `#else` `ComposerPickerRow(model: model, .draft(draft)).padding(.top, LLA.Space.s)` then `statusLine(draft)`. Rename `denseLines` → `summaryLines` and put it inside `#if os(macOS)`. Delete `openPlaces()` and the `openPlaces:` argument: the iOS row opens its own sheet (`ComposerPickerRow.swift:107-108`). `placesOpen` and the palette overlay stay (the `placePalette` snapshot still opens it through `init(model:placesOpen:)`).
  - Delete `denseComposer`. Reword the comments: the line is the Mac's composer row; the picker row is the iPad's.
- [ ] **Step 4: Run** `swift test --filter "ComposerSummaryLineTests|ComposerSummaryTests|SnapshotTests|DetailMinimumSizeTests|ViewSettingsModelTests"` — Expected: PASS.
- [ ] **Step 5: Commit** `refactor(ui): the Mac's composer always draws its summary line`

### Task 3: Remove the Display page and `setDensity`

**Files:**
- Delete: `Sources/WorkspaceUI/DisplaySettingsView.swift`
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift:28-62` (`SettingsPage`), `:1347-1349` (`setDensity`)
- Modify: `Sources/WorkspaceUI/SettingsView.swift:51`, `:146`
- Test: rename `Tests/WorkspaceUITests/DisplaySettingsTests.swift` → `Tests/WorkspaceUITests/QuietRowsTests.swift` (`git mv`), `Tests/WorkspaceUITests/RemediationTests.swift:119-127`, `Tests/WorkspaceUITests/SnapshotTests.swift:652-658`, `Tests/WorkspaceUITests/ViewSettingsModelTests.swift:101-107`, `:158-176`, `:237-249`, `:261-299`, `Tests/WorkspaceUITests/ListLayoutTests.swift:233`, `:272-288`, `:424-429`

**Interfaces:**
- Produces: `SettingsPage` cases `account, connections, servers, remoteAccess, diagnostics`; `allCases` on macOS `[.account, .connections, .servers, .remoteAccess, .diagnostics]`, elsewhere `[.account, .connections, .servers, .diagnostics]` (unchanged). No `WorkspaceModel.setDensity`. After this task nothing under `Sources/WorkspaceUI` or `Tests/WorkspaceUITests` names `ViewSettings.density` or `Density` (Task 2's raw `"density"` JSON key is the one mention).

- [ ] **Step 1: Rewrite the tests.**
  - Suite `DisplaySettingsTests` → `QuietRowsTests`. `displayIsTheSecondPageOnTheMacOnly` → `settingsHasNoDisplayPage`: `SettingsPage.allCases` equals the two lists above per platform, and `SettingsPage(rawValue: "display") == nil`. Delete `densityStartsNormal` and `theSwitchSaysDenseAndWhatItDoes`. Keep `theMenuOffersShownCollapsedHidden` and Task 1's `onlyTheQuietPlacesAreTight`.
  - `RemediationTests.pagesHaveTheirTitlesAndSymbols`: titles `["Account", "Connections", "B4 projects", "Remote access", "Diagnostics"]`, symbols `["person.crop.circle", "link", "server.rack", "iphone", "waveform.path.ecg"]`.
  - Delete `SnapshotTests.displaySettingsPage`.
  - `ViewSettingsModelTests`: delete `aDensitySetShowsAtOnceAndSendsOnlyDensity` and `aSlowReadDoesNotUndoADensitySet`. Where density stood for "a field the test does not touch", use `quietThreads: .collapsed`: `aRefusedSetPutsTheOldValueBack` starts from and expects `ViewSettings(quietThreads: .collapsed)`; `aSlowReadDoesNotUndoNewerValues` uses `current = ViewSettings(arrangement: .byEnvironment, quietThreads: .collapsed)`, `reread = ViewSettings(arrangement: .byEnvironment, quietThreads: .collapsed, showArchived: true)` and waits on `quietThreads == .collapsed`; `thePhoneReadsTheStoredValuesAndSendsNothing` reads `ViewSettings(quietThreads: .collapsed)`, emits it with `showArchived: true`, and expects `quietThreads == .collapsed`.
  - `ListLayoutTests`: delete the `ViewSettings(density: .dense)` line at `:233` and the whole `densityDoesNotChangeTheLayout`; at `:424-429` drop the loop and keep one expectation with `ViewSettings()`.
- [ ] **Step 2: Run** `swift test --filter "QuietRowsTests|RemediationTests"` — Expected: FAIL (`allCases` still holds `.display`).
- [ ] **Step 3: Implement.** Delete the case, its `title` and `systemImage` arms, its `view(model:)` arm, its name in the heading's `case .account, .display, .remoteAccess`, the file, and `setDensity`. Reword `SettingsPage.allCases`' comment (no Display page). The palette's settings items follow `allCases` (`PaletteModel.swift:251`, `:333`) and need no edit.
- [ ] **Step 4: Run** `swift test --filter WorkspaceUITests` — Expected: PASS. Then `grep -rnE "\.density|Density|setDensity|tightQuietRows|denseComposer|DisplaySettingsView" Sources/WorkspaceUI Tests/WorkspaceUITests` — Expected: no line.
- [ ] **Step 5: Commit** `feat(settings): remove the Display page and the Dense switch`

### Task 4: Remove density from the protocol, the store, the mirror and the router

**Files:**
- Modify: `Sources/WorkspaceProtocol/ViewSettings.swift` (whole file), `Sources/WorkspaceProtocol/Commands.swift:219-251`, `Sources/WorkspaceProtocol/HybridClock.swift:134` (comment only)
- Modify: `Sources/WorkspaceStorage/ViewSettingsStore.swift:4`, `:15-40`, `:62`; `Sources/WorkspaceStorage/RemoteApply.swift:274-319`
- Modify: `Sources/WorkspaceMirror/MirrorWrites.swift:172-185`, `:204-211`; `Sources/WorkspaceMirror/MirrorApply.swift:214-223`, `:299-322`; `Sources/WorkspaceMirror/MirrorTransport.swift:519-521`
- Modify: `Sources/Coordinator/Router.swift:240-242`
- Not modified: `Sources/WorkspaceStorage/ArchiveCodec.swift`, `Sources/WorkspaceStorage/SQL/*`, `Sources/WorkspaceMirror/MirrorSchema.swift`, `Tests/WorkspaceMirrorTests/MirrorMigrationTests.swift`, `Tests/WorkspaceProtocolTests/HybridClockTests.swift`, `Tests/WorkspaceStorageTests/OrganisationSchemaTests.swift`, the 0015 migration test in `ViewSettingsStoreTests` (`:192-257`), `Tests/Fixtures/sync/*`
- Test: `Tests/WorkspaceProtocolTests/ViewSettingsTests.swift`, `Tests/WorkspaceStorageTests/ViewSettingsStoreTests.swift:141-190`, `:259-282`, `Tests/WorkspaceStorageTests/RemoteApplyTests.swift:284-342`, `:377-399`, `:486-560`, `Tests/WorkspaceMirrorTests/MirrorViewSettingsTests.swift:172-362`, `Tests/CoordinatorTests/CoordinatorTests.swift:152-159`, `Tests/CoordinatorTests/HubPullTests.swift:361`, `:367`

**Interfaces:**
- Produces:
  - `ViewSettings` with `arrangement`, `quietThreads`, `showArchived` only; `init(arrangement: Arrangement = .needsYouFirst, quietThreads: QuietThreads = .shown, showArchived: Bool = false)`; `init(arrangement: String?, quietThreads: String?, showArchived: Bool?)`; `CodingKeys` `arrangement, quietThreads, showArchived`. No `Density`, no `impliedDensity`.
  - `ViewSettingsSet.Params` with `arrangement`, `quietThreads`, `showArchived` only, same lenient decoder otherwise.
  - `WorkspaceDatabase.setViewSettings(arrangement: ViewSettings.Arrangement? = nil, quietThreads: ViewSettings.QuietThreads? = nil, showArchived: Bool? = nil) throws -> ViewSettings` and the same signature on `MirrorStore`.
  - `SyncColumns.phoneWritable["viewSettings"]` unchanged, with this comment above it: "`density` stays: the Mac's 0015 trigger lists it and the lists must be equal (`OrganisationSchemaTests`); no build reads or sets it since D-NNN, and a value from an older device merges as inert data."

- [ ] **Step 1: Rewrite the protocol tests** (`ViewSettingsTests`).
  - `defaultsWhenEverythingIsMissing`: drop the `density` expectation; keep the JSON with `"density":null` decoding to the defaults.
  - `oldValuesReadAsDensityAndTheSidebarSetting` → `oldSidebarValuesReadAsShown`: through `ViewSettings(arrangement: nil, quietThreads: q, showArchived: nil)`, `"small"`, `"tiny"`, `nil` and `"nonsense"` give `ViewSettings()`; `"collapsed"` and `"hidden"` give their case.
  - Delete `onlyAnUnconvertedTinyImpliesDense`.
  - `densityRoundTripsThroughJSON` → `aStoredDensityIsIgnoredAndNeverWritten`: `{"quietThreads":"hidden","density":"dense"}` decodes to `ViewSettings(quietThreads: .hidden)`; `{"density":"huge"}` and `{"density":7}` to `ViewSettings()`; `{"arrangement":"needsYouFirst","quietThreads":"tiny","showArchived":false}` to `ViewSettings()`; the encoded object of `ViewSettings(quietThreads: .hidden)`, decoded as `[String: JSONValue]`, has exactly the keys `arrangement`, `quietThreads`, `showArchived`.
  - `aSetDecodesLeniently`: the first JSON keeps its `"density":"huge"`; add `params(#"{"density":"dense"}"#) == ViewSettingsSet.Params()` and `params(#"{"density":"dense","showArchived":true}"#) == ViewSettingsSet.Params(showArchived: true)`; `all` loses `density`, and its encoded object has no `density` key.
- [ ] **Step 2: Rewrite the store tests.**
  - `ViewSettingsStoreTests`: delete `densityIsStoredAndReadBack`. Replace `aSidebarChangeOnAnUnconvertedRowKeepsDense` with `aSidebarChangeWritesNoDensity`: (a) raw row `('view', 'tiny')`, then `setViewSettings(quietThreads: .collapsed) == ViewSettings(quietThreads: .collapsed)`, `storedRow(db)?["density"] == .some(nil)`, and `viewChanges(db)` holds no change whose `column` is `density`; (b) raw row `('view', 'tiny', 'huge')`, same set, `storedRow(db)?["density"] == .some("huge")`. In `viewSettingsSurviveBackupAndRestore`, set the column on `source` by raw SQL (`UPDATE "viewSettings" SET "density" = 'dense'`) before `export(to:)` and expect `storedRow(target)?["density"] == .some("dense")` after the restore; the test's existing `storedRow(target) == storedRow(source)` and change-log expectations stay (Review Focus 5).
  - `RemoteApplyTests`: in `remoteViewSettingsCreateAndMergeTheOneRow` drop `density: .dense` from both expected settings and add `storedDensity(db) == nil` after the stored `tiny` is replaced. `remoteDensityMergesByClock` → `aRemoteDensityIsStoredByClockAndReadByNothing`: same changes applied; expect `db.viewSettings() == ViewSettings()` each time, the `density` column clock as before, and `storedDensity(db) == "normal"` at the end. Delete `aPulledSidebarChangeKeepsTheDensityTinyImplied`, `aPulledDensityBeforeTheSidebarChangeIsKept`, `aPulledSidebarChangeKeepsAnUnknownDensity`; add `aPulledSidebarChangeWritesNoDensity`: a remote insert `["id": "view", "quietThreads": "tiny"]` then a remote update of `quietThreads` to `collapsed` leaves `ViewSettings(quietThreads: .collapsed)`, `storedDensity(db) == nil` and no `density` column clock; with the raw row `('view', 'tiny', 'huge')` the same update leaves `storedDensity(db) == "huge"`.
  - `CoordinatorTests` (`:152-159`): the fourth set is `ViewSettingsSet.Params(quietThreads: .shown)` and answers `ViewSettings(arrangement: .byEnvironment, quietThreads: .shown, showArchived: true)`; three events are still published.
  - `HubPullTests` (`:361`, `:367`): the expected settings lose `density: .dense`.
- [ ] **Step 3: Rewrite the mirror tests** (`MirrorViewSettingsTests`).
  - `tinyFromTheMacReadsAsDenseAndStaysTinyInTheMirror` → `tinyFromTheMacReadsAsShownAndStaysTinyInTheMirror`: every expected settings value is `ViewSettings()`; the stored text is still `tiny`.
  - `changingShowArchivedOnThePhoneLeavesTinyStored`: expected `ViewSettings(showArchived: true)` and `ViewSettings(arrangement: .byEnvironment, showArchived: true)`.
  - Delete `settingDensityOnAnEmptyMirrorInsertsOnlyDensity`, `replacingTinyAlsoWritesTheDensityItImplied`, `anUnknownStoredDensityIsKeptWhenTinyIsReplaced`, `aPulledSidebarChangeKeepsTheDensityTinyImplied`, `aPulledDensityBeforeTheSidebarChangeIsKept`, `aPulledSidebarChangeKeepsAnUnknownDensity`, `theTransportPassesDensity`. Keep `aFirstQuietThreadsWriteInsertsNoDensity`.
  - Add `replacingTinyWritesNoDensity`: pull `quietThreads` `tiny`; `setViewSettings(quietThreads: .hidden) == ViewSettings(quietThreads: .hidden)`; `stored(store, "density") == nil`; the outbox's columns other than `updatedAt` are exactly `["quietThreads"]`.
  - Add `aPulledDensityIsStoredAndReadByNothing`: apply `pulled("update", column: "density", value: "dense", ...)`; `stored(store, "density") == "dense"`; `store.viewSettings() == ViewSettings()`; then `setViewSettings(showArchived: true)` leaves the cell `dense` and queues no `density` change.
- [ ] **Step 4: Run** `swift build --build-tests` — Expected: FAIL (`density` arguments and `impliedDensity` still exist in sources; removed test references compile against the old API in places).
- [ ] **Step 5: Implement the protocol.** Remove `Density`, the property, both init parameters, `impliedDensity`, the coding key and the decoder line from `ViewSettings`; remove the field, the init parameter, the coding key and the decoder line from `ViewSettingsSet.Params`; add the `SyncColumns` comment.
- [ ] **Step 6: Implement the callers.**
  - `ViewSettingsStore`: drop the parameter, the `density` field, the implied-density read inside the write, and `density:` from the row read. The file's header says the `density` column 0015 added is kept, unread and unset.
  - `RemoteApply.mergeViewSettings`: drop `implied`, the `UPDATE ... "density"` after the merge, and `storedSidebar`; the per-column merge loop is unchanged (it still merges `density`, as `SyncColumns` lists it).
  - `MirrorWrites.setViewSettings`: drop the parameter, the field and the implied-density block. `MirrorApply.applyOne`: drop `carriesQuietThreads`, `implied`, the closing `UPDATE` and `storedSidebar`.
  - `Router` and `MirrorTransport`: stop passing `density:`.
- [ ] **Step 7: Run** `swift build`, then `swift test --filter "ViewSettingsTests|HybridClockTests|ViewSettingsStoreTests|RemoteApplyTests|OrganisationSchemaTests|MirrorViewSettingsTests|MirrorMigrationTests|CoordinatorTests|HubPullTests"` — Expected: PASS. Then `grep -rnE "Density|impliedDensity|density:" Sources --include='*.swift'` — Expected: no line (the remaining mentions are the quoted column name in `HybridClock.swift`, `ArchiveCodec.swift`, `MirrorSchema.swift` and comments).
- [ ] **Step 8: Commit** `feat(settings): density leaves the protocol; its column stays, unread`

### Task 5: The decision, the docs and the gate

**Files:**
- Create: `docs/decisions/D-NNN-one-density.md`, `docs/verification/YYYY-MM-DD-one-density.md` (the day the gate is run)
- Modify: `AGENTS.md:30`, `docs/schema.md:134`, `:299`, `docs/milestones.md:354`, `:553-554`, `:565`, `:750`, `:849`, `docs/compatibility.md` (after `:356`), `Hub/API.md:1329`, `:1332` (the wire reference's wording only; no hub code)

**Interfaces:**
- Consumes: the names Tasks 1 to 4 produced (`ThreadListView.tiny(_:)`, `ComposerSummaryLineTests`, `QuietRowsTests`, the three-field `ViewSettings`).

- [ ] **Step 1: Write the decision file.** First line `## YYYY-MM-DD (one density)`, a blank line, then one bullet `- **D-NNN The Mac draws one density, and the setting is removed (amends D-213, D-218 and D-224).**` with nested lines for: the owner's decision of 2026-12-14 and the spec and plan paths; what the Mac always draws (Global Constraints, first two lines); what was removed (`ViewSettings.density`, `Density`, `impliedDensity`, `setDensity`, the `density` parameter of `viewSettings.set`, `SettingsPage.display`, `DisplaySettingsView`, `tightQuietRows`, `denseComposer`, the implied-density write in both stores and both pull paths, which amends D-218's "write rule" and "a pulled change keeps it too"); what stays and why (the column in three stores, D-178; `ArchiveCodec`; `SyncColumns` and the trigger's list); what a mixed account sees (an older Mac still reads and writes `density`; a newer one ignores it; an old `tiny` reads as Shown); builder's calls (the compile-time `#if os(macOS)` in place of a model helper; `ThreadListHeightTests` measures what one row adds; renamed suites and snapshot names); not done (dropping the column, approach B; the Mac's place palette and `ComposerPickerRow`'s macOS branches, which no control on the Mac opens now); not checked (what the gate record lists).
- [ ] **Step 2: Update AGENTS.md's `viewSettings` paragraph (`:30`).** The first sentence loses "and density (normal or dense)". Replace "The old values `small` and `tiny` are read leniently (`tiny` as dense), and density is set on the Display page ... the phone has no Display page. Density changes the Mac's sidebar rows and composer and never a thread:" with: "The old values `small` and `tiny` are read as Shown. There is no density setting (D-NNN): the Mac always draws the threads that do not need you as tight rows (`ThreadListView.tiny`) and its composer as `ComposerSummaryLine` (`Sources/WorkspaceUI/NewThread/`, words from `ComposerSummary`) in place of the picker row, and the phone keeps its rows and pickers (D-224). The row's `density` column stays in the coordinator's table, the hub's and the mirror's, and in `SyncColumns` (the 0015 trigger's list must equal it); nothing reads or sets it." Then the sentence continues at "a thread is one transcript". Delete the later sentence "At dense the Mac's composer draws `ComposerSummaryLine` ... (D-224)."
- [ ] **Step 3: Update the other docs.**
  - `docs/schema.md:134` and `:299`: add that since D-NNN no build reads or sets `density`; the column, its clock and the trigger's list stay.
  - `docs/milestones.md`: add a checked line "One density (D-NNN)" beside `:354`, `fixture-tested`, naming `QuietRowsTests`, `ThreadListHeightTests`, `ComposerSummaryLineTests`, `ViewSettingsTests`, `ViewSettingsStoreTests`, `RemoteApplyTests`, `MirrorViewSettingsTests`; mark `:354` and `:554` as amended by D-NNN (the switch and the Display page are gone, Dense is the Mac's one layout); at `:553` and `:565` replace "at either density setting" with "the one transcript"; in the tables at `:750` and `:849` replace `DisplaySettingsTests` with `QuietRowsTests`, add `ComposerSummaryLineTests`, and add the new gate record.
  - `docs/compatibility.md`: one sentence after `:356`: from this build the Mac and the phone neither read nor set `viewSettings.density`; no migration and no deploy order; an older build of the same account keeps working and its density is ignored here.
  - `Hub/API.md:1329` and `:1332`: `tiny` reads as `shown`; `density` is kept and merged, and no current client reads or sets it (D-NNN).
- [ ] **Step 4: Run the whole gate.**

```bash
swift format lint --strict --recursive Sources Tests Apps Package.swift
swift build
swift test
./Scripts/generate-project.sh
xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'
xcodebuild build -project B4App.xcodeproj -scheme B4App-iOS -destination 'generic/platform=iOS Simulator'
Scripts/docs-index.sh --check
```

  Expected: lint prints nothing; both builds and the test run succeed; `--check` passes. The iOS build is required: Task 2 changed the `#else` branches `swift test` never compiles.
- [ ] **Step 5: Write the gate record** `docs/verification/YYYY-MM-DD-one-density.md`, first line `## YYYY-MM-DD: One density`: the commands of Step 4 and their results, and what was not checked (the running Mac app's sidebar and composer on screen unless looked at; the iPad's picker row; a second, older Mac on the same account). Re-run `Scripts/docs-index.sh --check`.
- [ ] **Step 6: Commit** `docs: one density (D-NNN)`. When opening the pull request, run `Scripts/docs-index.sh --next`, rename the decision file and replace every `D-NNN` (the file, `AGENTS.md`, `docs/schema.md`, `docs/milestones.md`, `docs/compatibility.md`, `Hub/API.md`, the `SyncColumns` comment), and push.

---

## Self-Review

1. **Spec coverage.** "The Mac always draws as Dense": Tasks 1 and 2. "The page and its entry are removed": Task 3. "The phone is unchanged": Global Constraints; the `#else` branches keep `ComposerPickerRow`, and the iOS build in Task 5 checks them. Approach A's removals (`ViewSettings.density`, `Density`, `setDensity`, the `density` parameter, every branch in `WorkspaceUI`): Tasks 1 to 4. The column stays in three stores, no migration edited: Global Constraints, Task 4's "Not modified". Lenient decode, encoder writes no key, `small`/`tiny` as shown, implied density gone: Task 4 Steps 1 and 5. `ViewSettingsStore`, `Router`, `RemoteApply`, the mirror's writes: Task 4 Step 6. `SyncColumns` and the trigger's list kept equal, with the comment: Task 4 Interfaces. Hub and fixtures untouched, `ArchiveCodec` kept: Global Constraints (the one `Hub/` edit is two sentences of `API.md`, which would otherwise say a current reader takes `tiny` as dense). Tests removed or rewritten; `ThreadListView.tiny` stays: Tasks 1 to 4. AGENTS.md, `docs/schema.md`, `docs/milestones.md`, the decision: Task 5. "Left to the builder" (helper or deletion): deletion, with `#if os(macOS)` in the two composer views and `tiny(_:)` a function of the place.
2. **Step scan.** Every test step names the test and its assertions; every code step names the signature or the lines that go. No body is written out.
3. **Type consistency.** `ThreadListView.tiny(_:)` (Task 1) is what Task 1's snapshot test and Task 3's `QuietRowsTests` call. `setViewSettings(arrangement:quietThreads:showArchived:)` is the same on `WorkspaceDatabase` and `MirrorStore`, and is what `Router` and `MirrorTransport` call. Task 3 leaves `WorkspaceUI` and its tests free of `density`, so Task 4's removal does not reach them.
4. **Review Focus.** Each of the five lines has its test in Task 2 or Task 4.
5. **Proportion.** The plan is longer than the 55-line spec because roughly forty existing tests name density and each needs a ruling (delete, rename, or new assertion); it contains no function bodies.
