# The Mac sidebar: callouts, counts that filter, plain rows and a popover: design

Date: 2026-12-20. Redesigns the Mac's thread list. Amends D-204 (the row, the arrival trace, the
approve pulse on the Mac), D-208 and D-218 (the setting for threads that do not need you, on the
Mac), D-298 and D-303 (row sizes on the Mac) and D-307 (where a row's task marker sits, and the
rows that were never stowed). Adds one recorded exception to D-036 (a neutral shadow under a card
and under the popover). Uses the status marks of D-339 as they are. The iPhone's thread list is
not changed by this design; it gets its own design afterwards, informed by this one.

## Why

The owner opened a design session for the Mac sidebar: "What do developers want to know and see?
... think like Apple designers and aim for minimalism, intuitive design yet powerful." Research
(`reports/Agent sidebar design research.md`, not committed) found that developers ask a thread
list three things, in this order: which one needs me, which is which, what finished. Everything
else (diff, branch, model, cost) they ask after opening a thread.

The first reading of that research was that the sidebar should say less. The owner corrected it:
"It doesn't feel like too much today. It feels like we have the opportunity to expand the sidebar
to better communicate the current state / status / if the user needs to do something. I think we
can also continue to refine the UI to be more polished."

Today a thread that needs the owner says so with a mark and a fixed phrase ("Waiting for your
approval"). It does not say what it is asking, and the owner cannot answer without opening it. A
working thread says "Working" and not what it is doing. Threads where nothing is waiting are drawn
small, muted and fading with age, and a setting can collapse or hide them.

Three directions were mocked beside today's sidebar, in both arrangements, and the owner chose
and refined one over six rounds. Their decisions, in their words:

- "Projects should be collapsible. Let's do B + C." (B: a thread blocked on the owner becomes a
  card with the ask and its answer buttons. C: three counts at the top, one-line rows, and a peek
  on hover.)
- The glow they liked from before is the arrival trace, and: "What if we keep the glow going until
  you interact or dismiss those that need attention?" Then: "laps, then holds and transitions to a
  _very_ subtle breathes".
- Several callouts at once: "All open I think."
- "It would be cool if the cards at the top were quick filters. The filtering / show and hide of
  the items should be animated smoothly in and out."
- The threads at the bottom: "consider removing the 'hidden' nature of them", then "keep them
  plain and design a popover as well."
- The glow's style: "hairline, and even more subtle", with research into how Apple composes a
  smooth border with a very subtle shadow (`reports/Apple hairline borders and shadows.md`, not
  committed). Of the resulting mockup: "mock up looks good."

The last mockup the owner approved is `sidebar-hairline.html` in the brainstorm's working folder
(not committed). This document is the record; where the mockup and this document differ, this
document is right, and "Calls made here that the owner has not seen" lists every such place.

## Goals

- A thread blocked on the owner says what it is asking, in the list, and can be answered there
  when the answer is a simple one.
- The whole workspace reads at a glance: how many need the owner, how many are working, how many
  finished.
- One click narrows the list to one of those three, and one more brings everything back.
- Every other thread is one plain line, and every thread can show what it is asking, doing or
  last said without being opened.
- The one light in the list is a hairline on a card's edge. It marks an arrival, then stays, very
  quietly, until the owner has dealt with the card.
- Nothing appears or disappears abruptly.

## Non-goals

- The iPhone's thread list, the widget and notifications. They keep today's rows and rules.
- A thread's states, their order, the badge and what notifies (D-204, D-259). Unchanged.
- Retrying a failed turn, and saying why it failed. The app has no retry action and stores no
  failure reason today (the thread itself says only "Turn failed."); a failed thread's card says
  that and opens the thread (see "What a card offers").
- Keyboard focus and arrow-key navigation in the sidebar. The list takes no keyboard focus today,
  and giving it one is its own piece of work.
- Branch, diff, pull request, model, tokens or cost in the list.
- Syncing the filter, a collapsed project or a dismissed card between devices.
- The transcript, the composer, the top bar's controls and the footer.
- The roles and vocabulary for Apple's symbols
  (`docs/superpowers/plans/2026-12-20-symbol-roles-and-vocabulary.md`), which is separate work.

## Anti-goals

- The list approves something the owner could not read in full.
- A second moving thing competes with the hairline: no pulse on a mark and no shimmer on a title
  in the Mac's list.
- The light never ends for a thread the owner has already looked at.
- Cards push the rest of the list around while the owner is reading it, other than when a thread
  really starts or stops needing them.
- The popover opens by itself, or covers the list.

## Approaches

**The look.** Four were drawn on the same threads, each in both arrangements:

- **Today.** Two-line rows that need the owner, tiny rows for the rest.
- **A, the row speaks.** Line two says what the thread is asking or doing in its own words; same
  row height as today. Cheapest, and the list keeps its shape, but a long question is cut to one
  line and nothing can be answered in place.
- **B, callouts.** A blocked thread is a card with the ask and its buttons. The most direct, and
  the tallest.
- **C, glance and peek.** Counts at the top, one-line rows, and a peek on hover that holds the ask
  and its buttons. The calmest, but what a thread asks is hidden until hovered.

The owner chose **B + C**: cards for what is blocked, counts above, one-line rows and a popover
for everything else. Then, for several cards at once, **all open** over "one open, the rest
one-line" and "stacked"; for the glow, **laps, holds, then a very subtle breath** over "keeps
lapping"; and for its style, **a hairline** over a radiant bloom.

**Where the new words come from.** The list knows a thread's state, counts and last activity
time. It does not know the request's text or choices, a working thread's current step, or the
last reply. Two ways to tell it:

- **Widen what every row carries.** Add those to `ThreadActivity`, which is computed on every read
  of the list in the coordinator's SQL, with the same query in the phone's mirror and a shared
  fixture binding both. One source, nothing to fetch, but three stores change for words that only
  a few threads show at a time, and they are recomputed for every thread on every list event.
- **A brief per thread, read when it is needed.** A new small read returns one thread's brief:
  its pending requests, its newest unfinished step, an excerpt of its last reply and a failed
  turn's reason. The Mac reads it for a thread when that thread becomes blocked and when its
  popover opens. Nothing about the list's own read changes.

This design takes **the brief**. The owner left the how to the builder; this is the builder's
call, made here: the list's read is already the hot path, the words are needed for a handful of
threads at a time, and the phone can serve the same read from its mirror later without a second
query to keep in step. Its cost is that a card can appear a moment before its words do, which
"Callouts" below handles.

## The sidebar, top to bottom

The sidebar stays 240 pt wide, with rows and cards filling x 8 to 232. From the top:

1. The top bar, unchanged.
2. Three count tiles.
3. The list, which scrolls as one: callouts first, then rows, in the chosen arrangement.
4. The footer, unchanged.

The Mac's list no longer reads the setting for threads that do not need you (`quietThreads`:
Shown, Collapsed, Hidden). Its control leaves the Mac's view options. The setting stays in the
synced row and the iPhone keeps reading it. On the Mac the stowed-threads row, the pinned "N
working" row and the rule that a thread with background tasks is never stowed have nothing left to
do and are not drawn.

