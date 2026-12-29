# The lit edge: design

Date: 2026-12-28. Status: approved by the owner on 2026-12-28. The outline of a card that waits for the owner, in
the Mac's sidebar, the iPhone's and iPad's thread list, and the Mac's open thread.

"The owner decided" marks what the owner chose from mockups. "My call" marks what they have not been asked about.
The mockup is `2026-12-28-lit-edge/lit-edge.html`; open it in a browser and choose "Soft glow".

## Why

The owner brought the Polaris design as a reference for improving b4app. Asked whether the point was mood or
noticing what needs them, they said both. They chose, in turn:

- light only on the cards that need them, over a light behind the whole window and over the full Polaris look;
- gradients, but not Polaris's: "it's too close to polaris";
- the gradient in the outline only, "leaving the cards plain", over a filled card and a two-colour card;
- a **soft glow**, over a hairline with no glow and over a bright one.

Today the outline is neutral ink, so a question and a failure look alike, and the arriving light, the one moment
that catches the eye, disappears when it is done.

## Goals

- A card that waits is noticed from the corner of the eye, and says whether it is a question or a failure
  before a word is read.
- The app has a colour and a light of its own. When nothing waits, no card or thread is lit. (The owner has since
  chosen a neutral horizon for the new-thread screen, which gets a design of its own. Blue and red light still
  only ever mean that something waits or has failed.)
- Reading beside a lit card stays comfortable, for hours.

## Non-goals

- Glass, a tinted window, coloured fills or gradient buttons.
- The faint grey gradient the mockups put on tiles, the field and the selected row. The owner has not said they
  want it. It would be a change of its own.
- The iPhone's open thread, whose requests keep today's look, and the widget, the popover and the palette.
- Any change to which threads are cards, what a card says, or when an answer can be pressed.

## Anti-goals

- A glow on a card or in a thread when nothing waits.
- Colour as the only sign of a state. The mark and the words stay.
- A glow over text, over a button, or over another card.

## Approaches

| | Gives | Costs |
|---|---|---|
| **A. Grow the edge the app has (my pick)** | `CalloutEdge` already has the timing, the breath, Reduce Motion, and the rules for when to stop drawing. The card in the thread takes the same drawing | The drawing must learn a gradient, a colour and a glow, and be used outside the list |
| B. A new edge beside the old one | Nothing existing is touched | Two clocks and two sets of rules for one light, which will drift apart |
| C. The system's Liquid Glass, tinted | Little drawing of our own | The system decides where the light falls, so it cannot settle along the top or carry the laps; and D-036 keeps glass off the Mac |

The owner has not been asked to choose here. They choose the look, and only A builds it without a second set of
rules.

## The look

The card's fill, corners, padding and text stay as they are.

**Colour.** Blue: it needs you. Red: it failed. Two colours per state, a bright one for the highlight and a deep
one for the line:

| | Highlight, dark | Line, dark | Highlight, light | Line, light |
|---|---|---|---|---|
| Needs you | `#C4D4FF` | `#3F66F6` | `#6F93FF` | `#1746CF` |
| Failed | `#FFC9B0` | `#E04C31` | `#FF9670` | `#B8371D` |

These are new tokens in `LLA.Palette`. The accent and the danger colour do not change.

**The line.** 1 pt, inside the card's edge, over today's faint rest line. Light falls from above:

- full strength at the top, 38% halfway down, 14% at the bottom;
- a highlight on the top edge, brightest 24% of the way across, gone by about half the card's width from there.

**The spill.** The same light, blurred, outside the card only: half strength in dark, about 30% in light. It
reaches about 12 pt at the top and almost nothing at the bottom. It replaces today's neutral attention shadow.
The faint shadows a card has at rest in light stay.

The gaps between cards are 6 pt on the Mac and 10 pt on the phone, less than the spill. So it is drawn behind
every card, and a neighbour covers it. Nor may the list or a phone row cut it off in a straight line.

The mockup is a browser's drawing. These numbers are the start; the builder tunes them on screen in the real
app, in both appearances, against the mockup.

## The motion

