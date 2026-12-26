# The Mac window: three full-height columns of our own: design

Date: 2026-12-25. Replaces the system split view and toolbar in the Mac's workspace window. Amends, on
the Mac, D-053 (the sidebar's fixed 240 pt and its place in the system toolbar), D-216 (the command
centre's floating panel, its centring on the window, its absence in full screen) and D-307 (the window
widening for the right panel, and the panel never opening by itself). The iPhone and iPad keep
`NavigationSplitView` and are unchanged.

## Why

The owner's words: "the search alignment feels off at various widths. The top of the right sidebar is not
consistent with the left in terms of bg, etc., it feels like the sidebar needs to continue to the top
edge, and we center the search inside the middle."

Both have one cause. The system's bar runs across the whole window on a layer of its own. The search is
centred on the window in a panel floating over that bar, so it is off-centre over the thread whenever the
two sides differ. The right panel starts below the bar, so it never reaches the top.

## Goals

- Left, middle and right each run from the window's top edge to its bottom, each in one background.
- The search is centred in the middle column at every width and in every open or closed combination.
- Both sides open, close and resize the same way.
- The window works from 740 pt wide up to full screen, and search is there in full screen.

## Non-goals and anti-goals

- No change to what the sidebar's list, the thread or the Background pane contain, beyond what is named here.
- No new right-panel pane. No change on the iPhone or iPad.
- Never a side laid over the thread. Never a thread narrower than 480 pt.
- Never an answer the owner did not mean: resizing or reopening the list must not put a live Allow button
  under a click meant for something else.

## Approaches

| | Gives | Costs |
|---|---|---|
| **A. Our own columns in SwiftUI (chosen)** | One rule decides every width; the whole window can be rendered in tests; the right panel already works this way | We write the left divider, the motion and both dividers' accessibility |
| B. AppKit's `NSSplitView` around three SwiftUI views | Dividers and collapsing built in | Its collapsing does not cover "opening one closes the other", so two rules must agree; three separate view trees complicate popovers and shared environment |
| C. Adjust `NavigationSplitView` | Least code | It owns the top bar that causes both problems |

For a window too narrow for everything, the owner chose **sides give way** over sides sliding over the
thread and over a window that refuses to narrow.

**What the owner decided:** our own left sidebar in place of the system's; both sides open, close and
resize; full-height sides in matching backgrounds; the search centred in the middle; the right gives way
first, then the left; opening one closes the other; a 740 pt minimum; our own columns.
**Shown in the mockups as my calls:** where the toggles sit, the ••• menu, the sidebar's search icon going,
the sizes, the double click. **My calls made here** are marked "(my call)".

## The columns

| | Default | Range | Background |
|---|---|---|---|
| Left (threads) | 240 | 220 to 400 | `LLA.Color.surface` |
| Middle (thread) | the rest | never under 480 | `LLA.Color.bg` |
| Right (Background) | 300 | 260 to 420 | `LLA.Color.surface` |

Each side draws its 1 pt `rule` on its inner edge, inside its own width, from the top edge to the bottom.
There is no gap between columns. The window's minimum is 740 by 600 pt whatever is open, and opening a side
never resizes the window. The default size stays 1200 by 800.

## The rule for what shows

One pure function takes the window's width, which sides the owner wants open, their chosen widths, and which
side was opened last. It returns which sides show and every column's width. No view decides any of this.

1. **Wanted and shown are different things.** A toggle changes what is wanted. The window's width never does.
2. If both are wanted and both fit at their least widths beside 480 pt (a window of 960 pt or more), both show.
3. If both are wanted and do not fit, one shows. It is the left, unless the owner opened the right after
   the window became too narrow for both; then it is the right.
4. A side that gave way comes back when there is room for it. Widening the window does this, and so does
   closing the side that displaced it.
5. Once both show again, the preference in rule 3 returns to the left.
6. A shown side has its chosen width. When that would take the middle under 480 pt, the right shrinks first,
   to 260 at least, then the left, to 220 at least. The chosen widths are kept and return with the room.

At 740 pt either side fits alone. A 1440 pt display's half-screen tile is 720 pt, which is under the
minimum: macOS will not tile the window to that half.

"Is the Background pane on screen", which marks failed tasks as seen, means **shown**, not wanted.

## The top row

Each column has its own 52 pt top row in its own background, with no line under it.

- **Left, open:** the traffic lights; then, trailing, view options, New thread, and the left toggle. The
  search icon goes, since the search is always in view.
- **Middle:** the search. With the left closed, the traffic lights, the left toggle and New thread lead the
  row. With the right closed, the right toggle, with its running count or failure dot as today, trails it.
  View options is not offered while the list is hidden, as today.
- **Right, open:** the pane's title and detail ("Background · 2 running"), its actions (Stop all), and the
  right toggle. This replaces the pane's own header and the line under it. When space is short, the detail
  is cut first. If a second pane is ever added, the strip of pane icons goes under this row.

**The search** is centred on the middle column exactly. Its width is the lesser of 600 pt and what is left
after reserving, on both sides equally, the wider of the two groups of buttons beside it. It keeps today's
face; its prompt is cut before ⌘K is. It is an ordinary view in the row: the floating panel that holds it
today is deleted. The palette still opens exactly over it, so it now opens over the middle column; the
vertical line that draws a dragged palette moves from the window's middle to the search's (my call).

An empty part of the top row, in any column, drags the window, and a double click there does what the
system's title bar setting says (zoom, minimise or nothing).

**The thread's actions.** Rename, Pin, Archive and Delete leave the bar for one ••• menu directly after the
thread's title in the header, with the same names, order and behaviour. A long title is cut before the menu
is. The header is otherwise as today. The window keeps the thread's name for Mission Control and the
Window menu.

