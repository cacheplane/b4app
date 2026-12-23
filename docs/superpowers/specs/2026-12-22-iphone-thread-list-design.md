# The iPhone's thread list: cards you answer from, counts that filter, and no title: design

Date: 2026-12-22. Redesigns the iPhone's (and iPad's) thread list after the Mac sidebar's design,
`docs/superpowers/specs/2026-12-20-sidebar-callouts-design.md`, called "the Mac design" below, as
built in D-341 to D-344. Where this document says "as on the Mac", those decisions are the rule.
Amends, on the phone, D-204 (the mark's place, the pulse, the shimmer, the fade), D-208 and D-218
(Shown, Collapsed and Hidden), D-303 (two-line rows) and D-307 (rows that are never stowed), and
extends D-036's exception (a card's neutral shadow) to the phone. The widget, notifications, the
tab strip and the thread itself are unchanged.

## Why

The Mac design ends: the iPhone's list "gets its own design afterwards, informed by this one."
Asked what the list is for when the phone comes out, the owner said: **"Answer what's asked."**
Today it cannot do that. A row says "Waiting for your approval"; the command, the question and the
buttons are all a tap away inside the thread.

## Goals

- Every ask is readable on the list, and answerable there when the whole decision is on the card.
- The same rules as the Mac, so the two lists never disagree about what needs the owner, what a
  card says or what it offers.
- More room for threads: the "Threads" title goes.

## Non-goals and anti-goals

- Not a new answering path. The card uses the relay the thread's own request card uses.
- No hub change and no new relayed method.
- Never an answer the owner did not mean: a card never offers Allow once for a command it does not
  show whole, and no button answers in the moment the list moves under a thumb.
- Not a second set of rules. If the phone needs a different number (a width, a type size), the
  number is a parameter of the Mac's rule, not a copy of it.

## Approaches

Three ways to answer from the list were drawn as working phones; the owner chose A.

| | Gives | Costs |
|---|---|---|
| **A. Cards in the list (chosen)** | Every ask on screen with its own buttons; the Mac's rule unchanged | Three asks fill a screen |
| B. A deck, one ask at a time | A fixed height, the list always in view | Asks hidden behind the front one; a new gesture |
| C. Rows, and a tray above "New thread" | Buttons under the thumb | The tray covers a third of the list; the full command is only in the tray |

The owner then asked for the "Threads" title to go ("it's unnecessary"), and approved the full
mockup.

**What the owner decided:** cards in the list; no title. **Carried from the Mac decisions, and shown
in the approved mockup:** counts that filter, with eased changes; plain one-line rows; every open
thread shown; collapsible projects; the hairline that laps, holds and barely breathes. **Shown as my
calls in the same mockup:** press and hold in place of the popover, drag left to hide, marks at the
front, one mark column.

## The screen, top to bottom

1. The navigation bar as today: the profile button leading, view options and search trailing. No
   title is drawn, large or inline, at any scroll position. The screen keeps the name "Threads"
   for VoiceOver and for the Back button's menu.
2. Notices, when there are any: the sync banner, the account notice, the list notice and the error
   line, as today, above the counts.
3. Three count tiles.
4. The list.
5. The "New thread" field at the bottom, as today.

The tiles and the list scroll together under the bar. "Connect your Mac" takes the list's place as
today, and the tiles' place with it.

### Alignment

At the default text size, on a 390 pt wide phone:

- Tiles and cards sit 16 pt from each side, the margin the profile button and the "New thread"
  field already use.
- Every mark, in a tile, a card or a row, is in a 14 pt slot whose leading edge is 28 pt from the
  screen's. Titles start 9 pt after the slot, so cards and rows share one title edge.
- Times end 28 pt from the trailing edge, in cards and rows alike.

Marks keep D-339's phone drawing and sizes (a 10.5 pt disc).

## Count tiles

As on the Mac (which threads each counts, one on at a time, press again for everything, ink when
on, a zero in `subtle`, the filter never stored, the empty lines), with the phone's sizes: 8 pt
apart, radius 14, 12 pt padding, the count 22 pt semibold, the label 12.5 pt, 14 pt above the
list. The filter stays on while a thread is opened and closed again.

## Cards

Which threads are cards, their order, what a card says and what it offers are the Mac's rules,
from the Mac's code (`SidebarLayout`, `CardContent`). What differs is the drawing:

- 16 pt from the sides, 10 pt apart, 12 pt padding, radius 18.
- Title 17 pt medium on one line; the ask 15 pt; the chip's command 13 pt mono; the directory,
  "and N more" and a project's name 13 pt or under; the waiting time 12.5 pt mono, in ink.
- Buttons are 44 pt high capsules that share the card's text width equally. A label is never cut:
  when any would not fit its share, the buttons stack, one to a line.
- **No ×.** A card is hidden by a swipe to the left, which shows one button, **Hide**; a full
  swipe hides it at once. Hide is also in the card's press-and-hold menu. Hiding answers nothing.
  The rules for when a hidden card comes back are the Mac's.