## Which threads need the owner

One rule decides the "Need you" count, which threads are cards, and which rows are drawn with
emphasis. A thread **needs the owner** when its state is:

- approve or reply; or
- failed, and the owner has not read the failure (its latest turn is not the turn the owner last
  read, which is the badge's own rule for a failed thread).

A thread stays in the failed state after it is read, until a new turn or archiving. Such a thread
does not need the owner: it is an ordinary row with the failed mark, in the place failed rows go,
and no tile counts it.

## Count tiles

Three tiles in one row, equal width, 6 pt apart, 12 pt from the sidebar's sides, 12 pt above the
list:

| Tile | Counts threads whose state is | Mark on the tile |
|---|---|---|
| Need you | one that needs the owner (above) | the approval mark |
| Working | working | the working mark |
| Finished | finished | the finished mark |

- A tile shows its mark and its count on one line (the count 18 pt semibold, tabular) and its
  label under it (10.5 pt, muted). Radius 10, fill `surfaceRaised`. A count of zero is drawn in
  `subtle`.
- A tile is a toggle. Pressing it shows only its threads, and pressing it again shows everything.
  Pressing a second tile turns the first off, so at most one is on. The pressed tile fills with
  ink and its text takes the sidebar's surface colour. A tile with a count of zero can still be
  pressed.
- "Need you" counts threads, so the number is always the number of cards and rows its filter
  shows. It is close to the badge's rule (`Attention.countsTowardBadge`) and not the same: it
  counts a thread that waits for the owner with no request, which the badge leaves out, and it
  does not count finished threads, which have their own tile. The badge is unchanged.
- Counts never include archived threads.
- The filter belongs to the window and is not stored: a new window, and a relaunch, show
  everything.
- A filter changes only what the list shows. The selected thread stays open in the detail column
  even when the filter hides its row.
- With nothing to show, the list reads "Nothing needs you.", "Nothing is working." or "Nothing has
  finished." in `subtle`, centred, 12 pt. With no threads at all it reads as it does today.
- Changing the filter is the owner's own action: it never starts an arrival (see "The hairline").

## Callouts

A thread that needs the owner is drawn as a card, unless the owner dismissed its card. Cards come
first in the list in both arrangements, most urgent first in the order the
states already have (`Attention.ordered`).

### What a card shows

- Under "By project", a first line naming the project (10.5 pt, `subtle`).
- A header: the thread's mark, its title (13 pt medium, one line), how long it has waited (see
  "Times"), and a dismiss button (a small ×).