**Signed out, loading and onboarding** use the same window, so they have the traffic lights and a 52 pt
draggable strip at the top, with no search and no toggles.

## Resizing, opening and closing

- Each side has an 8 pt drag area over its inner edge, as the right panel has now, with the resize cursor.
  Dragging stops at the side's range and at the middle's 480 pt, measured against the other side as it is
  drawn at that moment: it never closes the other side or makes it narrower (my call). The width where the
  drag ends becomes that side's chosen width.
- Double-clicking the drag area returns that side to its default width.
- Opening and closing slides the side and moves the middle with it, 0.22 s, ease in and out. The same
  happens when a side gives way or comes back. Under Reduce Motion the change is immediate. Dragging a
  divider and resizing the window are never animated.
- The View menu has Show or Hide Sidebar (⌃⌘S) and Show or Hide Background (⌃⌘I), acting on the window in
  front (my call). The palette's "Show Background Tasks" works as now and counts as opening the right.
- Whether each side is wanted, and its chosen width, belong to the window and are stored on this Mac, as the
  right panel's are now: a new window and the next launch open as the last-changed one was left. The right
  panel's stored state is read as it is. Which side was opened last is not stored.

## What a hidden or resized list must respect

- Hiding the sidebar keeps its pressed tile, collapsed projects and scroll position (my call). While hidden
  it is out of the keyboard's and VoiceOver's reach, its animations stop, and its popover is closed.
- A row's popover also closes when a divider is dragged, a side opens or closes, or the window is resized.
- The list's width joins what holds its cards' answers for one second (`AnswerHold`,
  `SidebarList.Around`). A list that has just come back into view is held for a second too. Resizing
  therefore holds the answers until a second after the last change.
- A command on a card wraps to the sidebar's width by the phone's existing rule
  (`SidebarMetrics.chipColumns`, `ChipWidth`), not a second one. It replaces the Mac's fixed 24 columns:
  240 pt gives whatever the rule measures (about 25), and 32 stays the most (my call). A command that cannot
  be shown whole still gets no Allow once.

## Full screen

The three columns are the same, without the traffic lights, so the leading buttons move to the edge. The
search stays. Pushing the pointer to the top brings down the menu bar and the system's own title strip over
the top row, and they leave with the pointer; that is macOS's behaviour and is left alone.

## Accessibility

The reading order is left, middle, right. Each toggle says "Show" or "Hide" and which side, and the right
one still speaks its running count or failure. Each divider is an adjustable element that says its side and
width and moves 20 pt a step. When a side that holds the keyboard closes, focus goes to the composer, or to
the search when there is none (my call). Buttons keep their UI test identifiers except `sidebar-search`,
which goes, and the ••• menu takes the iPhone's `thread-actions`.

## The title bar: what a throwaway test found

A test app on this Mac (macOS 26, an 1800 pt wide display), a SwiftUI window with a hidden title bar and
its views drawn to the top edge:

| Setup | Traffic lights | Clicks reach our views, in a window | In full screen |
|---|---|---|---|
| No toolbar | Centred 16 pt down, too high for a 52 pt row | Yes | Yes |
| Lights moved by hand | Centred at 26 pt | Yes | Not tried |
| Empty system toolbar | Centred at 26 pt, no hacks | Yes | **No**: a 66 pt system window covers the top row |
| **Empty toolbar, removed in full screen (chosen)** | Centred at 26 pt; still right after full screen | Yes | Yes |

So the note in `CommandCenter.swift` that a view drawn into the title bar takes no clicks does not hold once
no toolbar item is there. The clicks were synthetic events, and the window server was asked which window is
under the pointer. **Not yet proven by a real hand:** pressing the buttons, dragging the window by the row,
the double click, the strip that comes down in full screen, and the first click on a window behind another
app.

The owner tries those by hand in the throwaway window before any building starts, since the builder can only
send synthetic clicks. What each result means:

- **Buttons do not take real clicks:** stop. Every control in the top row depends on it, so the design comes
  back to the owner; there is no partial fallback.
- **Dragging or the double click fails:** the same behaviour is built with AppKit
  (`NSWindow.performDrag(with:)` and the title bar's double-click setting) and the design stands.
- **The first click on a window behind another app** may either press the button or only bring the window
  forward, whichever the sidebar's own buttons do. It does not hold anything up (my call).

## Left to the builder

File names and view structure; how the hidden sidebar keeps its state; how the toolbar is swapped around the
full-screen transition; how the shell is divided between the Mac and iOS, provided iOS behaviour and its
tests do not change. Delete what this replaces: `CommandCenterPresenter`, `MinimumWindowWidthKey`,
`sidebarGap`, `sidebarVisibility`, and the toolbar item types nothing else uses.

## How we know it works

- The rule: tests over every width from 740 to 1800 with each combination of wanted, chosen widths and last
  opened. The columns always add up to the window, the middle is never under 480, no side leaves its range,
  the search's centre is the middle's centre, and the search never touches a button.
- Sequences: narrow then widen returns to the start; open the right when narrow, then widen, then narrow
  again, and the right gives way first.
- Pictures of the whole window, light and dark, at 740, 900, 960, 1200 and 1800 pt, in each open and closed
  combination.
- UI smoke tests in the real window: toggles, search, the ••• menu and the dividers answer real clicks; the
  window drags by its top row; all of it again in full screen and after leaving it. The present smoke tests
  that expect the window to widen for the panel change with the rule.
- Dragging a divider with a 150-row transcript open keeps up with the pointer.
- The iOS layout tests pass unchanged.
