# iPhone Glass Composer and Thread Tabs Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On the iPhone, replace the thread composer with an iOS 26 Liquid Glass cluster, add a quiet glass strip of thread tabs under it, and let a horizontal swipe page between tabs.

**Architecture:** A pure `ThreadTabs` value type owns tab membership and order (opened vs popped in, leaving, closing, the last current tab) and is persisted in `LocalPreferences`. `WorkspaceModel` keeps one live thread as today and adds a small cache of read-only neighbour `ThreadDetail`s read through the same `ThreadRead` request (a local mirror read on the phone). The iPhone thread view becomes a paging container: the front page is today's live transcript, its neighbours draw read-only transcripts, and landing on a page opens that thread.

**Tech Stack:** Swift 6, SwiftUI (iOS 26: `glassEffect`, `GlassEffectContainer`, `glassEffectID`, `.buttonStyle(.glass)`, `safeAreaBar`), UIKit only for the back-gesture gate, Swift Testing, XCUITest (`Tests/iOSLayout`).

**Spec:** `docs/superpowers/specs/2026-12-12-iphone-glass-composer-and-tabs-design.md`

## Global Constraints

- iPhone compact width only: gate every new view on `#if os(iOS)` and `horizontalSizeClass == .compact`; the Mac and regular width are unchanged.
- `WorkspaceUI` never imports `WorkspaceMirror`, `WorkspaceSync`, or `WorkspaceStorage`; neighbour reads go through `client.request(ThreadRead.self, …)`.
- Tabs are never synced: stored only in `LocalPreferences` under the key `"threadTabs"`, cleared when the account ends.
- No change to the hub, relay (`watchMax = 4`), or `MirrorRelay.watchOnly`: only the front thread streams.
- No noise in the strip: no counts, badges, close buttons, or colour beyond `ThreadMark`; no animation except the glass morph and the page slide (cross-fade under Reduce Motion).
- A tab never disappears while it is the current tab, except when its thread is deleted.
- Content that scrolls sideways (code blocks, tables) keeps its own horizontal swipe.
- New decision file amends D-036 (glass on the iPhone) — number from `Scripts/docs-index.sh --next` when the PR opens; never edit D-036 itself.
- `swift format lint --strict --recursive Sources Tests Apps Package.swift` passes before every commit.

## Review Focus

