# The Mac sidebar on one grid, and New thread as a button

Date: 2026-12-25. Follows `2026-12-25-mac-window-chrome-design.md` on the same branch.

## Why

The owner tried the new window by hand. It works, and three things looked wrong:

- The icons and edges do not sit on one grid. In the sidebar the tiles are 12 pt from each edge, the cards and rows 8 pt, and the top-row icons end about 18 pt in. The search starts 30 pt into the middle column while the title, transcript and composer start at 24 pt. The right panel's toggle ends about 17 pt from the edge while its title and tiles sit at 12 pt.
- New thread is an icon in the title bar. The owner wants it as a real button in the sidebar.
- The thread list carries a time on every row and the word "failed" for a background task. The owner wants titles on the left edge, the status mark on the right, and icons only.

## Goals

- One margin per column that every edge sits on: 12 pt in the two sides, 24 pt in the middle.
- New thread is a button above the tiles, with view options beside it.
- A row is its title on the left margin and its mark on the right margin. No time, no status words.
- A card's title starts where its text starts. No status mark, no time, no ×.

## Not goals

- The iPhone and iPad. Their list keeps its time, its left marks and its swipes. One exception is named under "The task marker".
- The sentences on a card ("Wants to run a command.", "The turn failed."). They say what the thread asks and stay.
- The tiles' labels, the popover's contents, the right panel's tiles.
- Any change to which side shows or how wide it is. `WindowColumns.resolve` is untouched.

## What would make this a failure

- A title, mark or icon that sits a few points off the margin in some state (selected, hovered, hidden sidebar, full screen, a scroll bar showing).
- New thread louder than a card that needs the owner.
- A card that can no longer be hidden, or a Hide that reads as an answer to the request.

## Approaches considered

For New thread, four were drawn in the visual companion (`.superpowers/brainstorm/50174-1798240415/content/new-thread-button-v3.html`):

- A, an ink button. The strongest thing in the column; it outweighs the cards under it.
- B, a quiet button in the tiles' fill, with view options left in the top row.
- C, an outlined field like the search.
- D, the quiet button with view options beside it, so the top row keeps only the sidebar toggle.

The owner chose D. It empties the top row down to the traffic lights and one toggle, which removes most of the alignment problem instead of tuning it.

For hiding a card: × at the top left (pushes the title in again), a × badge on the corner shown on hover, or a "Hide" button. The owner chose the button.

For where row titles start once marks end on the margin: flush to both margins with the highlight reaching past them (F), or titles kept in line with card titles (I). The owner chose F.

## The design

### The grid

- **Sides.** Every box and every bare glyph in the left and right columns sits on a 12 pt margin from the column's edges: New thread, view options, the tiles, the cards, headings, the empty line, the footer, the right panel's title, actions and tiles.
- **Glyph buttons.** A top-row button is still a 28 pt square target. Its visible glyph, not its square, ends on the margin. This applies to the sidebar's toggle, the right panel's toggle, and the middle row's toggles when a side is hidden.
- **Middle.** The search's left and right edges are the transcript column's edges: 24 pt in from each side of the middle, and no wider than the transcript's words (672 pt: its 720 pt column less the 24 pt margins), so the two share edges at every width. When a hidden side puts buttons in the middle's top row, the search gives up room to them as it does today and stays centred. (My call: this raises the search's widest from 600 to 672, and the palette that opens from it keeps the search's width.)
- **Traffic lights** are where the system puts them. Nothing moves them.

### New thread and view options

- A row directly under the sidebar's top row, on the margin: New thread filling the width, then a 6 pt gap, then view options as a 32 pt square. 8 pt below it, the tiles.
- Both are 32 pt high with the tiles' corner radius and the tiles' fill.
- **New thread:** a plus, "New thread" in ink, and ⌘N in muted mono at the right. It does what the top-row icon did. While no Mac can take a thread it is dimmed and its tooltip gives the reason, as today.
- **View options:** the same menu as today. While a filter narrows the list it shows the filled symbol in ink, as today.
- The sidebar's top row holds the traffic lights and the sidebar toggle, and nothing else.
- **Sidebar hidden:** the middle's top row holds the sidebar toggle and the search. There is no New thread button; ⌘N, the File menu and the search still start one. (My call; the owner did not choose between this and keeping a small icon.)
- Accessibility identifiers stay: `new-thread-toolbar` and `view-options`.

### Rows

- A row is its title, then at the right its task marker (if any), then its status mark.
- The title starts on the left margin. The mark's right edge is on the right margin. A thread with no mark has nothing at the right.
- The selected or hovered row's highlight reaches 8 pt past each margin, so the title and mark have room inside it.
- No time. The row's popover keeps whatever it shows today. What VoiceOver says for a row or a card is unchanged, so a card still speaks its state though it draws no mark.
- A project's heading follows the same two margins.

### Cards

- A card's box sits on the margins. Inside, the title starts at the card's padding, with the ask, the chip and the buttons under it on the same line.
- No status mark, no time, no ×. Being a card already says the thread needs the owner; the sentence and the buttons say why. (The owner saw it with and without the mark and dropped it.)
- A thread with a task marker (below) still shows it at the right of the title line, alone.
- **Hide:** a plain text button, muted, at the right end of the button row, on every card. It does what the × did: the card leaves the list and the thread is untouched. It is never held by the one-second answer hold, like Open. When the answer buttons leave no room, Hide goes on a line of its own, right-aligned. The "Hide card" accessibility action stays.
- A card that has already been answered keeps its face with its buttons disabled, as today; Hide stays enabled.

### The task marker

- A failed background task is the ▶ glyph alone in the danger colour. Running tasks are the ▶ glyph in the working colour with the count. No word.
- It sits before the status mark, 8 pt from it.
- What VoiceOver says is unchanged ("a background task failed", "2 background tasks running").
- This one change also applies on the iPhone and iPad, since the word was a leftover there too. (My call.)

### Carried from the review of the window work

- A divider ignores travel up to 5 pt, not 2, so a double click whose second click drifts still resets the width.
- The decision and gate records for the window say the owner's hand check passed on 2026-12-25.

## Left to the builder

- Which numbers in `SidebarMetrics.mac` carry the margins, and whether the Mac's row and card take new fields or a Mac-only layout. A number that differs between platforms goes in the metrics, never a second rule.
- How the card's chip width is recomputed now that the card is 8 pt narrower and has no ×; `CardContent.chipWrap` must still never cut a command.
- How the button row lays out Hide (the phone's `CardButtonRow` is not used on the Mac today).
- The tests and pictures: the margins should be pinned by rendered tests at the default width and at the narrowest and widest sidebar, with and without a scroll bar.
- The records: one new decision file for this design, taken with `Scripts/docs-index.sh --next` when the pull request opens; AGENTS.md's sidebar and window paragraphs updated to match.