- Tapping a card anywhere else opens its thread.

**The chip's fit.** Allow once is offered only when the chip draws the whole command in at most
two lines, by the Mac's rule (`CardContent.chipWrap`), with the number of columns as a parameter.
The Mac keeps 24. On the phone the columns are what the card's real width holds at the current text
size, and never more than 32. So a narrow phone, an iPad's narrow column or large text turns a
borderline command into Review; it never cuts one that offers Allow once.

### Answering

- Allow once, Deny and a question's choices answer through the model's own `respond` and `answer`,
  which on the phone go through the relay, with the relay's existing limits and words.
- While an answer is out the card's buttons are disabled, the pressed one shows progress, and
  "Waiting for your Mac…" stands under them, as on the thread's own card. A refusal or a timeout
  takes that line's place and the buttons come back.
- **After the Mac accepts,** the card keeps its face with its buttons disabled until the thread's
  synced row moves on, then eases out. Today the phone clears the answer's state when the reply
  arrives, which can be before the row syncs; a second press in that gap must not be possible.
- If the row has not moved 10 seconds after an accepted answer, the card stays disabled and offers
  Open, which always works.
- **While the phone's own link is coming up**, which is the moment after every return to the app, a
  card shows its real buttons, disabled. They come alive when the link does, without the card
  changing its face or size. If the link is still down after 5 seconds, the list says "Connecting to
  the hub…" above the counts. This needs a rule of its own: today an unknown link counts as able to
  answer, and the list has no notice for it.
- When the Mac is offline or has left the hub, or the phone is not paired, no card can answer, so
  each offers Open. For the first two the list notice above already says why.
- An asynchronous question the owner already swiped away in its notification is not a card's ask,
  even before the Mac has taken the dismissal. The mirror's reads already leave it out; the brief
  uses the same read, and a dismissal makes the thread's stored brief old even though it leaves the
  thread's activity time alone.
- The one-second hold after any change to the list, or to what is above or below it, applies as on
  the Mac (D-343). It matters more here: the list moves under a thumb already on its way down. The
  sync banner reaches the shared code as an opaque view, so the app also passes the hold a value
  that changes whenever the banner appears, goes or changes its words.
- Open, Review and Answer open the thread and are never held.

### A failed thread

On a compact width the thread covers the list, so the card cannot leave from under the finger, and
the Mac's rule that a failed card is held while selected has nothing to protect. It does not apply
there: coming back from a failed thread, the owner finds a row. On an iPad showing both columns
the Mac's hold applies.

## Rows

Every other thread is one line, 44 pt tall, the whole width tappable:

`mark · title · task marker, when there is one · time`

- Title 17 pt in ink; medium when the thread needs the owner. No second line, no shimmer on a
  working title, no fading with age, and the approval mark does not pulse: the hairline is the
  list's only light. This is what the Mac's rows do.
- Time 12.5 pt mono in the Mac's compact form ("now", "4m", "2h", "3d", "5w"); none on a working
  row. The background tasks' marker sits before it, drawn as today.
- Swipes stay as today (Pin, Archive, Delete; Mark as Unread from the other side), as does the
  highlight on the selected thread's row.

## Arrangements

Both, in the Mac's order and from the same layout: cards; then "Needs you first" (blocked or failed
rows and finished, working, quiet) or "By environment" (a heading per project, cards naming theirs).
Gaps between sections are 16 pt. Archived rows follow after 24 pt when shown.

- A heading is 44 pt, 14 pt medium, muted, with a chevron. Tapping it collapses or opens the
  project; collapsed, it shows its roll-up at the trailing edge as on the Mac. Its long press
  ("New thread here") stays. Which projects are collapsed is remembered as today.
- **Shown, Collapsed and Hidden go.** Their items leave the view options and the phone stops
  reading the setting, so nothing reads it. The stowed row and Hidden's "N working" row are gone.
  The stored column stays in the coordinator, the hub and the mirror, unused, as `density` did
  after D-298.

## Press and hold

The phone's own long press takes the popover's place. Holding a row shows a preview and, below
it, the row's menu. It is the system's context menu with a preview, not a drawn one. A tap on
the row, not the hold, is what opens the thread.

**The preview** says what the Mac's popover says, from the same rule (`PopoverContent`): the mark
and the long time, the title, what the thread asks, does or last said, and the project and
connection label. The connection's label, not the runtime's name: the owner settled that on
2026-12-22. A preview cannot hold buttons, so there are none in it.

**The menu** is today's (Rename, Pin, Mark as Unread, Archive, Delete). For a row that needs the
owner, a hidden card's, the answers its card would offer come first, in a section of their own:
Allow once and Deny, or the choices. An answer is bound to the request it was drawn for; if that
request has gone, it says nothing and answers nothing else. **Answering from the menu brings the
hidden card back**, since the menu closes on the tap and a row has no place for the outcome: the
card shows "Waiting for your Mac…", then leaves as any answered card does, or shows the refusal.

