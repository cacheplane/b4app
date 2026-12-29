# New-Thread Horizon Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A pale grey curve of light under the empty new-thread field on the Mac and at the iPad's full width, which sinks away at the first character.

**Architecture:** One pure rule places it, from the screen's height and where the field's words end. One view draws it behind `NewThreadView`'s content, over its background.

**Tech Stack:** Swift 6, SwiftUI, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-28-new-thread-horizon-design.md` (approved).

## Global Constraints

- Branch `blove/new-thread-horizon` from a freshly fetched `origin/main`. One commit a task, files staged by name, trailer `Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>`. `swift format lint --strict --recursive Sources Tests Apps Package.swift` is clean before each.
- The owner, 2026-12-28: "build after plans are reviewed, pr, merge on green". Nothing is built before the owner's review of this plan. Then one pull request, merged once its own checks pass. The pictures go to the owner when it opens; merging does not wait for a reply to them, which replaces "the owner sees it before it merges" in the design.
- Colours only as `LLA` tokens. `WorkspaceUI` talks only to `WorkspaceClient`. No prompt, command or plan text in a log.
- Tests: `./Scripts/test-swift.sh --filter '<Suites>'`, one heavy run at a time on this Mac. Never the owner's app or data directory.
- Neutral only: token `horizon`, `96969C` in light, `E2E2E6` in dark. No blue, stars, picture or setting.
- Top at 75% of the height, never under 24 pt below the words. Not drawn at a compact width, with less than 40 pt left under its top, with Increase Contrast, or with Reduce Transparency.
- Leaves at the first character: down 26 pt and faded over 1.1 s; Reduce Motion, faded over 0.2 s where it stands. Back the same way when the field is emptied. No entrance when the screen opens.
- Behind everything, no clicks, not spoken, nothing loops.

## Review Focus

1. A failed start or a reason line under the choices: the curve moves down or goes; it never runs through words. Task 1.
2. Coming back to a draft with text: no flash of the curve. Task 2.
3. The smallest window, with both sides open: the field and headline are where they were. Task 2.
4. The folder palette or the `/` list open over it: still readable. Task 2.
5. An iPad's keyboard coming up: the curve goes rather than sitting on the keyboard. Task 1.

---

### Task 1: Where it goes

**Files:** Create `Sources/WorkspaceUI/NewThread/NewThreadHorizon.swift`, `Tests/WorkspaceUITests/NewThreadHorizonTests.swift`.

**Produces:**

```swift
struct HorizonPlace: Equatable {
  /// The curve's top, from the screen's; nil where it is not drawn.
  static func top(height: CGFloat, contentBottom: CGFloat?, compact: Bool, contrast: Bool,
    reduceTransparency: Bool) -> CGFloat?
}
struct NewThreadHorizon: View { let top: CGFloat?; let isShown: Bool }
```

- [ ] **Step 1: Failing tests.**

```swift
@Test func itSitsLowAndClearOfTheWords() {
  #expect(top(height: 900, contentBottom: 520) == 675)
  #expect(top(height: 700, contentBottom: 520) == 544)
}
@Test func itGoesWhereThereIsNoRoom() {
  #expect(top(height: 604, contentBottom: 540) == 564)
  #expect(top(height: 603, contentBottom: 540) == nil)
  #expect(top(height: 900, contentBottom: nil) == nil)
}
```

And nil for each of compact, contrast and reduced transparency alone.

- [ ] **Step 2: Run** `./Scripts/test-swift.sh --filter NewThreadHorizonTests`. Expected: does not compile.
- [ ] **Step 3: Implement the rule, the token and the view.** An ellipse 2.1 times as wide as the column and 2.7 times as wide as tall; a 1.5 pt line at 0.75, a glow above it at 0.24 (22 pt) and 0.17 (110 pt), a shade under it from 0.2 to nothing; all masked to nothing at the column's two edges. In light, the line and the shade only.
- [ ] **Step 4: Run** again. Expected: PASS. **Commit** "Draw a horizon for an empty new thread".

### Task 2: On the screen

**Files:** Modify `NewThreadView.swift`. Test `NewThreadHorizonTests.swift`, `DetailMinimumSizeTests.swift`, `SnapshotTests.swift`.

- [ ] **Step 1: Failing tests** on a hosted window. `theFieldStaysWhereItWas`: the frames of `new-thread`, the field and the choices are equal with the horizon and with Reduce Transparency on, at 740 by 600 and 1400 by 900. `aDraftWithTextHasNone`: `isShown` is false on the first drawing.
- [ ] **Step 2: Run** `--filter 'NewThreadHorizonTests|DetailMinimumSizeTests'`. Expected: FAIL.
- [ ] **Step 3: Implement.** The field's column reports its bottom in the view's own coordinates; the horizon goes in the `.background` with `LLA.Color.bg`, inside the palette's blur. `isShown` is `draft.text.isEmpty`. The animation follows that value alone, so placing it, resizing the window and opening the screen animate nothing.
- [ ] **Step 4: Run** again with `ComposerRowPlacementTests|NewThreadDraftTests`. Expected: PASS.
- [ ] **Step 5: Pictures,** light and dark: 740 by 600, 1400 by 900, a failed start, the folder palette, the `/` list, an iPad with and without its keyboard, and the iPhone, unchanged. **Judge light mode:** if it still reads as a hill rather than light, return nil in light, as the approved design says, and tell the owner.
- [ ] **Step 6: Check it rests.** In a local build the app's processor use on the idle screen is as on `main`.
- [ ] **Step 7: Commit** "Put the horizon under the empty field".

### Task 3: Record and pull request

- [ ] **Step 1:** Decision file amending D-036 for this screen only, verification file, one line in `AGENTS.md`.
- [ ] **Step 2: Run** `./Scripts/test-swift.sh`, both app builds, `./Scripts/test-ios-layout.sh` unedited, `Scripts/docs-index.sh --check`.
- [ ] **Step 3:** Review, fix, open the pull request, send the pictures, merge on green.