- The ask, in up to three lines (11.5 pt, muted), taken from the thread's brief:

  | The thread | The ask |
  |---|---|
  | Waits on a command approval | The agent's stated reason when it gave one, else "Wants to run a command."; the command in a chip; and under it "in" and the working directory |
  | Waits on a file-change approval | "Wants to change" and the path, or "N files" |
  | Waits on a tool permission | "Wants to use" and the tool's name |
  | Asks a question | The question's text (its first question, when it asks several) |
  | Waits for the owner with no request | "Waiting for your reply." |
  | Failed | "The turn failed." |
  | Any other request | The request's own detail text, else "Needs your attention." |

- The chip is one or two lines of the command in the mono face (10.5 pt) on `surface`, radius 6.
  The directory line is one line in `subtle`, cut at its head so the end of the path shows.
- The buttons (see next section).

A thread with several pending requests shows the oldest, and after the ask a line "and N more" in
`subtle`.

Until the thread's brief has arrived, the card shows its header and one line of ask from what the
list already knows, the same words as today's row ("Waiting for your approval", "Has a question
for you", "Failed"), with a single "Open" button. When the brief arrives the card eases to its
full height. If the brief cannot be read, the card stays in that form.

### What a card offers

The list answers only when the whole of what the owner is deciding is in the card.

| The thread | Buttons, primary first |
|---|---|
| A command approval whose command fits the chip's two lines without being cut, and that the app can answer | **Allow once**, Deny |
| Any other approval (a longer command, a file change, a tool permission, a prompt with its own list of decisions, one the app cannot answer) | **Review**, Deny |
| One question with two or three plain choices, each short enough to be a button | The choices, none primary |
| Any other question (several questions, more than three choices, pick-several, free text, a secret) | **Answer** |
| No request, or failed | **Open** |

- **Allow once** and **Deny** send the same answers as the open thread's request card. "Allow for
  session" and "Always allow" are offered only in the thread.
- **Deny** on a prompt that has expired follows the thread's own rule for it (it reads "Abandon
  request" there). In the card such a prompt offers **Review** only.
- **Review**, **Answer** and **Open** open the thread, exactly as clicking the card does.
- A choice button answers the question with that choice. For one of Codex's asynchronous
  questions that sends the choice as a message, as the thread's own card does (D-317).
- The card's × is "hide this card", never "decline". It answers nothing. Declining one of Codex's
  asynchronous questions stays in the thread.
