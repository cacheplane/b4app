# Project Capsules Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** On the Mac's new-thread page, a glass capsule for each project with work in it rests on the horizon and opens to its agents.

**Architecture:** `ProjectCapsules` says which capsules there are, in what order and with what words, from the states the list uses. `CapsuleShelf` holds what is open, held and just finished. `ProjectCapsulesView` draws them over the horizon. An open capsule's steps are the popover's own read (`beginPeek`).

**Tech Stack:** Swift 6, SwiftUI, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-29-new-thread-page-design.md` (approved), "Capsules (the Mac)" and "When things differ". Mockup beside it.

## Global Constraints

- Starts once the page's pull request (`2026-12-29-new-thread-page.md`) is on `main`. Branch `blove/project-capsules` from it. One pull request. **The owner sees it running before it merges.**
- Tests first, commits, lint, colours, glyphs, logs and the owner's data: as in the page's plan.
- The Mac and an iPad at full width. None at a compact width, and nothing of it is built there.
- No total. "+3" is only for the projects that do not fit.
- Never a command or a path. Nothing is approved here.
- The rings are the only thing that moves at rest. They stand still under Reduce Motion and while the window or app is not in front, and cost no redraw of the page.

## Review Focus

1. A state changes as the owner reaches for a capsule: nothing changes place under the pointer. Task 2.
2. A project's last agent finishes while its capsule is open: the box closes by itself and the finish is still said. Task 2.
3. Twenty agents in one project: only the rows on screen are read, and every read ends when it closes. Task 4.
4. A project name of 60 letters, and a window at its smallest with both sides open: nothing runs off the page. Tasks 1, 3.
5. Signing out with a capsule open: no read is left counted, and nothing of that account stays. Task 4.

---

### Task 1: Which capsules, in what words

**Files:** Create `Sources/WorkspaceUI/NewThread/ProjectCapsules.swift`, `Tests/WorkspaceUITests/ProjectCapsulesTests.swift`.

**Produces:**

```swift
struct ProjectCapsule: Equatable, Identifiable {
  struct Agent: Equatable, Identifiable { var id: String; var title: String; var state: ThreadState; var progress: PlanProgress? }
  var id: String; var title: String; var agents: [Agent]
  var needs: ThreadState?          // the most pressing state that needs the owner
  var progress: Double?            // done over total, summed over the agents with a plan; nil with none
  var label: String                // "hub", "b4app 2"
  var spoken: String               // "hub, 2 agents, one needs you"
}
enum ProjectCapsules {
  static func of(_ threads: [ConversationThread], environments: [WorkEnvironment], dismissed: Set<String>,
    isOffline: (ConversationThread) -> Bool) -> [ProjectCapsule]
  /// How many capsules stand in `room` before the "+n" one; all of them when they fit.
  static func fitting(_ widths: [CGFloat], more: CGFloat, gap: CGFloat, room: CGFloat) -> Int
  static func doing(_ agent: ProjectCapsule.Agent, kind: RuntimeRequestKind?, step: String?) -> String
}
```

- In: working, or a card (`SidebarLayout.isCard`, no held card). Grouped by `ListLayout.groups`. Projects that need the owner first, then by name; "No folder" last among each. Agents in `Attention.ordered`.
- `doing`: "Wants to run a command" (`WaitingThreads.wants`, capitalised), "Failed", the step's words, or "Working". Untitled threads are "Untitled".
- A name longer than 24 characters is cut in the middle in the capsule, and whole when spoken.

- [ ] **Step 1: Failing tests.** `oneForEachProjectWithWork`, `aQuietOrFinishedThreadHasNone`, `whoNeedsTheOwnerComesFirst`, `noFolderIsLastAmongItsKind`, `aHiddenCardDoesNotNeedTheOwner` (still there while another agent works), `aReadFailureHasNone`, `theCountIsForTwoOrMore`, `progressIsOfThePlansThereAre` (3 of 4 and 1 of 4: 0.5; with one that has no plan: still 0.5; none: nil), `asManyAsFitAndThenTheRest` (widths 90, 110, 100, gap 8, more 44: room 316 → 3, 315 → 2, 150 → 1, 100 → 0), `whatEachIsDoing`, `itNeverSaysACommand`.
- [ ] **Step 2:** `./Scripts/test-swift.sh --filter 'ProjectCapsulesTests'`. Expected: does not compile.
- [ ] **Step 3:** Implement. `WorkNow.of` and this share the one rule for what counts as working.
- [ ] **Step 4:** Same, with `NewThreadGreetingTests`. Expected: pass.
- [ ] **Step 5:** Commit "Say which projects have work, for the new-thread page".

### Task 2: What is open, held and finished

**Files:** Create `Sources/WorkspaceUI/NewThread/CapsuleShelf.swift`, `Tests/WorkspaceUITests/CapsuleShelfTests.swift`.

**Produces:**

```swift
struct CapsuleShelf: Equatable {
  static let more = "more"         // the "+n" capsule's id
  static let noteLasts: Duration = .milliseconds(2500)
  private(set) var capsules: [ProjectCapsule]; private(set) var open: String?; private(set) var notes: [String: String]
  mutating func update(_ now: [ProjectCapsule], finished: Set<String>)   // ids of threads whose turn completed
  mutating func hover(_ isOver: Bool); mutating func press(_ id: String); mutating func close(); mutating func endNote(_ id: String)
}
```

- While one is open or under the pointer: those there keep their places, new ones come last, and the order is put right afterwards. What a capsule says is always up to date.
- An agent that was working and is in `finished`: its capsule's note is "Fix the login bug finished", two or more at once "2 finished"; one more while a note shows adds to it. A capsule whose last agent finished stays for its note, then goes. An agent that was stopped, failed, archived or deleted leaves no note.
- The first update after the page opens makes no notes. An open project with no agents left closes. "+n" closes when the rest fit.
- A title in a note is cut to 32 characters.

- [ ] **Step 1: Failing tests.** `nothingMovesUnderThePointer`, `norWhileOneIsOpen`, `theOrderIsPutRightAfter`, `aFinishIsSaid`, `twoAtOnceAreCounted`, `theLastAgentsCapsuleStaysForItsNote`, `openingThePageSaysNothing`, `aStopOrAFailureIsNoFinish`, `anEmptiedProjectCloses`, `pressingAgainCloses`, `pressingAnotherOpensThat`.
- [ ] **Step 2:** `--filter 'CapsuleShelfTests'`. Expected: does not compile.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Same command. Expected: pass.
- [ ] **Step 5:** Commit "Hold the capsules still under the pointer, and say what finished".

### Task 3: At rest on the horizon

**Files:** Create `Sources/WorkspaceUI/NewThread/ProjectCapsulesView.swift`, `Sources/WorkspaceUI/Theme/ProgressRing.swift`. Modify `NewThreadHorizon.swift` (`HorizonPlace.capsules(height:contentBottom:) -> CGFloat?`, the curve's top by room alone), `NewThreadView.swift`, `LLA` tokens for the glass and its solid fill. Test `Tests/WorkspaceUITests/ProjectCapsulesViewTests.swift`, `NewThreadHorizonTests.swift`.

**Consumes:** Tasks 1 and 2; `NewThreadStage.isStarted`. **Produces:** `ProgressRing(progress: Double?, isTurning: Bool)`; identifiers `project-capsule-<id>`, `project-capsule-more`.

- About 30 pt high, centred across the page and on the curve's top, 8 pt apart, in room that is the page less 24 pt each side. The ring, or `ThreadMark` when it needs the owner, then `label`.
- There with Increase Contrast and Reduce Transparency too, in the solid fill. None where `HorizonPlace.capsules` is nil.
- The ring turns once in 6 s by a repeating animation, as `ThreadMark`'s arc does, not by a timeline. `isTurning` is false under Reduce Motion or while the window (Mac) or scene (iPad) is not active.
- As the page starts they fade in 0.2 s, take no presses and are not spoken; back at rest they fade in.

- [ ] **Step 1: Failing tests.** `theyRestOnTheCurve` (their middle is `top`), `theyAreThereWithNoLight` (contrast; transparency), `noneWhereThereIsNoRoom`, `theyLeaveAsThePageStarts`, `eachIsAButtonThatSaysItsProject`, `atTheSmallestTheyStayOnThePage` (480 pt wide, seven projects, one name of 60 letters), `theRingsStopWhenTheWindowIsNotInFront`.
- [ ] **Step 2:** `--filter 'ProjectCapsulesViewTests|NewThreadHorizonTests'`. Expected: the new ones fail.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Same command. Expected: pass.
- [ ] **Step 5:** Commit "Rest a capsule for each project on the new-thread horizon".

### Task 4: Open

**Files:** Modify `ProjectCapsulesView.swift`, `NewThreadView.swift`; create `Sources/WorkspaceUI/NewThread/CapsuleBox.swift`. Test `ProjectCapsulesViewTests.swift`, `ProjectCapsulesTests.swift`.

**Produces:**

```swift
enum CapsuleBox {
  /// Down from the capsule's top; moved up as far as `contentBottom` + 16 where it would not fit; then its rows scroll.
  static func frame(content: CGFloat, top: CGFloat, page: CGSize, contentBottom: CGFloat) -> CGRect
}
```

- About 350 pt wide. The project's name on top, then a row an agent (`capsule-agent-<thread id>`): its ring or mark, its title, what it is doing. "+n" says "3 more projects" with each project's rows under its name.
- The others fade as it grows out of its own capsule, 0.35 s; Reduce Motion, a fade.
- A row on screen peeks its working thread: `beginPeek` as it appears, `endPeek` as it goes, only of the same `accountGeneration` (as `SidebarPreview` does). The step is `DenseTranscript.doing`. Until it is read: "Working".
- A row opens its thread by `model.openFromSidebar`; the draft is untouched.
- A press outside the box closes it and does nothing else, but one in the field closes it and starts writing. Esc closes it before it does anything else. Spoken as expanded or collapsed.

- [ ] **Step 1: Failing tests.** `itOpensDownAndMovesUpWhereItMust` (page 800, top 600, content 150 → y 585; 300 → y 484; contentBottom 520 and content 400 → y 536, 248 high), `pressingItListsItsAgents`, `aRowOpensItsThreadAndKeepsTheDraft`, `aPressOutsideClosesItAndDoesNotStart`, `aPressInTheFieldClosesAndStarts`, `escClosesItFirst`, `onlyTheRowsOnScreenAreRead` (20 agents), `closingEndsEveryRead`, `signingOutLeavesNoneCounted`, `theRestAreUnderTheirProjects`.
- [ ] **Step 2:** `--filter 'ProjectCapsulesViewTests|ProjectCapsulesTests'`. Expected: the new ones fail.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Same, with `SidebarBriefTests|SidebarPopoverTests|NewThreadStageTests`. Expected: pass.
- [ ] **Step 5:** Look at it on the Mac and iPad, both appearances, with one, three and seven agents, tuned to the mockup. Commit "Open a project's capsule to its agents".

### Task 5: Records and the pull request

- [ ] **Step 1:** The decision (amends D-412: something moves at rest), the verification record with the page's processor time at rest with three rings against none, `docs/milestones.md`, `AGENTS.md` (which says `SidebarPeek.show` is the Mac's only caller of `beginPeek`: now also a capsule's rows).
- [ ] **Step 2:** The full suite in its three parts, both app builds, lint, `Scripts/docs-index.sh --check`. Expected: all pass.
- [ ] **Step 3:** One fresh reviewer over the branch, with Review Focus. Important findings fixed, a failing test first.
- [ ] **Step 4:** Pictures and a recording. Open the pull request, send them to the owner, and ask before merging.