The timing is today's (D-341). What changes is that the light stays.

1. **Arrives.** The card slides up 12 pt over 0.5 s while a point of light, now in the state's highlight
   colour, laps the edge twice in 3.5 s. The coloured line is not up yet. One card laps at a time, by today's
   rules.
2. **Settles.** The second lap ends at the top left. From 2.9 s, over 0.8 s, the line and the spill come up and
   the highlight widens from there along the top, so the light that travelled is the light that stays.
3. **Holds.** Nothing moves.
4. **Breathes.** From 8 s, line and spill dim by 18% and return, every 6 s, on the clock all cards share.
5. **Leaves.** When the thread is opened or its card is answered, the light fades over 0.45 s to the rest line.

A card that did not arrive (first load, a filter change, a card brought back) starts with the light coming up
over 0.5 s.

If a thread goes from asking to failed, or back, while lit, the colour changes over 0.2 s where it stands, unless
it counts as a new arrival (my call).

## Where it goes

**The thread list.** Every card that asks for attention today. An opened thread's card goes to rest, as it does
now. So on the Mac a thread that is open and in view is lit once, in the thread and not in the sidebar too.

A plain row that arrives (a finished thread, or a hidden card) keeps its neutral trace (my call).

**The Mac's thread card.** The light replaces the dark outline, and is there exactly when that outline is
(`WorkCard.needsOwner`): the work cannot go on until the owner acts. It never laps, because the owner is already
looking at it (the owner saw this in the mockup). It comes up over 0.5 s, holds, breathes and leaves as above.
The gradient follows the card as it changes height, on the card's own spring.

- A request to answer is blue. So is a restart that needs the owner's go-ahead (my call).
- Signed out, lost contact and a missing folder are red (my call).
- What has a light outline today has no glow: work in progress, a question the agent does not wait on, and
  problems that block nothing.

The spill may reach the space around the card, but stays behind the last line of the reply and the field.

## Accessibility and cost

- **Reduce Motion:** no slide, laps or breath. The light is there from the first frame, as the line is today.
- **Increase Contrast** (my call): the line is at full strength all the way round, with no spill.
- **Reduce Transparency** (my call): no spill.
- The light is decoration and is not spoken. The marks and words carry the state, for VoiceOver and for anyone
  who cannot tell the two colours apart.
- The breath still draws at 12 frames a second and changes opacity only, so the blur is not worked out again each
  time. Nothing is drawn while the card cannot be seen. The thread card follows the same rule, by its window.

## Building it

One pull request, on main as it is after the thread card shipped for everyone (D-399). It is a drawing change:
no data, sync, coordinator or hub work.

- `Theme/LLATheme.swift`: the colours.
- `Theme/CalloutEdge.swift` and `Theme/ArrivalTrace.swift`: the state's colour, the gradient line, the highlight,
  the spill, the settling, and a travelling light that takes a colour. `CalloutEdgeFrame` stays a pure function of
  time.
- `Sidebar/SidebarCard.swift`: gives the edge its thread's state.
- `ThreadCard/ThreadCardView.swift`: takes the edge in place of the ink outline. One pure rule says which colour a
  card in the thread has.
- A decision record that amends D-036 (gradients and coloured glow, for this edge only), D-341 and D-347 (the
  neutral hairline and shadow), and the thread card design's "dark outline".

**Checks**

- The edge at each moment, in both colours and appearances, as pure results: laps, settling, breath, release,
  Reduce Motion, and a card that did not arrive.
- The colour for each kind of request and problem.
- Pictures in light and dark: two lit cards 6 pt apart, a blue one beside a red one, a phone list, and the
  thread card at 480 and 720 pt wide and in the 740 by 600 window.
- No text or button is drawn over by the spill, and nothing cuts it off in a line.
- The iPhone's layout tests pass unedited.
- Processor use while two cards breathe, against today's.
- The owner sees it in the local Mac build and on the iPhone preview before it merges.

## Left to the builder

The exact blur and strengths within this look, how the spill is kept behind neighbouring cards, and whether the
highlight is one gradient or two.