- While an answer is being sent the card's buttons are disabled and the pressed one shows the
  system's small progress indicator. If the answer is refused, the buttons come back and the card
  shows the refusal's words in one line under them. The Mac keeps no such per-request state for
  its own answers today (a refusal goes to the window's error line); this design adds it, for the
  card and the popover, and a refusal shown there is not also sent to the window's error line.
  Whether the thread's own request card adopts it is the builder's choice.
- A thread that cannot be answered right now (its Mac-side runtime is gone, the request has no
  routing identity) offers **Open** only.

Clicking anywhere else on a card selects and opens its thread, as clicking a row does. The card
for the selected thread is drawn selected (see "Left to the builder").

Opening a failed thread reads its failure, so it stops needing the owner the moment its card is
clicked. So that the card does not leave from under the pointer, the selected thread keeps the
card it had when it was selected, drawn at rest, until the selection moves away; then it eases
into a row. This is the only case where a card outlives the rule above. In every other case cards
follow the thread's real state, selected or not: answering a selected thread, in the card or in
the thread, eases its card out. Rows keep today's hold (D-208): the selected thread's row stays
where its most urgent state since it was selected puts it.

### When a card leaves, and when it comes back

- **Answered, or no longer blocked.** The thread's state changes and the card eases out; its row
  appears where its new state puts it.
- **Dismissed.** The card eases out and the thread is drawn as a row in its place in the list. The
  row keeps its mark, a medium title and its waiting time in ink. Its popover has the same ask and
  buttons the card had.
- A dismissal is remembered for the thread until something new happens in it: the same rule, and
  the same in-memory lifetime, as "acknowledged" today (`isAcknowledged`: remembered against the
  thread's last activity time, forgotten on relaunch). New activity in a still-blocked thread, a
  new request for instance, brings the card back.

## Rows

Every thread that is not a card is one line, 30 pt tall, radius 8, with the same hover and
selection fills as today:

`mark (12 pt slot) · 8 pt · title · 8 pt · task marker, when there is one · time`

- **Title:** 13 pt, in ink, one line. Medium weight when the thread needs the owner; regular
  otherwise. No shimmer on a working title, and no fading with age.
- **Mark:** the state's mark from D-339, with nothing drawn for a quiet thread. The slot is kept
  for every row, so titles share one leading edge. The approval mark does not pulse in the Mac's
  list.
- **Time:** see "Times". Mono, 10.5 pt, `subtle`; in ink when the thread needs the owner.
- **Task marker:** the background tasks' marker (the running count, or "failed"; D-307) keeps its
  drawing and sits before the time.
- The context menu is unchanged (Rename, Pin, Mark as Unread, Archive, Delete).
- Pinned threads sort first within their state, as today.

There is no second line, so the status phrase (`reasonLine`) is not drawn in the Mac's list. It is
still what VoiceOver speaks for a row, and it is the popover's first line.

### Times

One compact form everywhere in the list: "now" under a minute, then "4m", "2h", "3d", "5w".

| State | The time shown | Popover's first line |
|---|---|---|
| approve, reply | Since the thread's last activity, which is when it began waiting | "Waiting 4 min" |
| failed | Since the failure | "Failed 20 min ago" |
| finished | Since the reply | "Replied 1 hr ago" |
| working | None on the row | "Working for 6 min", measured from the start of the thread's latest turn (also when that turn has ended and its agents are still running) |
| quiet | Since the last activity | "Last active 2 days ago" |

Rows and cards already redraw each minute; that is enough.

## Arrangements

### Needs you first

1. Cards.
2. 8 pt.
3. Rows whose state is approve, reply or failed (a dismissed card, or a failure already read),
   then finished.
4. 14 pt.
5. Working rows.
6. 14 pt.
7. Quiet rows, most recently active first.

A gap is drawn only between two sections that both have something in them. The archived block,
when Show archived is on, follows as today and is hidden while a filter is on.

### By project

1. Cards, each naming its project.
2. 8 pt.
3. A heading per project, in today's order (by name, "No folder" last; the order never moves with
   the threads' states, D-208), 6 pt above each. Under it, that project's rows, most urgent state
   first.

- A heading is 28 pt: the project's name (12 pt medium, muted) and a chevron. Clicking it
  collapses or opens the project. The hover buttons it has today (new thread, edit) stay.
- A collapsed project shows, at its trailing edge, the mark of its most urgent thread that is not
  quiet and is not drawn as a card, with that thread's waiting time before the mark when it
  needs the owner.
- A project whose threads are all drawn as cards, or are all hidden by the filter, has no heading.
- Which projects are collapsed is remembered as it is today: per window, on this device
  (`collapsedEnvironments`).

## The popover

Every row has one. Cards do not: a card already shows what the popover would.

**What it shows**, top to bottom, 256 pt wide:

1. The state's mark and the line from "Times".
2. The title (13 pt semibold, up to two lines).
3. What the thread is asking, doing or last said, up to four lines (12 pt, muted):
   - a thread that needs the owner: the ask, as on a card, with the command chip and directory
     when there are any;
   - working: what the thread's own activity line says it is doing, in the same words, else
     "Working";
   - failed and read: "The turn failed.";
   - finished, quiet: an excerpt of the last reply's text, else "No messages yet".
4. The project and the agent ("hub · Codex"), 11 pt, `subtle`.
5. Buttons: for a thread that needs the owner, the card's buttons; for working, none; for every
   other thread, **Archive**.

**How it opens and closes:**

- Resting the pointer on a row for half a second opens its popover beside the sidebar, its arrow
  pointing at the row. While one is open, moving to another row moves it there at once.
- It stays while the pointer is over the row or over the popover, so its buttons can be reached.
  It closes when the pointer leaves both, on a click on the row, when the list scrolls, and when
  the window stops being key.
- It never opens by itself, and never for the selected thread, since that thread is already open
  beside it.
- It is opened by the pointer only. The sidebar takes no keyboard focus today (see "Non-goals"),
  so there is no key for it; VoiceOver reaches the same content and buttons through the row (see
  "Accessibility").
- The words come from the thread's brief, read when the popover opens. Until it arrives the
  popover shows lines 1, 2 and 4 and keeps its place; line 3 fades in.
- Archive from the popover closes it and the row eases out.

## The hairline

The only light in the list. It is drawn on cards, and, for an arrival that is not a card, on a
row as it is today.

### A card's edge

One continuous-corner rounded rectangle, radius 10, is the card's fill, its line and the path the
light travels.

| | Light appearance | Dark appearance |
|---|---|---|
| Fill | `bg` on the sidebar's `surface` | one step brighter than `surface` |
| Line at rest | one device pixel, inset, the system separator's strength (about 10% black) | the same at about 10% white |
| Line while the card asks for attention | the same line in ink at 32% | ink at 37% |
| Shadow at rest | black 6%, radius 0.5, y 0.5, and black 4%, radius 4, y 2 | none; a faint top rim at most |
| Shadow while it asks for attention | adds black 10%, radius 5 | adds a soft 8% light, radius 4.5 |

These are the strengths of the mockup the owner approved (its "Subtle" setting). The research's
recipe starts lower (ink at 18%); the builder may tune the line between 18% and 32% on screen, and
must not go above it.

The shadow is neutral, static apart from the breath, and stays inside the 8 pt gutter each side of
a card. It is the one new exception to D-036's "no shadows", with the popover's own.

### The sequence

A card **asks for attention** while its thread is not acknowledged (`isAcknowledged`, as today:
the owner has opened the thread since its last activity, or it is the open thread on screen).

1. **Arrival** (only when the thread has just become blocked, by the arrival rules below): the
   card slides up 12 pt over 0.5 s while the line fades up; a point of light, one pixel wide and
   12% of the edge long with a fading tail, laps the edge twice in 3.5 s at constant speed, fading
   in and out over 0.45 s.
2. **Hold:** the line and the shadow stay at their attention strength. Nothing moves.
3. **Breath:** from 8 s after the card appeared, the line's and the shadow's strength fall and
   return by 18%, once every 6 s, easing in over the first 6 s. Every card breathes on one clock,
   so they rise and fall together.
4. **Until** the owner opens the thread (a click on the card does), answers from the card, or
   dismisses the card. On opening, the line and shadow ease back to rest over 0.45 s and the card
   stays. A card whose thread is acknowledged is drawn at rest.

A card that is on screen without having arrived (the first load after launch, a filter change, a
card brought back) skips step 1 and starts at the hold.

### Arrival rules

`ArrivalTracker`'s rules stay: an arrival is a thread entering approve, reply, failed or finished;
never on the first load, never from the owner's own action (which now includes pressing a tile,
answering from a card and dismissing a card); and only one light laps at a time, the most urgent
when several arrive together. A card that arrives while another is lapping slides in and goes
straight to the hold.

A thread that arrives as a row (finished, or blocked with its card dismissed) keeps today's
arrival trace on its row: the lap, then the hairline fading out by 10 s. A row never holds or
breathes.

### Reduce Motion and cost

- Under Reduce Motion: no slide, no lap, no breath. A card that asks for attention holds its line
  and shadow; that is the same picture as the breath's high point, so nothing else is needed.
- The breath changes opacity only. It must not keep a 60-frames-a-second loop running for as long
  as a card waits: redraw it at about 12 frames a second, and not at all while the window is not
  visible.

## Easing in and out

Everything that enters or leaves the list eases: a card, a row, a heading, a gap, the empty line.
Height goes over 0.32 s and opacity over 0.24 s, with one curve (ease-out). The same motion covers
filtering, answering, dismissing, archiving, collapsing a project, a thread changing state, and a
card growing when its brief arrives.

- Under Reduce Motion, changes cross-fade in place over 0.2 s with no height animation.
- The first drawing of a window is not animated.
- A thread that changes state moves by leaving its old place and entering its new one; it does not
  fly between them.

## A thread's brief

A new read, served by the coordinator (and later by the phone's mirror, for the iPhone's design).
For one thread it returns:

- its pending requests, oldest first: each with its id, kind, creation time and the payload the
  thread's own request card already reads, plus what is needed to answer it (the routing
  identity);