1. **A popped-in tab becomes current, then is answered (on the Mac) while it is still current** → it must stay until the owner moves away, then leave. Pinned in Task 1 `poppedInAnsweredWhileCurrentStaysUntilLeft`.
2. **The current thread is deleted on another device** → land on the right neighbour, else the left, else the list; never a blank page. Pinned in Task 2 `deletingCurrentThreadLandsOnNeighbour`.
3. **Sign out / account switch with tabs open** → the next account starts with no tabs, and the old account's ids never surface. Pinned in Task 2 `accountEndClearsTabs`.
4. **A stored tab list naming threads that no longer exist (or are archived and not current)** → dropped on load, no crash, no empty page in the pager. Pinned in Task 1 `prunesMissingAndArchived`.
5. **A dozen threads need the owner at launch after a night offline** → all pop in right of the last current tab in a stable order (the list's `Attention.ordered`), and swiping visits them in strip order. Pinned in Task 1 `manyPopInsKeepListOrder`.

---

### Task 1: `ThreadTabs`, the tab state machine

**Files:**
- Create: `Sources/WorkspaceUI/Tabs/ThreadTabs.swift`
- Test: `Tests/WorkspaceUITests/ThreadTabsTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct ThreadTabs: Codable, Equatable {
    static let key = "threadTabs"
    enum Origin: String, Codable { case opened, poppedIn }
    struct Tab: Codable, Equatable { var id: String; var origin: Origin }
    private(set) var tabs: [Tab]
    /// The tab on screen, or the last one on screen while the list or new-thread composer shows.
    private(set) var current: String?
    /// Whether `current` is on screen (false on the list / new-thread composer).
    private(set) var onScreen: Bool
    var ids: [String] { get }
    /// The tabs other than the current one, in order, and where the current one sits among them
    /// (the strip's gap index; nil when no current tab is on screen).
    var others: (tabs: [Tab], gap: Int?) { get }
    func neighbour(of id: String, _ side: Side) -> String?   // enum Side { case left, right }
    func isFirst(_ id: String) -> Bool

    mutating func open(_ id: String)                // explicit open: list, search, notification, widget, new thread
    mutating func land(on id: String)               // swipe or strip tap: no change of origin
    mutating func leaveToList()                     // onScreen = false; current kept as anchor
    /// Pop-in set from state; also drops pop-ins that no longer need the owner (unless current & on screen),
    /// archived tabs (unless current & on screen), and ids not in `existing`.
    mutating func sync(needingYou: [String], existing: Set<String>, archived: Set<String>)
    /// Closes `id`; returns the id to land on when it was current and on screen (right, else left, else nil = list).
    mutating func close(_ id: String) -> String?
    /// Keeps only `id` and makes it current.
    mutating func closeOthers(keeping id: String)
    static func load(from: any LocalPreferences) -> Self
    func save(to: any LocalPreferences)
  }
  ```

- [ ] **Step 1: Write the failing tests** (Swift Testing, `@Suite struct ThreadTabsTests`):
  - `openInsertsRightOfCurrent`: open a, b, then land on a, open c → `ids == ["a","c","b"]`, `current == "c"`.
  - `openExistingTabMovesNothing`: open a, b, open a again → `ids == ["a","b"]`, `current == "a"`.
  - `openPromotesPopIn`: sync(needingYou: ["p"]) then `open("p")` → origin `.opened`; a later sync without "p" keeps it.
  - `landDoesNotPromote`: pop-in "p", `land(on: "p")`, sync(needingYou: []) → "p" still present (current, on screen); `land(on: "a")`, sync again → "p" gone.
  - `poppedInAnsweredWhileCurrentStaysUntilLeft`: as above but leaving via `leaveToList()` also removes it on the next sync.
  - `manyPopInsKeepListOrder`: current "a" of ["a","z"]; sync(needingYou: ["p1","p2","p3"]) → `ids == ["a","p1","p2","p3","z"]`.
  - `noCurrentAppendsPopIns`: empty tabs; sync(needingYou: ["p"]) → `ids == ["p"]`, `current == nil`.
  - `prunesMissingAndArchived`: tabs a,b,c with current b on screen; sync(existing: ["b","c"], archived: ["b","c"]) → `ids == ["b"]` (b kept: current on screen; c archived; a missing).
  - `othersAndGap`: tabs a,b,c,d current c on screen → `others.tabs.map(\.id) == ["a","b","d"]`, `gap == 2`; after `leaveToList()` → 4 tabs, `gap == nil`.
  - `closeCurrentLandsRightElseLeftElseList`: a,b,c current b → `close("b") == "c"`; current c → `close("c") == "a"`; current a → `close("a") == nil`.
  - `closeOthersKeepsPressed`: a,b,c current a → `closeOthers(keeping: "c")` → `ids == ["c"]`, `current == "c"`.
  - `neighboursAndFirst`: a,b,c → `neighbour(of:"b",.left) == "a"`, `neighbour(of:"c",.right) == nil`, `isFirst("a")`.
  - `roundTripsThroughPreferences`: save to `InMemoryPreferences`, load → equal; garbage data under the key → empty tabs.

- [ ] **Step 2: Run to verify they fail**
  Run: `swift test --filter ThreadTabsTests` — Expected: compile failure, `ThreadTabs` not found.

- [ ] **Step 3: Implement `ThreadTabs`** in `Sources/WorkspaceUI/Tabs/ThreadTabs.swift`, following `NewThreadMemory`'s load/save pattern (JSON under `key`, unreadable → empty). `sync` inserts new pop-ins as one block right of `current` (end when nil) in the order given (callers pass `Attention.ordered` order).

- [ ] **Step 4: Run to verify they pass** — `swift test --filter ThreadTabsTests`, Expected: all pass.

- [ ] **Step 5: Commit** — `git add Sources/WorkspaceUI/Tabs Tests/WorkspaceUITests/ThreadTabsTests.swift && git commit -m "feat(ui): ThreadTabs, the iPhone's open threads"`

---

### Task 2: The model keeps the tabs

**Files:**
- Create: `Sources/WorkspaceUI/WorkspaceModel+Tabs.swift`
- Modify: `Sources/WorkspaceUI/WorkspaceModel.swift` (`openThread(id:)` at ~1095, the account-end reset at ~2160, the `threads` `didSet` at ~110, delete/drop-selection paths `dropSelection(of:)`)
- Modify: `Sources/WorkspaceUI/ThreadsView.swift` (overflow menu: "Close tab", iPhone only)
- Test: `Tests/WorkspaceUITests/ThreadTabsModelTests.swift` (uses `ScriptedTransport` from `AttentionModelTests.swift`)

**Interfaces:**
- Consumes: `ThreadTabs` (Task 1).
- Produces (on `WorkspaceModel`, `@MainActor`):
  ```swift
  public internal(set) var tabs: ThreadTabs           // observed; persisted on every change
  var tabsEnabled: Bool                               // set by the iPhone root view (compact); false elsewhere: all tab work no-ops
  enum OpenSource { case explicit, tab }
  public func openThread(id: String, from source: OpenSource = .explicit) async
  func closeTab(_ id: String) async                   // lands on the returned neighbour via openThread(from: .tab), or goes to the list (sidebarRequest += 1)
  func closeOtherTabs(keeping id: String) async
  ```
  `openThread(id:)` keeps its signature (default `.explicit`) so existing callers are unchanged.

- [ ] **Step 1: Write the failing tests** (`ThreadTabsModelTests`, model built as other model tests with `ScriptedTransport` and `InMemoryPreferences`, `tabsEnabled = true`):
  - `openingAddsTab`: open t1 then t2 → `tabs.ids == ["t1","t2"]`.
  - `tabOpenDoesNotPromote`: thread p needs the owner (activity.pendingApprovals = 1) → in tabs as `.poppedIn`; `openThread(id: "p", from: .tab)` keeps `.poppedIn`.
  - `popInFollowsThreads`: scripted threads change so p's `pendingApprovals` goes 0 → after landing elsewhere, p leaves `tabs`.
  - `deletingCurrentThreadLandsOnNeighbour`: tabs t1,t2,t3 current t2; t2 deleted (scripted delete event) → `selectedThreadId == "t3"`, `tabs.ids == ["t1","t3"]`; delete t3 → t1; delete t1 → `selectedThreadId == nil`, `sidebarRequest` incremented.
  - `archivingCurrentKeepsItUntilLeft`: archive t2 while current → still in tabs; open t1 → t2 gone.
  - `accountEndClearsTabs`: tabs present, account ends → `tabs.ids.isEmpty` and preference key `"threadTabs"` removed.
  - `tabsPersist`: open t1, t2 → a new model on the same preferences starts with `tabs.ids == ["t1","t2"]` (pruned against the first threads snapshot).
  - `startedThreadBecomesOpenedTab`: from the list with last current t1, start a new thread (scripted `thread.start` result t9) → `tabs.ids == ["t1","t9"]`, t9 `.opened`.
  - `leavingToListKeepsAnchor`: tabs t1,t2 current t2; `threadLeftScreen()` → `tabs.onScreen == false`, `tabs.current == "t2"`; opening t3 from the list inserts right of t2.
  - `disabledDoesNothing`: `tabsEnabled = false` → opening threads leaves `tabs.ids` empty.

- [ ] **Step 2: Run to verify they fail** — `swift test --filter ThreadTabsModelTests`, Expected: compile failure.

- [ ] **Step 3: Implement** in `WorkspaceModel+Tabs.swift`: a `syncTabs()` called from the `threads` `didSet` that passes `Attention.ordered(threads).filter { [.approve, .reply].contains(Attention.state(of: $0)) && !$0.archived }.map(\.id)`, existing ids, and archived ids; `openThread` calls `tabs.open` or `tabs.land` before loading; leaving to the list (`compactColumn` → sidebar, reported by the root view through a new `func threadLeftScreen()`) calls `tabs.leaveToList()`; the delete path uses `tabs.close` and its landing id; account end resets and removes the key. Add "Close tab" (`systemImage: "xmark.square"`, identifier `close-tab`) to `threadActions` under `#if os(iOS)` when `model.tabsEnabled`.

- [ ] **Step 4: Run to verify they pass** — `swift test --filter ThreadTabsModelTests` and `swift test --filter WorkspaceUITests` (no regressions), Expected: pass.

- [ ] **Step 5: Commit** — `git commit -m "feat(ui): the model keeps the iPhone's tabs"`

---

### Task 3: Neighbour transcripts

**Files:**
- Create: `Sources/WorkspaceUI/Tabs/NeighbourDetails.swift`
- Modify: `Sources/WorkspaceUI/WorkspaceModel+Tabs.swift`, `Sources/WorkspaceUI/WorkspaceModel.swift` (the change handler at ~863 / ~1736 that reloads the open detail also refreshes neighbours)
- Test: `Tests/WorkspaceUITests/NeighbourDetailsTests.swift`

**Interfaces:**
- Consumes: `tabs.neighbour(of:_:)` (Task 1), `tabs` (Task 2).
- Produces:
  ```swift
  public internal(set) var neighbourDetails: [String: ThreadDetail]   // at most the two neighbours of the current tab
  func refreshNeighbours() async     // reads ThreadRead for left/right of current; drops all others
  ```
  Neighbour details use `projectRequests` like `loadDetail` but never touch `detail`, `composerText`, drafts, read marks, `activeTurns`, or streams.

- [ ] **Step 1: Write the failing tests:**
  - `loadsBothNeighbours`: tabs t1,t2,t3 current t2 → after `refreshNeighbours()`, `neighbourDetails.keys == ["t1","t3"]` and the scripted transport saw two `thread.read` calls and no `draft.read` or read-mark calls.
  - `dropsNonNeighbours`: land on t3 → keys become `["t2"]`.
  - `refreshesOnChange`: scripted read for t3 gains an item; trigger the change path → `neighbourDetails["t3"]?.items.count` grows.
  - `failedReadLeavesNoEntry`: a read throwing `notFound` → no entry, no `lastError`.

- [ ] **Step 2: Run to verify they fail** — `swift test --filter NeighbourDetailsTests`.

- [ ] **Step 3: Implement** `refreshNeighbours()`; call it after `openThread` finishes and from the change handler; guard with `accountGeneration` like `loadDetail`.

- [ ] **Step 4: Run to verify they pass** — `swift test --filter NeighbourDetailsTests`.

- [ ] **Step 5: Commit** — `git commit -m "feat(ui): read-only neighbour transcripts for the iPhone's tabs"`

---

### Task 4: The glass composer cluster (and the D-036 amendment)

**Files:**
- Create: `Sources/WorkspaceUI/Tabs/GlassComposer.swift` (iOS only)
- Modify: `Sources/WorkspaceUI/ComposerView.swift` (iPhone compact draws `GlassComposer` in place of `ComposerField` + `ComposerPickerRow`), `Sources/WorkspaceUI/NewThread/NewThreadView.swift` (same for the first message)
- Modify: `Sources/WorkspaceUI/NewThread/ComposerPickerRow.swift` (expose the three menus as `ComposerPickerMenu` content usable inside a `Menu`)
- Create: `docs/decisions/D-NNN-the-iphone-composer-and-tabs-use-liquid-glass.md` (amends D-036; number from `Scripts/docs-index.sh --next`)
- Test: `Tests/iOSLayout/UITests/GlassComposerTests.swift`

**Interfaces:**
- Produces:
  ```swift
  struct GlassComposer<Trailing: View, Menu: View>: View {
    init(text: Binding<String>, placeholder: String, focused: FocusState<Bool>.Binding,
         onSlashKey: ((SlashKey) -> Bool)?, onReturn: @escaping () -> Void,
         onSwipe: @escaping (ThreadTabs.Side) -> Void,          // Task 6 wires it; no-op until then
         @ViewBuilder menu: () -> Menu, @ViewBuilder trailing: () -> Trailing)
  }
  ```
  Layout: `GlassEffectContainer(spacing: LLA.Space.s)` { HStack(alignment: .bottom) { ＋ `Menu` (`Label("Options", systemImage: "plus")`, 44 pt, `.buttonStyle(.glass)`, identifier `composer-plus`), capsule (`.glassEffect(.regular.interactive(), in: .rect(cornerRadius: 22))`, holding today's iOS `TextField` editor and `trailing`) } }. Reuse `ComposerField`'s editor behaviour (1…3 lines, `onSubmit`, slash keys) by moving the iOS editor into a shared `ComposerEditor` view used by both.

- [ ] **Step 1: Write the failing UI test** (`GlassComposerTests`, following `BannerLayoutTests`' harness): on a thread, `app.buttons["composer-plus"]` exists and is hittable; `app.textViews["composer"]` (or `textFields`) exists; the picker row's place label is not on screen; tapping `composer-plus` shows the permission and runtime menu items. At the largest accessibility size, `composer-plus` and `send` stay hittable.

- [ ] **Step 2: Run to verify it fails** — `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/GlassComposerTests`, Expected: fails (no `composer-plus`).

- [ ] **Step 3: Implement** `GlassComposer` and switch `ComposerView`/`NewThreadView` to it on compact iPhone; keep `ComposerView.controls` and `ComposerCircleStyle` unchanged. Write the decision file: glass is allowed on the iPhone composer cluster, the tab strip, and menus growing from them; LLA otherwise unchanged; Reduce Transparency falls back to the system's opaque glass.

- [ ] **Step 4: Run to verify it passes** — the UI test above, plus `swift test --filter ComposerTurnNoteTests` and `xcodebuild build -project B4App.xcodeproj -scheme B4App-macOS -destination 'platform=macOS'` (the Mac still builds, unchanged), and `Scripts/docs-index.sh --check`.

- [ ] **Step 5: Commit** — `git commit -m "feat(ios): the composer is a Liquid Glass cluster (D-NNN)"`

---

### Task 5: The tab strip

**Files:**
- Create: `Sources/WorkspaceUI/Tabs/ThreadTabStrip.swift`
- Modify: `Sources/WorkspaceUI/ThreadsView.swift` (`bottom(_:)` puts the strip under `ComposerView` on compact iPhone), `Sources/WorkspaceUI/NewThread/NewThreadView.swift` (strip under the first-message composer, no gap)
- Test: `Tests/iOSLayout/UITests/TabStripTests.swift`

**Interfaces:**
- Consumes: `model.tabs.others`, `openThread(id:from: .tab)`, `closeTab`, `closeOtherTabs` (Task 2).
- Produces: `struct ThreadTabStrip: View { init(model: WorkspaceModel) }`. One glass track (`.glassEffect(.regular, in: .capsule)`), `ScrollView(.horizontal, showsIndicators: false)` of tabs: `ThreadMark(state:, animated: false, tiny: true)` + title (`LLAFont.small`, muted, one line, max 160 pt); a 1 pt × 14 pt hairline at `others.gap`; scrolls to keep the gap visible (`ScrollViewReader`). Each tab: tap → `openThread(id:from: .tab)`; `.contextMenu { Open; Close tab; Close other tabs }`. Identifier `tab-<threadId>`, strip `tab-strip`. Hidden when `others.tabs.isEmpty` or the keyboard is up (`focused`). Insertions animate with `.glassEffectID` in a namespace; none under Reduce Motion.

- [ ] **Step 1: Write the failing UI test:** open three threads from the list (harness fixtures); on the third: `tab-strip` exists, holds `tab-<first>` and `tab-<second>` but not `tab-<third>`; tap `tab-<first>` → navigation title is the first thread's; long-press `tab-<second>` → "Close tab" → `tab-<second>` gone; focusing the composer hides `tab-strip`.

- [ ] **Step 2: Run to verify it fails** — `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/TabStripTests`.

- [ ] **Step 3: Implement** `ThreadTabStrip` and place it.

- [ ] **Step 4: Run to verify it passes** — same command; plus `GlassComposerTests` and `BannerLayoutTests` still pass.

- [ ] **Step 5: Commit** — `git commit -m "feat(ios): a glass strip of open threads under the composer"`

---

### Task 6: The pager and the swipes

**Files:**
- Create: `Sources/WorkspaceUI/Tabs/ThreadPager.swift`, `Sources/WorkspaceUI/Tabs/BackGestureGate.swift` (iOS only, UIKit)
- Modify: `Sources/WorkspaceUI/ThreadsView.swift` (compact iPhone: `transcript(detail)` becomes `ThreadPager`), `Sources/WorkspaceUI/Tabs/GlassComposer.swift` (wire `onSwipe`)
- Test: `Tests/iOSLayout/UITests/TabSwipeTests.swift`

**Interfaces:**
- Consumes: `tabs.ids`, `tabs.current`, `tabs.isFirst`, `neighbourDetails` (Task 3), `openThread(id:from: .tab)`.
- Produces:
  - `struct ThreadPager: View { init(model: WorkspaceModel, live: ThreadDetail) }` — `ScrollView(.horizontal)` + `LazyHStack(spacing: 0)` + `.scrollTargetBehavior(.paging)` + `.scrollPosition(id:)` over `tabs.ids`, each page `.containerRelativeFrame(.horizontal)`. Page for `tabs.current` is today's live `TranscriptView`; a page in `neighbourDetails` is `TranscriptView(detail:, streams: MessageStreamStore(), pending: nil, pendingStatus: nil, sent: [])` with `.allowsHitTesting(false)` for links and `.disabled(true)` on actions; any other page shows the thread's title and `ThreadMark` centred. When the scroll position settles on a new id, call `openThread(id:from: .tab)`. Under Reduce Motion, replace paging with a cross-fade (`.scrollDisabled(true)` + a horizontal `DragGesture` that switches on release with `.transition(.opacity)`). If on-device testing shows the known iOS 26 `scrollPosition`+paging bugs, swap the container for a `UIPageViewController` bridge behind the same `ThreadPager` interface and record the choice in the decision file.
  - `struct BackGestureGate: UIViewControllerRepresentable { var allowsBack: Bool }` — finds the enclosing `UINavigationController` and sets a delegate on `interactivePopGestureRecognizer` and `interactiveContentPopGestureRecognizer` whose `gestureRecognizerShouldBegin` returns `allowsBack`. `ThreadPager` passes `allowsBack: tabs.isFirst(current)`; the pager's own scroll is disabled from paging left on the first tab so the system Back takes the swipe.
  - `GlassComposer.onSwipe`: a `.simultaneousGesture(DragGesture(minimumDistance: 24))` on the capsule that fires when horizontal travel > 60 pt and exceeds vertical travel ×2; `ThreadPager` maps `.left`/`.right` to scrolling to the neighbour.

- [ ] **Step 1: Write the failing UI test:** with tabs A, B, C (opened in that order) and C current: swipe left on the transcript → title stays C (no right neighbour); swipe right → title B; swipe right → A; swipe right on A → the thread list is shown (Back). From B, swipe left on `composer` → title C. A fixture message with a wide code block: swiping on the code block scrolls it and the title is unchanged.

- [ ] **Step 2: Run to verify it fails** — `./Scripts/test-ios-layout.sh -only-testing:WorkspaceLayoutTests/TabSwipeTests`.

- [ ] **Step 3: Implement** `ThreadPager`, `BackGestureGate`, and the capsule swipe.

- [ ] **Step 4: Run to verify it passes** — the full iOS layout suite `./Scripts/test-ios-layout.sh`, plus `swift test --filter WorkspaceUITests`, plus both `xcodebuild build` commands from AGENTS.md.

- [ ] **Step 5: Commit** — `git commit -m "feat(ios): swipe between tabs, Back only from the first"`

---

### Task 7: Records and on-device check

**Files:**
- Modify: `docs/milestones.md` (iPhone glass composer and tabs: implemented, fixture-tested)
- Create: `docs/verification/2026-12-NN-iphone-glass-composer-and-tabs.md` (gate record)

- [ ] **Step 1:** Build and launch `B4App-iOS` in the Simulator (attach the simulator first); check light and dark, the largest accessibility size, Reduce Transparency and Reduce Motion; screenshot the composer, the strip, mid-swipe, and the long-press menu.
- [ ] **Step 2:** Write the gate record with what was checked and the screenshots' findings; update `docs/milestones.md`.
- [ ] **Step 3:** Run `swift format lint --strict --recursive Sources Tests Apps Package.swift` and `Scripts/docs-index.sh --check` — Expected: no output, exit 0.
- [ ] **Step 4: Commit** — `git commit -m "docs: gate record for the iPhone glass composer and tabs"`
