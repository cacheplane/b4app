# iPhone glass composer and thread tabs: design

Date: 2026-12-12. Status: draft for the owner's approval. Mockups: the visual companion screens
`composer-directions.html` (C chosen), `tab-strip-v2.html`, and `swipe-approaches.html` under
`.superpowers/brainstorm/` (gitignored).

## Intent

The owner wants the iPhone app to feel native to iOS 26 and to use Liquid Glass wherever it fits,
starting with the thread composer. The empty space under the composer should be used to switch
between threads quickly, as browser tabs are switched, with a horizontal swipe as well as a tap.

## Goals

- The thread composer is an iOS 26 glass cluster (direction C): a glass ＋ button and a glass message
  capsule in one `GlassEffectContainer`, morphing together. Send (and Stop) sit inside the capsule.
- A quiet, horizontally scrolling glass strip of thread tabs sits under the composer.
- A broad horizontal swipe on the thread, and a swipe on the message capsule, switch to the
  neighbouring tab, with the neighbour's real transcript sliding in.

## Non-goals

- The Mac and regular width are unchanged; tabs and the glass cluster follow the existing
  `horizontalSizeClass` switch in `WorkspaceRootView` (compact only), so an iPhone Pro Max in
  landscape shows today's split view, as it does now. (Claude's call, by width rather than device,
  to match the root view.) The Mac's composer, picker row and LLA styling stay as they are.
- Tabs are not synced to the hub or the Mac.
- No change to the hub's relay limits (`watchMax = 4`) or protocol.
- Attachments are not added; ＋ holds today's pickers only.

## Anti-goals

- A noisy strip: no counts, badges, close buttons, colour beyond the existing state mark, or
  animation other than the glass morph and the page slide.
- A swipe that fights the system: Back, or a code block or table that scrolls sideways, must never
  be stolen by the tab swipe.
- A tab that vanishes while the owner is looking at it.

## Constraints

- D-036 (LLA visual system) forbids glass. This work needs a new decision that **amends D-036 for
  the iPhone**: system Liquid Glass (`glassEffect`, `GlassEffectContainer`) on the composer cluster,
  the tab strip, and the menus that grow out of them. LLA's ink, accent, fonts and rules otherwise
  stay.
- iOS 26 minimum (D-005): glass APIs need no availability shims.
- The model holds one live thread (`WorkspaceModel.detail`, `selectedThreadId`); read marks,
  streaming (`MessageStreamStore`), the draft and relay watching (`MirrorRelay.watchOnly`) all assume
  one. The phone holds every thread in its mirror, kept current by the hub's change feed.
- `WorkspaceUI` must not import `WorkspaceMirror`; anything the strip or pager needs comes through
  `WorkspaceClient` / the model, as today.

## Approaches considered (for the swipe)

1. **Light peek.** One live thread; the neighbour is a summary card while dragging, and the thread
   loads on landing. Smallest, but shows a load after every swipe.