- for a working thread, its latest turn (with its start time) and that turn's unfinished steps
  with the items under them: what the activity line's own code needs to word what the thread is
  doing, an agent's row included. The popover runs that code; the coordinator does not word it;
- an excerpt of the latest reply's text, at most 280 characters, made the way session import makes
  its preview excerpts (`PreviewText`).

Rules:

- The Mac reads a thread's brief when the thread becomes blocked, when a request opens or resolves
  in it, when its last activity time changes while it is blocked, and when its popover opens.
  Briefs of threads that are neither blocked nor showing a popover are dropped.
- A brief holds what the thread itself shows when opened: nothing new is exposed. A secret
  question's answer is never part of it, and such a question is one the list does not answer.
- Answers from a card or popover go through the same model methods and the same command as the
  thread's own request card, naming the request's own thread, and are refused the same ways.
- The model's rule that the table of routing identities holds no payloads stays: briefs live in
  their own store, beside it.

## Accessibility

- A tile is a toggle button: "Need you, 3, shows only these threads", with its on state.
- A card is one element with the thread's spoken label as today, then the ask; its buttons are its
  actions, and "Hide card" is one of them. The dismiss × is not a separate stop.
- A row speaks as it does today (title, then the status phrase). It has a "Show details" action
  that opens its popover, and the popover's buttons are also the row's own actions (Archive, or
  the answers for a thread that needs the owner), so nothing in the popover needs the pointer.
