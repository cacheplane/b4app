# One rule for icons, and our own status marks: design

Date: 2026-12-19, revised 2026-12-20. Refines D-036 (the visual system). Keeps D-221's key caps and
lead-icon colour, D-307's row accessory metric and D-307's symbols for the right panel and its
command. Redraws the thread marks (D-204), the failed mark (D-217) and a connection's status icon
(D-081), and adds a glyph to a turn's step rows (D-255).

## Why

The owner asked to align the app's icons: "some drift, some misalignments, and some
inconsistencies. I know we can do better." An audit on 2026-12-19 of `Sources/WorkspaceUI` and
`Apps` found:

- 76 system symbols at about 96 call sites, sized place by place: 9, 10, 10.5, 11, 12, 13, 15 and
  17 pt, in regular, medium, semibold and bold, or whatever the surrounding font happens to give.
- One meaning with several drawings: view options (plain on the Mac, circled on the iPhone), Edit
  Environment (`slider.horizontal.3` on the Mac, `pencil` on the iPhone, where `pencil` is also
  Rename), five for close or cancel, a filled and a hollow Stop, a filled and a hollow "unread".
- Status drawn several ways: failure as a disc with a cross, a danger `xmark`, an 8 pt dot and
  `exclamationmark.circle.fill`; "unfinished" as a symbol and as a drawn bar; and three spinners
  (the lime ring, the cobalt `LLASpinner`, and the system's `ProgressView` at 24 call sites).

The owner was shown every icon, the drift, and three directions on the same six surfaces, and chose
**A: keep Apple's symbols and give every icon one of a few roles**, so no icon is sized by hand
again. That sheet mislabelled a few uses; this document follows the code, and the sheet has been
corrected.

On 2026-12-20 the owner kept A for the app's ordinary icons and asked for more where it matters
most: "in some cases, I think we need to have our own icons: specifically ... icons for the turn
steps. These are so important to the user experience. We need to design and build icons that are
simple, intuitive, and instantly communicate state/status/action." Four drawn families were mocked
in the Mac sidebar, the iPhone thread list and a turn's steps. The owner chose **Discs**, then, in
order: pause bars for "needs approval"; an outline for "finished"; 9 pt on the Mac and 10.5 pt on
the iPhone; lighter lines ("too heavy and not polished enough yet"); and no red for "failed" ("too
heavy and harsh ... the only one that is off-brand red"), drawn as an ink disc with "!".

## Goals

- Every icon takes its size, weight and colour from a role, not from its call site.
- One drawing per meaning, on the Mac and the iPhone.
- One status family for a piece of work, drawn for this app: the same drawing for the same state
  wherever it appears, readable without colour and without learning it.
- A step in a turn shows what it does as well as how it went.
- The drawn marks sit with the text and the system symbols beside them: the same height as the
  capitals, the same line weight.
- A new icon cannot be added outside the rule without a test failing.

## Non-goals

- A custom set for the app's ordinary icons (direction B) and removing icons from menus and lists
  (direction C). Only the status marks and the eight step glyphs are drawn by the app.
- Showing a working thread's current step in the thread list (its glyph in place of the ring, and
  the step's name on the iPhone's status line). The owner saw it mocked and has not ruled on it. It
  needs data the list does not have (see "The step glyphs"), so it belongs to the sidebar design,
  which already needs new list data.
- The drawings of the runtime marks (two logos, the letters "B4", `network`), the app icon, the LLA
  mark and the widget. A B4 mark at 14 pt is a separate drawing job. (`network` still moves into
  the glyph type, in the Fitted role, with its drawing unchanged.)
- Key caps (D-221): the cap, its 10.5 pt medium symbol and the compact Tab arrow are unchanged.
- The system's `ProgressView` for the app's own short waits (loading a thread, sending, checking a
  device; 24 call sites, seven with a label filling a pane). It stays, recorded as the app's
  short-wait indicator. The one exception (`TurnStatusBadge`) is under "Our own status marks".
- The size of any button's target. A role fixes the glyph; the target stays the surface's own
  metric (28 pt in the top bar, `LLA.Metrics.control` in cards, 44 pt on the iPhone).
- Which actions exist, their labels, shortcuts, accessibility labels and identifiers.
- The sidebar redesign (callouts, count tiles, the hairline). It is a separate design in progress.

## Anti-goals

- A rule with so many exceptions that it is place-by-place again. The exceptions in this document
  are the whole list; a new one needs a decision record.
- Icons that read heavier or lighter than the text beside them.
- A change that is only a rename. The sizes, weights and drawings on screen must actually converge.

## Approaches

- **A. System symbols, one rule (chosen).** Keep SF Symbols; every icon takes a role that fixes its
  size and weight; one symbol per meaning; one status family. Cheapest, system menus draw these
  symbols anyway, and the icons keep Dynamic Type, Bold Text and right-to-left behaviour. On screen
  it looks close to today: the gain is consistency.
- **B. Our own line set.** About 45 glyphs drawn for the app on a 16 pt grid with the thread marks'
  1.5 pt stroke. The only direction that changes the app's character. Not chosen: every glyph must
  be drawn at three sizes and kept up, system menus still supply their own symbols, and D-036
  forbids decorative icon sets.
- **C. Fewer icons.** A's rule, plus icons only where they stand alone or carry state; menus, palette
  rows and settings rows become words. Not chosen: long lists scan slower without a picture per row,
  and recent macOS puts icons in its own menus.

For the status marks, four drawn families were compared against today's dots:

- **Discs (chosen).** A filled disc means "this needs you" and the figure in it says how; an outline
  means "for your information". The fill-against-outline difference survives at small sizes and
  without colour.
- **Figures.** The same figures with no disc. The lightest, but nothing separates "needs you" from
  "for your information" except the figure.
- **Lines.** Small pictures in the symbols' stroke: a lock, a speech bubble, a triangle, typing
  dots. The friendliest, but the most detail at 12 pt, and the lock closes up at 8 pt.
- **Shapes.** A silhouette per state (a diamond for a decision). The most distinct at a glance, but
  the diamond has to be learned.

## The roles

Sizes are points. On iOS they scale with Dynamic Type the way `LLAFont` does (`relativeTo`).

| Role | Mac | iPhone | Weight | Used for |
|---|---|---|---|---|
| Control | 14 | 18 | regular | An icon the app draws that stands alone: the Mac's top bar, hover buttons and inspector buttons, a card's "more" and "add" buttons, a notice's close button. |
| Control on a fill | the button style's own size | same | semibold | A glyph on a filled disc or on glass: Send, Stop, the glass ＋, the hidden-question capsule. |
| Inline | the label's size (13) in an 18 pt column | the label's size (17) | the label's weight | An icon beside a label that the app draws: palette rows, pickers, settings rows, sign-in buttons, form notes. |
| Indicator | 10 | 13 | semibold | Chevrons and ticks. |
| Key cap | 10.5 (D-221) | n/a | medium | Unchanged. |
| Accessory | `ThreadRowMetrics.accessoryGlyph` (9; D-307) | 10 | as today | The thread row's accessory glyph. Unchanged, so the row's width arithmetic stands. |
| Fitted | a fraction of its container | same | regular | A glyph inside a drawn shape whose size varies: the avatar's person, a task tile's Stop, the Agent Protocol runtime mark. |

**System-drawn icons take only the symbol.** Menus and context menus on both platforms, the
iPhone's navigation-bar items, its swipe actions and its tab strip's menu are drawn by the system,
on glass where the system uses it. The rule gives them a glyph and nothing else; no size or weight
is forced on them. On the iPhone the Control role therefore reaches only buttons inside the content.

Colour:

- A control is ink when it is its surface's one main action (New thread, Send), muted otherwise, and
  ink again while it reports a state that is on (view options while filtered).
- Danger is for delete and for failure only. An icon whose label is in the accent or in danger
  takes that colour.
- An inline icon beside an ink label is muted, so the label leads. That is what the palette and
  pickers do today (D-221); the five settings rows that draw it ink change. The owner was asked
  (muted or ink) and did not answer, so this is the document's call.

Today the palette and pickers use a 16 pt lead column and settings rows 18; all become 18.

The iPhone's numbers (18, 17, 13), the 14 pt control on the Mac, and semibold for Send and Stop
(they are bold today; the glass ＋ is already semibold) must be looked at in the running app before
they are recorded.

## One symbol per meaning

Only the rows marked "changes" differ from today.

| Meaning | Symbol | |
|---|---|---|
| View options | `line.3.horizontal.decrease`; `line.3.horizontal.decrease.circle.fill` in ink while a filter is on | changes: the iPhone's bar item drops the hollow `.circle` when no filter is on (its glass button already draws the circle) |
| Edit Environment | `slider.horizontal.3` | changes: the iPhone's menu drops `pencil`, which then only means Rename |
| The right panel's toggle, and the command that opens it ("Show Background Tasks") | `sidebar.trailing` | none (D-307) |
| Background tasks as a thing: the panel's pane, the iPhone's capsule | `play.circle` | none |
| Background tasks at accessory size | `play.fill` | none: a ring closes up at 9 pt |
| Start or stop a server | `play.fill`, `stop.fill` | none |
| Stop a turn or a task | `stop.fill` | changes: the "Stop turn" command drops the hollow `stop` |
| Mark as unread | `circle.fill` | changes: the command drops the hollow `circle` |
| Close or dismiss | `xmark` | changes: Close Tab drops `xmark.square` |
| Clear a search field | `xmark.circle.fill` | none: the system's idiom |
| Abandon a turn | `xmark.circle` | none: a different meaning from close |
| Open elsewhere | `arrow.up.forward.square` | changes: the profile menu drops `arrow.up.right.square` (the same drawing, not mirrored for right-to-left) |
| Add | `plus` | changes: the phone's environment sheet drops `plus.circle` |
| A warning that is not a failure (import) | `exclamationmark.triangle` | none |

Every other symbol keeps its meaning and name: search, new thread, rename, pin and unpin, archive
and unarchive, delete, more, send, copy, retry, info, the radio and checkbox pairs, the settings
pages, the palette's command symbols, sign-in, the avatar.

## Our own status marks

The family is for a piece of work: a thread, a turn's step, a plan's step, a background task, a
connection. The app draws these itself; they are not system symbols.

### Size and weight

Every mark is drawn in the 12 pt box (`LLA.Metrics.mark`), centred on (6, 6). The disc marks (the
three ink discs, the finished ring and the working ring) share one outer diameter:

| | Mac | iPhone |
|---|---|---|
| Disc diameter | 9 | 10.5 |
| Ring line (finished) | 1.0 | 1.2 |
| Figure line inside a disc or ring | 0.95 | 1.1 |
| Working ring line | 1.25 | 1.4 |
| Step mark line | 1.1 | 1.3 |
| Step glyph line | 1.0 | 1.15 |

The numbers come from measuring what the marks sit beside. On the Mac a row title's capitals are
9.1 pt tall and its letter stems 1.09 pt (Hanken Grotesk at 13 pt); the system's symbols are 1.15 pt
(10 pt semibold) to 1.2 pt (14 pt regular); and the figure in a system filled-circle symbol is 8.5
to 10% of its diameter. The earlier drawings, 10.5 pt with 1.3 to 1.5 pt lines, were up to a third
heavier than the symbols, which the owner saw. On the iPhone the capitals are 11.9 pt and the
stems 1.42 pt; the marks stay a little lighter than the symbols there because they are small.

The coordinates below are for the 10.5 pt disc (radius 5.25). The Mac draws the disc marks scaled
by 9/10.5 about the centre; the line weights in the table are the weights on screen after that
scaling. Step marks are not scaled. All lines have round caps and joins.

"Paper" is a hole: the figure is cut out of its disc, so whatever is behind the mark shows through
it. Today the failed mark paints its cross in `LLA.Color.bg`, which is wrong on a selected row
(`surfaceRaised`), on the tab strip's glass and in a tinted widget. A cut-out needs no colour from
the call site.

### A thread

| State | Drawing |
|---|---|
| Needs approval (`approve`) | An ink disc. Two paper bars, each 1.2 wide and 4.0 tall with fully rounded ends, 1.3 apart, centred: x from 4.15 and from 6.65, y from 4.0 to 8.0. |
| A question, or waiting for a reply (`reply`) | An ink disc. A paper "?": the path `M4.6 4.8 a1.45 1.45 0 1 1 2.3 1.18 c-.52.36-.9.68-.9 1.27` at the figure line, and a dot at (6, 8.8) whose radius is 0.56 of that line. |
| Failed (`failed`) | An ink disc. A paper "!": a stem from (6, 3.4) to (6, 6.6), a fifth of a point wider than the figure line, and a dot at (6, 8.6) whose radius is 0.6 of the stem's width. No red. |
| Finished (`finished`) | An ink ring of the disc's outer diameter, and an ink check (3.85, 6.15) to (5.35, 7.65) to (8.2, 4.5), a tenth of a point wider than the figure line. |
| Working (`working`) | A ring of the disc's outer diameter at 22% ink, with the lime arc (`LLA.Color.working`, a quarter of the ring) turning once every 1.4 s. Lime in both appearances, as today. |
| Quiet (`quiet`) | Nothing. |

- A filled disc is a thread that wants something from the owner; the outline and the ring are for
  information. The three discs differ only by figure, so the state never rests on colour.
- Motion follows today's rules (`ThreadMark.Motion`): the approval mark pulses until the thread is
  opened, the working arc turns, and both are still under Reduce Motion and with `animated: false`
  (the widget, the tab strip, the pager). The pulse is redrawn for a filled disc: a ring at the
  disc's line weight that starts at the disc's edge, grows to 1.6 times its diameter and fades to
  nothing, every 1.25 s, eased out. Today's ring grows from 0.5 to 1.3 times inside a hollow mark; a
  filled disc would hide it until it had nearly faded. The ring is drawn behind the disc and is
  not visible through the pause bars: the disc and its cut-out are composited first.
- The tiny box (`LLA.Metrics.markTiny`, 8 pt) draws the iPhone's geometry scaled by 8/12, as today.
- Spoken labels, the order (`Attention.ordered`), the badge and `ThreadState` are unchanged.

### A step

Step marks draw in the 12 pt box in muted, at the step mark line (L below).

| Mark | Drawing | Today |
|---|---|---|
| Done | A check (2.9, 6.3) to (5, 8.4) to (9.1, 3.8). | `checkmark`, 9 pt semibold |
| Running | The working mark. | the same mark, smaller |
| Waiting (its turn waits for the owner) | Two bars, each L + 0.15 wide and 5.2 tall, 1.7 apart, centred. | an 8 pt ring |
| Failed | An ink "!": a stem from (6, 2.5) to (6, 6.8), L + 0.25 wide, and a dot at (6, 9.4) whose radius is 0.6 of the stem's width. The row's title, red today (D-255), becomes ink, so a failed step stands out from its muted neighbours without red. | `xmark` in danger, with a danger title |
| Declined | A circle of radius 4 at L − 0.15 with a slash from (3.25, 8.75) to (8.75, 3.25). | `minus` |
| Unfinished | A bar 7 wide and L tall with rounded ends. | `minus`; the task list's 8 by 1.5 bar |
| Not started (a plan's step) | The 8 pt ring at 1 pt, as today. | unchanged |
| Not known (a plan's step) | The dashed 8 pt ring, as today. | unchanged |

Declined and unfinished are one drawing today and two here, so a step the owner refused does not
read like one the turn left behind.

### Where else the family is used

| Place | Change |
|---|---|
| Thread rows on both platforms, the tab strip, the pager, the palette's thread rows, the widget | Take the new thread marks through `ThreadMark`. |
| The running line and the activity line in a transcript | The new working mark. |
| `TurnStatusBadge` | The working mark for a running, submitting or stopping turn, replacing a mini `ProgressView` (an agent at work, not an app wait). |
| A plan's steps (`TaskListRow`) | Done, running and unfinished take the step marks above. |
| A background task (`BackgroundTaskMark`, the tile, `TaskBadge`'s running mark) | Running is the working mark; failed is the failed disc (was an 8 pt danger dot); completed is the finished mark; stopped by the owner is the unfinished bar, not a check (the tile model maps both to one case today and needs two); stopping is the bare ring at 22% ink, at the disc's diameter. |
| A connection (`LLAStatusIcon`, 16 pt; D-081) | The same drawings scaled by 16/12: connected is the finished mark (was `checkmark.circle.fill`), needs attention is the failed disc (was `exclamationmark.circle.fill` in danger), checking is the working mark (was `LLASpinner`'s cobalt arc at 1 s), not checked stays the ghost ring. |

Drawings that stay outside the family, on purpose. They mark a surface's condition, not a piece of
work, and they keep the colours they have today:

- The tasks badge on the panel glyph: a 6 pt danger dot. A figure does not fit in 6 pt.
- `LLAStateDot` on request and question cards (the accent) and for an unknown or failed turn in the
  transcript (danger).
- The 8 pt danger dot in `HostNotice` and the iPhone's `SyncBanner`, and the avatar's link-status dot.
- The import's warning triangle: a warning, not a failure.

Danger stays the colour of delete and of words that report a failure. No mark in the family uses it.

## The step glyphs

A step row in a turn gains a glyph that says what the step does, between its mark and its title:
the mark, 8 pt, the glyph in its own 12 pt box, 8 pt, the title. The glyph is muted, drawn at the
step glyph line, with round caps and joins. Paths are in the 12 pt box.

| Glyph | Path |
|---|---|
| Run a command | `M2.4 3.5l2.9 2.5-2.9 2.5M6.6 8.9h3.2` (a tenth of a point wider than the others) |
| Edit files | `M8.3 2.2l1.5 1.5-5.5 5.5-2 .5.5-2z` |
| Read | `M3.3 1.8h3.5l2 2v5.8a.6.6 0 0 1-.6.6H3.3a.6.6 0 0 1-.6-.6V2.4a.6.6 0 0 1 .6-.6zM4.5 6h3M4.5 7.9h3` |
| Search the web | A circle of radius 4.3, an ellipse of radii 1.9 and 4.3 on the same centre, and a line from (1.8, 6) to (10.2, 6). |
| Use a tool | `M6 1.6l3.8 2.2v4.4L6 10.4 2.2 8.2V3.8zM6 6l3.8-2.2M6 6v4.4M6 6L2.2 3.8` |
| Sub-agents | `M3.4 4v4M3.4 6.2h3.2a2 2 0 0 0 2-2V4`, and filled dots of radius 1.1 at (3.4, 2.9), (3.4, 9.1) and (8.6, 2.9). |
| Plan | `M2.2 3.5l.9.9 1.5-1.7M6.4 3.7h3.4M2.2 7.9l.9.9 1.5-1.7M6.4 8.1h3.4` |
| Think | The four-pointed star `M6 1.6c.45 2.5 1.9 3.95 4.4 4.4-2.5.45-3.95 1.9-4.4 4.4-.45-2.5-1.9-3.95-4.4-4.4 2.5-.45 3.95-1.9 4.4-4.4z`, stroked. |

Which glyph a row takes, from what `DenseTranscript` already knows about it:

| Row | Glyph |
|---|---|
| `commandExecution`; a `toolUse` named Bash | Run a command |
| `fileChange`; a `toolUse` named Edit, Write, MultiEdit or NotebookEdit | Edit files |
| `imageView`; a `toolUse` named Read, Grep, Glob or LS | Read |
| `webSearch`; a `toolUse` named WebSearch or WebFetch | Search the web |
| An agent's row, `subAgent`, `collabAgentToolCall`; a `toolUse` named Task or Agent | Sub-agents |
| A `toolUse` in `workingToolNames` | Plan |
| A plan row | None: it is drawn as `TaskListRow`, whose header already says "Plan", inside a turn and at the transcript's top level. |
| A thought | Think |
| Every other tool row (`mcpToolCall`, `dynamicToolCall`, `toolCall`, `imageGeneration`, an unlisted `toolUse`) | Use a tool |
| An interim message | None: it is drawn as its text. |

The system's symbols were tried in this place and not used: at this size they differ in width
(`terminal` is 15 wide where `pencil` is 10) and carry more detail than fits, and `pencil` and
`terminal` already mean Rename and a slash command in the app.

The thread list cannot show a working thread's step with what it has: `ThreadActivity` carries the
latest turn's status and counts, not its current step, and the step's name exists only for the
open thread (`DenseTranscript.runningName`). That part is a non-goal here.

## How it is enforced

- One type in `Sources/WorkspaceUI/Theme/` names every glyph by meaning and holds its symbol name,
  and one names the roles. Call sites ask for a glyph in a role; system-drawn sites take the
  glyph's symbol name.
- A test checks that every glyph resolves to a real system symbol on macOS and iOS.
- A test (or a script CI runs) fails when a string literal is passed as `systemName:` or
  `systemImage:` anywhere else in `Sources/WorkspaceUI` or `Apps`.
- The fitted, accessory and key-cap uses are roles of the same type, not raw fonts.
- The status marks and step glyphs are drawn in one place in `Sources/WorkspaceUI/Theme/`: the
  thread marks stay in `ThreadMark`, and the step marks and glyphs get one type, so `StepRowView`,
  `TaskListRow`, `BackgroundTaskMark` and `LLAStatusIcon` stop drawing their own. The widget keeps
  sharing `ThreadMark` with `animated: false`.
- Tests pin the mapping from a row to its glyph and from a `Row.Mark` to its drawing, and that the
  motion rules (`ThreadMark.Motion`) are unchanged.

## What changes in tests and records

- `MacTopBarTests`, `InspectorTests`, `RemediationTests` and `PaletteTests` pin symbol names that do
  not change; they should read them from the glyph type.
- `ThreadAccessoryTests` is untouched: the accessory role keeps its metric.
- Widths change wherever a control goes from 13 to 14 pt, an indicator from 9 to 10, or a lead
  column from 16 to 18, so the iOS layout tests (`./Scripts/test-ios-layout.sh`) and the opt-in
  snapshot run (`B4APP_SNAPSHOT_DIR`) are part of the gate, in both appearances.
- A step row grows by the glyph's 12 pt box and its gap, so the transcript's captures and any test
  that measures a step row change. Captures of every mark in both appearances (as
  `rowShowsEachStateMark` does today) are part of the gate.
- A decision record (`docs/decisions/D-NNN-…`, numbered at the pull request) states the roles, the
  vocabulary, the status family and its exceptions. It amends D-204 (the marks), D-217 (failed is no
  longer a danger disc with a cross), D-081 (the connection icon) and D-255 (the step row), and
  records the drawn marks and glyphs as an exception to D-036's rule against icon sets: they carry
  state, they are not decoration. A gate record holds the on-screen check. `docs/milestones.md` is
  kept current.

## Left to the builder

- The names of the two types and their file, and how a role turns into a font on each platform.
- Whether the source check is a Swift test or a script beside `Scripts/docs-index.sh --check`.
- The iPhone's exact sizes, within a point of the proposals, after looking at them on screen.
- How to phase it. A sensible order: the glyph and role types with no visible change; then the roles
  applied surface by surface; then the vocabulary; then the status marks; then the step glyphs.
- The marks' line weights within a tenth of a point, and whether the tiny (8 pt) marks need a
  heavier figure to stay open, after looking at them in the running app on both platforms in both
  appearances and with Bold Text on.
- The exact tool names behind each glyph, checked against the adapters' fixtures; an unlisted tool
  takes "Use a tool".
- Whether the marks scale with Dynamic Type as `ThreadMark` does today (`ScaledMetric`); the
  default is yes.

## Calls made here that the owner has not seen

- The right panel's button and its command keep `sidebar.trailing`. The sheet said the command
  should become `play.circle`; that rested on a misreading of which glyph the Mac's button uses.
- View options is plain on both platforms when no filter is on; Edit Environment is the sliders on
  both.
- The system spinner stays for the app's short waits; only a connection being checked and a turn's
  status badge move to the lime ring.
- A glyph on a filled disc or on glass is semibold, which makes Send and Stop a step lighter.
- An inline icon takes its label's weight as well as its size; lead columns are 18 pt everywhere.
- System-drawn icons (menus, the iPhone's bar items and swipe actions) take only the symbol.
- "Abandon turn" keeps `xmark.circle`. The badge dot, `LLAStateDot`, the banner dots and the avatar
  dot stay outside the status family, and stay red.
- An inline icon beside an ink label is muted (asked, not answered).
- The step marks: pause bars for a waiting step, a slashed circle for declined (apart from
  unfinished), a bare ink "!" for a failed step. They were on every mockup; none was discussed.
- The step glyphs are the app's own eight drawings (mocked beside Apple's; the document's pick), and
  the table that maps a row to its glyph.
- The working ring grows from 6.5 pt to the disc's diameter, so every mark has one outline size.
- A failed background task and a connection that needs attention take the ink "!" disc; a connected
  connection and a finished task take the finished mark.
- The approval mark keeps its pulse, redrawn to start at the disc's edge so a filled disc does not
  hide it. It has not been seen moving.
- A failed step's title goes from red to ink, following the owner's "no red" for the failed mark.
- A background task the owner stopped draws the unfinished bar, not the finished check.
- The figure in a disc is a cut-out, not a painted colour. A plan row takes no glyph.
- A working thread's current step in the thread list is left to the sidebar design.