Holding a card shows the menu with Hide first and no separate preview, since the card already says
it all.

The details (a working thread's step, the last reply's excerpt) are read from the phone's own copy
when the preview appears. Until they are there it shows the other lines, at a size that already has
room for them.

## The hairline

As on the Mac, on a radius-18 edge: the arrival's two laps, the hold, the breath, the shared clock,
the release on opening, and the strengths the owner approved. A row that arrives keeps its arrival
trace. While a thread covers the list, or the app is not in front, nothing is redrawn, and a card
that arrived meanwhile starts at the hold when the list comes back. The list stays mounted behind
the thread, so the edge has to be told; its visibility check exists only on the Mac. Under Reduce
Motion nothing slides, laps or breathes.

## Easing

What enters or leaves the list eases, as on the Mac: filtering, answering, hiding, archiving,
collapsing, a state change, a card growing when its brief arrives. The swipe actions need the
system's `List`, whose own insert and remove motion is acceptable if the Mac's exact durations
cannot be had inside it ("Suggested order" says what gives way). What is not acceptable is a jump,
or a card's contents overlapping while it changes height.

## The thread's brief on the phone

The phone's mirror answers `thread.brief` itself, from its own copy, with the same result the
coordinator gives: the pending requests, and with details the latest turn, its unfinished steps and
the last reply's excerpt, screened the same way. It is not relayed and changes nothing: it marks
nothing read and does not move the phone's relay watch off the open thread. The rule that picks the
unfinished steps is shared code, not a second version, and both sides are held to one fixture.

The model's brief store then runs on the phone as on the Mac, with two differences. It reads nothing
while a thread covers the list, and catches up when the list returns. And the Mac sends the phone
live request events only for the open thread, so for every other thread a brief is old when the
synced row changes: its activity time or its count of pending requests.

## iPad

The same list in the sidebar column. The numbers above are margins and type sizes, so they hold;
the chip's columns follow the narrower card. With both columns showing, cards and rows draw their
selection as on the Mac.

## Accessibility

- A card is one element that speaks its label and its ask, with its buttons, Hide and Open as
  named actions, under the same hold. A row that needs the owner does the same. As on the Mac.
- A tile is a button that speaks its count and label, and "selected" when on.
- Text sizes scale with Dynamic Type. At the accessibility sizes a title wraps to three lines, a
  card's buttons stack, and the three tiles stack as full-width lines.
- Nothing is reached only by a swipe or a long press: hiding and every menu item are also actions.

## What changes in code, tests and records

- `ListLayout` keeps only what `SidebarLayout` uses (groups, ranks, the archived order). The rest,
  with `ThreadRowContent`, the two-line metrics, the stowed row, the quiet fade and the working
  shimmer, is deleted once nothing draws it, including the unused Mac branches D-341 left behind.
- `SidebarLayout`, `CardContent`, `PopoverContent`, the answer hold and the hairline are used by
  both platforms; their numbers that differ become per-platform metrics.
- The iOS layout tests find the list by its drawn title today. They find it by the tiles instead,
  and gain: no title drawn, the shared mark and title edges, a card's 44 pt buttons, hiding by
  swipe, folding a project, the press-and-hold menu, and the largest text size. A card is one
  accessibility element, so its buttons' frames come from a probe in the layout harness.
- Tests for the mirror's brief against the shared fixture, for the chip's columns, and for a card
  staying disabled between an accepted answer and its synced row, for its buttons while the link
  comes up, and for a refusal after an answer from the menu.
- Looked at in the Simulator's fixture app, light and dark, and once on the owner's phone with a
  real approval relayed to the Mac.

## Suggested order

1. The shape: no title, tiles, cards with their fallback line and Open, one-line rows, both
   arrangements, the setting gone, the hairline.
2. The mirror's brief, a card's real ask, and answering through the relay.
3. Press and hold.

Before the first, a short throwaway check on the Simulator that three things work inside a `List`: a
card's shadow is not clipped by its row, the edge can breathe without redrawing the list, and a card
can change height smoothly. The list stays a `List` either way, because the swipes matter more than
any of the three. What gives way, in this order: a card's eased growth (its new contents fade in at
the final height), then its shadow. If the edge cannot breathe there, stop and bring it to the
owner: that is the feature they asked for. Before the third, that a context menu's preview can fill
in details after it appears.

## Left to the builder

- How the title is kept for VoiceOver and Back while never drawn.
- The exact motion inside `List`, within "Easing".
- The Hide swipe's colour and symbol, from the app's own symbols.
- How the card's width becomes the chip's columns without a second layout pass showing.

## Accepted consequences

- A hidden card is remembered in memory, as on the Mac. iOS ends apps in the background more often,
  so a hidden card can come back sooner than it would on the Mac.
- What a card says is as fresh as the phone's last sync. An answer to a request already settled
  elsewhere is refused as stale and says nothing; the card leaves when the row syncs.
- With several asks waiting, the rest of the list is a scroll away. The counts are the shortcut.