- The marks keep D-339's spoken labels. The hairline, the shadow and the light are decoration.
- Everything grows with the text size where the Mac allows it; the row's 30 pt and the card's
  paddings are for the default size.

## What changes in tests and records

- `ListLayout` gains the filter, the sections of both arrangements as this document orders them,
  which threads are cards, the tile counts and a collapsed project's roll-up, all as pure results
  the views only draw, with tests for each. Its Collapsed and Hidden handling stays for the
  iPhone.
- The rules for a card's ask and buttons are a pure function of a brief, tested case by case
  against the two tables above, including every case that must fall back to Review, Answer or
  Open.
- The hairline's sequence is a pure function of time, as `ArrivalTrace` is, with tests for the
  hold, the breath's depth and period, the shared clock, and Reduce Motion.
- The brief's read has coordinator tests against the fake runtimes, and a fixture file that the
  phone's mirror will be held to later.
- Captures of both arrangements, light and dark, with cards, a filter on, a collapsed project and
  an open popover.
- The gate includes running the Mac app against a scratch data folder (`B4APP_DATA_DIR`,
  `B4APP_RUNTIME_DIR`) with the fake runtimes, and looking at: an arrival's lap, the hold and the
  breath; answering from a card, and a refused answer; dismissing; a failed card read and left;
  each filter; collapsing; the popover; Reduce Motion; and both appearances. A capture is not a
  substitute for this.