2. **Live pager.** Every tab is a fully live thread. Richest, but the relay streams one thread at a
   time and the hub caps a phone at four watches; the model would hold many live threads, touching
   read marks, streaming and drafts throughout. Research found no evidence Apple's own swipes keep
   neighbours live (WebKit's swipe draws a cached snapshot until the real page draws).
3. **Pager with one live thread, neighbours from the mirror (chosen).** A paging view; the front
   page is live, the pages beside it render the real transcript read from the phone's mirror, so
   finished messages and state changes appear as they sync. Only streaming text is limited to the
   front page. Landing makes that page the live one in place, with no reload.

The owner leaned to 3 for performance and asked why 2 was called "native"; the research above
answered it: the native feel is the paging gesture, which 2 and 3 share.

## The design

### Composer (iPhone)

- One `GlassEffectContainer` holding: a 44 pt glass circle with ＋ (leading), and a glass capsule
  holding the draft (1 to 3 lines, then scrolls, as today) with the round control trailing inside it.
- Send is an ink circle inside the capsule (today's `ComposerCircleStyle`); Stop beside Send and the
  slash "Choose" control keep today's rules (`ComposerView.controls`). The ink circle may become a
  tinted glass circle if that reads better on device; builder's call, checked in the Simulator.
- ＋ opens a glass menu that morphs out of it with what the picker row holds today: the thread's
  place (shown, fixed), permission, and runtime · model (`PickerMenus`). The picker row under the
  field is gone on the iPhone; the tab strip takes its place.
- Error notices, relay lines, the runtime-unavailable reason and the turn row stay as caption lines
  above the cluster, unchanged.
- The cluster sits in the existing `safeAreaBar` so the transcript scrolls under it.
- The new-thread composer on the iPhone uses the same cluster for consistency (＋ holds place,
  permission, runtime · model, all live for a draft).

### Tabs

- **What a tab is:** an open thread on this phone. Opening a thread (from the list, search, a
  notification, a widget) adds it as a tab immediately right of the current one, if not already
  there.
- **Threads that need the owner pop in:** the pop-in set is state, not events: every thread that is
  not archived and whose `Attention.state(of:)` is `approve` or `reply` is a tab while it is so,
  including at launch and after the mirror catches up. Nothing about "seen" state is persisted. New
  pop-ins are inserted right of the current tab, sliding in with the glass morph. The badge is
  unchanged. (Claude's call: state-based is simpler and never misses one after a night offline;
  the strip scrolls, so many at once stay quiet.)
- **Opened versus popped in:** a tab is *opened* when the owner opens its thread from the list,
  search, a notification or a widget. Landing on a popped-in tab by swiping or tapping the strip
  does not make it opened (the owner agreed: it stays until they deal with it and move on).
- **Leaving:** an opened tab stays until closed. A popped-in tab leaves once it no longer needs the
  owner and it is not the current tab; if it stops needing the owner while current, it leaves when
  the owner moves away.
- **Closing:** long-press a strip tab: a glass menu grows out of it with Open, Close tab, and Close
  other tabs (keeps only the pressed tab and switches to it). The current tab is closed from the
  thread's overflow menu (new item "Close tab"). Closing the current tab lands on the tab to its
  right, else its left, else the list. (Claude's calls.)
- **Archive and delete:** archiving a thread closes its tab when the owner is not on it, or when they
  leave it; it never vanishes from under them. A deleted thread's tab closes at once; if current, the
  owner lands as when closing it.
- **No thread on screen:** the tabs keep a "last current" tab apart from `selectedThreadId`. On the
  list or in the new-thread composer, insertions go right of it (or at the end if there is none). A
  new thread, once started, becomes an opened tab right of it. (Claude's call.)
- **Order:** fixed, the owner's; insertions go right of the current tab. Swiping and tapping use the
  same order.
- **Persistence:** the tab list (ids, and whether each popped in) is kept per account in
  `LocalPreferences`, never synced. Missing threads are dropped on load.

### The strip

- One glass track under the composer, scrolling horizontally, holding the **other** tabs only; the
  current tab is not shown. A thin hairline gap marks where the current tab sits: tabs before it on
  the left, after it on the right. The strip scrolls to keep the gap in view.
- Each tab is its thread's state mark (`ThreadMark`, small) and its title, one line, muted. No close
  buttons, no counts.
- Tap a tab to switch to it (the page slides as a swipe would).
- Shown under the new-thread composer too, with no gap (no current tab there).
- Hidden when there are no other tabs. Hidden while the keyboard is up (the composer is being
  written in), shown again when it goes down. (Proposal; the owner can override.)

### The swipe

- **Broad:** a horizontal swipe anywhere on the thread pages to the previous or next tab, the
  neighbour's transcript sliding in. **Also on the message capsule**, as Safari's bar does.
- **Back:** on the first tab, a swipe right is the system's Back to the list; on any other tab it
  pages to the previous tab. The left-edge Back gesture behaves the same way. (iOS 26 lets Back start
  anywhere on the screen, `interactiveContentPopGestureRecognizer`; it must be allowed only on the
  first tab.)
- Content that scrolls sideways (code blocks, tables) keeps its own swipe.
- Landing on a page makes it the selected thread (`openThread`), the relay watches it, and its
  composer label, title and draft follow.

### The pager (approach 3)

- A horizontal paging container of the tabs, in tab order. The front page is today's live
  transcript. Its immediate neighbours render a read-only transcript of their thread, built from a
  `ThreadDetail` read from the mirror through the client and refreshed when the mirror changes; no
  streaming, no read marks, no composer of their own.
- Pages further than one away are not built.
- A neighbour not yet read shows its title and state on a plain page until its detail arrives (a
  local read, so normally before the swipe finishes).

## Left to the builder

- The exact container (`ScrollView` + `.scrollTargetBehavior(.paging)` + `LazyHStack`, or a UIKit
  `UIPageViewController` / custom pager bridged in): known iOS 26 issues with `scrollPosition` and
  paging alignment were reported; pick what behaves on device, and record it.
- How the Back gesture is limited to the first tab (a delegate on the navigation controller's
  content pop recogniser, or similar), and how the capsule swipe coexists with text selection and
  the caret.
- Glass variants (`.regular`, `.clear`, tint) and the morph IDs; check light and dark, large text,
  Reduce Transparency and Reduce Motion (with Reduce Motion, pages cross-fade instead of sliding).
- Where the tab store lives (a small `ThreadTabs` type on `WorkspaceModel`, pure and unit-tested:
  insert, pop-in, leave, close, order, persistence).
- The decision file amending D-036 and any decision on tabs; UI tests in the iOS layout suite.
