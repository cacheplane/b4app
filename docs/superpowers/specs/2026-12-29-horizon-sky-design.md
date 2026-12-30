# The horizon takes the sky's colours: design

Date: 2026-12-29. Status: the owner chose "Follows the sun" from a mockup on 2026-12-29. Extends
`2026-12-28-new-thread-horizon-design.md` (D-412). A small change.

## What

The line of light under an empty new thread is drawn as the cards' soft glow is: a coloured line with a bright spot,
and soft light around it. Its colours are the sky's at that hour where the owner is, and the bright spot goes from left
to right with the sun. Dark appearance only, on the Mac and a full-width iPad, over the keyboard too.

## Decided

- **Sunrise and sunset** are worked out on the device from the date and the time zone's main city. No location prompt,
  no request, nothing stored. They can be an hour or so out for someone far from that city, which the owner accepted,
  and about three in the widest zones (China's).
- **Colours:** violet at night, pink before sunrise, amber at sunrise, pale gold after it, a cool near-white by day,
  gold again, pink and orange at sunset, violet dusk. They keep off the cards' blue (asks) and red (failed).
- **The bright spot** goes from a fifth to four fifths of the width between sunrise and sunset. At night it is in the
  middle, and slides there and back through dusk and dawn.
- **It changes by the minute** while the screen is open, with no animation of its own.
- **With no sunrise or sunset** that day it keeps the day's colours or the night's.

## Approaches

1. The time zone's city (chosen). No prompt; near enough for a decoration.
2. The owner's location. Exact, but a permission prompt for a decoration.
3. Fixed hours, 6 to 18. Simplest, and wrong by hours in winter and summer.

## Mine to settle

Exact strengths of the light; how short days and short nights squeeze the colours; a time zone with no city (`GMT`, a
fixed offset) counts as the equator at that offset, so 6 to 18.