- A decision record, numbered when the pull request opens, that amends the decisions named at the
  top and records the shadow as an exception to D-036. `docs/milestones.md` and `AGENTS.md`'s
  Layout section are brought up to date.

## Left to the builder

- How the views are split, and whether the Mac's row and card are new views or branches of
  `ThreadRow` and `ThreadRowContent`, so long as the iPhone's list draws exactly as it does now.
- How the selected thread's card shows selection. It must read as selected in both appearances
  and stay distinct from a card that asks for attention; the selection fill on the card's header
  line is a reasonable start.
- The popover's mechanism (the system popover or a drawn one), so long as it behaves as written,
  casts the shadow the mockup shows and never covers the list.
- The hairline's exact strength within the band given, and the breath's curve, settled on screen.
- Whether the brief is one command or two, its name, and how the Mac batches reads when several
  threads become blocked at once.
- How this is cut into plans. A natural order: the list's logic and plain rows with tiles and
  filters; the brief; cards with answering and the hairline; the popover.

## Calls made here that the owner has not seen

Each is the builder's call, made while writing this up. Any can be changed before the plan.

1. **No Retry, and no failure reason.** The mockups showed a failed card saying "Rate limit
   reached" with a Retry button. The app has no retry action and does not store why a turn
   failed; each is its own piece of work in the runtimes and the stores. A failed card says "The
   turn failed." and offers Open.
2. **A failure you have read stops being a card.** A thread stays failed until its next turn, so
   without this every old failure would be a card, and count under Need you, for good. Once read
   it is a plain row with the failed mark. The card stays while that thread is selected, so it
   does not vanish under the click.
3. **The list answers only what it shows in full.** Allow once appears only for a command that
   fits the card uncut. Longer commands, file changes and tool permissions offer Review, which
   opens the thread. "Allow for session" and "Always allow" stay in the thread. The card also
   shows the working directory and the agent's reason, as the thread's card does. The mockups
   showed "Approve / Deny" on every approval.
4. **Questions:** only a single question with two or three short choices is answered in the list;
   anything else offers Answer, which opens the thread.
5. **× hides, it never declines**, including for Codex's asynchronous questions.
6. **The setting for threads that do not need you leaves the Mac** (the iPhone keeps it), since
   plain rows have nothing to collapse. Archive is how old threads are cleared, and it is one
   click away in the popover.
7. **A working row shows no time**; "Working for 6 min" is in its popover. The list does not know
   when a turn started, and the moving mark already says "now".
8. **"Need you" is not the badge's number.** It counts every thread drawn as a card or as a
   dismissed card's row, so the tile's number equals what its filter shows.
9. **The filter, dismissed cards and collapsed projects are per window or in memory**, never
   synced.
10. **No pulse on the approval mark and no shimmer on working titles in the Mac's list.** Every
   mockup after the first drew it this way.
11. **A row that arrives (a finished thread) keeps today's lap and fade.** Only cards hold and
    breathe.
12. **The popover opens after half a second of hover, by the pointer only**, and not for the
    selected thread. The sidebar has no keyboard focus today; adding it is left out.
13. **Where the words come from:** a brief read per thread when needed, not a wider list read.
14. **The hairline starts at the approved mockup's strength (ink at 32%)**, above the research's
    18%, tunable down on screen.
15. **Cards scroll with the list and have no cap.** With many blocked threads the cards can fill
    the sidebar; the Need you tile and the scroll are the way through.
16. **A card's answer shows its own progress and refusal**, which the Mac does not do for its own
    answers today.
