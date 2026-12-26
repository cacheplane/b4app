## 2026-12-25 (the Mac window's columns)

- **D-364 The Mac's window is three full-height columns of our own, with the search centred over the thread (amends D-053, D-216 and D-307).** The owner said the search's alignment felt off at various widths and the top of the right side did not match the left; both came from the system's bar, which runs across the whole window on a layer of its own. He chose our own columns over `NSSplitView` and over adjusting `NavigationSplitView`, and sides that give way over sides laid over the thread or a window that refuses to narrow. The design is `docs/superpowers/specs/2026-12-25-mac-window-chrome-design.md`; the plan is `docs/superpowers/plans/2026-12-25-mac-window-chrome.md`. The iPhone and iPad keep `NavigationSplitView`.
  - **One rule (`WindowColumns`).** The window's width, which sides are wanted, their chosen widths and which was opened last give which sides show and every width. The left is 240 pt (220 to 400), the right 300 (260 to 420), the middle never under 480, the window at least 740 by 600 whatever is open. Under 960 both do not fit: the right gives way, unless it was opened after the window became too narrow, and then the left does. A side that gave way comes back with the room, and at both sides' width the right shrinks first. Opening a side never resizes the window.
  - **Wanted is not shown.** The toggles change what is wanted (`ChromeState`, per window, stored on the device under `sidebar` and `inspector`); the width never does. Failed tasks count as seen only while the panel is shown.
  - **The top row.** Each column has a 52 pt row in its own background. The search is centred on the middle column, 600 pt at most, less the wider of the button groups on both sides; it is an ordinary view, and the palette opens over it. The sidebar's search icon is gone. The thread's Rename, Pin, Archive and Delete are a ••• menu by its title.
  - **The title bar.** A throwaway app on macOS 26 found:

    | Setup | Traffic lights | Clicks reach our views, in a window | In full screen |
    |---|---|---|---|
    | No toolbar | 16 pt down, too high for a 52 pt row | Yes | Yes |
    | Lights moved by hand | 26 pt | Yes | Not tried |
    | Empty system toolbar | 26 pt | Yes | No: a 66 pt system window covers the top row |
    | Empty toolbar, removed in full screen (chosen) | 26 pt | Yes | Yes |

    So D-216's note that a view drawn into the title bar takes no clicks holds only while a toolbar item is there. In the app, unlike the throwaway, AppKit left the returned toolbar hidden and the lights at 16 pt after full screen; `WindowChromeHost` shows it again once the window is back.
  - **Dragging the window** is AppKit's (`ChromeDragStrip` calls `performDrag(with:)`, and a double click follows the system's setting), built so from the start: the owner's hand check of the throwaway had not happened when building began.
  - **No window tabs.** The system's tab bar hangs from the title bar, whose height we take off the content, so it would cover what is under the top rows. `WindowChromeHost` disallows tabbing.
  - **Dividers.** A press that moves no more than 5 pt sideways is a click and changes no width, so a hand's jitter neither replaces a squeezed side's chosen width nor undoes a double click's reset.
  - **What it amends.** D-053: the sidebar's fixed 240 pt and its place in the system's toolbar. D-216: the search's floating panel (`CommandCenterPresenter`), its centring on the window and its absence in full screen. D-307: the window's minimum following the panel, the panel's own header, and "never by itself" to this extent: a panel the owner left wanted returns when there is room. No task opens it. D-343's 24 columns on the Mac: a card's command now wraps to the sidebar's width by the phone's rule.
  - **Calls made while building, which the owner has not seen.**
    - A side that gives way or returns while the window is resized does not slide. macOS counts a zoom and full screen as resizing, so there it does not slide either.
    - At about 1,000 pt, narrowing the left to 220 gives the right its 300 back, and the left then cannot be dragged wider: a drag never narrows the other side. It may feel stuck.
    - When a side that holds the keyboard closes, the composer takes it, or the search when there is none.
    - At 220 pt the first count tile's label is cut ("Need…").
  - **Tests.** `WindowColumnsTests`, `ChromeStateTests`, `TopRowTests`, `WindowChromeTests`, `MacShellTests`, `ColumnDividerTests`, `ThreadHeaderTests`, the pictures of `ListSnapshotTests.macWindowAtEachWidth`, and the smoke suite's `WindowChromeSmokeTests` and `BackgroundPanelSmokeTests`.
  - **Not proven.** The owner tried the harness window by hand on 2026-12-25 (the build before the tab and divider fixes) and reported that it works. The smoke journeys still have not run: the suite needs the owner's authentication on this Mac, and nobody gave it. If the top row's buttons do not answer a real click, the design goes back to the owner. `docs/verification/2026-12-25-mac-window-columns.md` has what was seen, how, and what was not.
