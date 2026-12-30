## 2026-12-30 (the redesign's open items)

- **D-419 What was left open by the redesign is settled in one change (amends D-341, D-406, D-409, D-410, D-412, D-413, D-417 and D-418).** The owner asked on 2026-12-29 for all of it to be fixed together.
  - **What moves for as long as something goes on is moved by Core Animation.** The working marks, a waiting mark's ring, a plan's strip (`LayerMotion`, which takes over from D-418's `TurningArc`) and a waiting card's light (`BreathingLight`). Moved by SwiftUI, each had the whole window drawn for every frame: the marks took 42% of a processor core and one waiting card 24%. The light's first breath now begins at full strength with the next whole 6 s after 8, in place of easing in over 6 s, so that all cards still breathe together.
  - **A card that asks again as its light goes** takes the light up where it is.
  - **The horizon** is in its place from the first frame, keeps it while a pasted draft leaves it no room, and fades before the page's edges, sides included: an iPhone on its side cut it beside the camera.
  - **The sky** passes through a pale rose (`LLA.Palette.skyRose`) between the violet and the gold, since sunrise and sunset came close to the colour of a failure. Where the sun stays up or down for a season its colours change by its height, with no jump on the days the season begins and ends.
  - **Capsules:** a press on a second one opens it as the first closes. Esc closes an open one whatever has the keys.
  - **Greetings:** "just landed" is true for an hour and "finished overnight" until noon. "All quiet" also needs no background task. A greeting from the clock is not said twice running.
  - **The page's options** can be shown without a pointer: they stay for Switch Control, and the field has an action, "Show options", for VoiceOver, Voice Control and Full Keyboard Access.
  - **Usage:** in the largest text sizes the connection's name gives way, never the time. From a week ahead there is a date, since a day's name would also be a nearer day's.
  - **Step times:** the bars need a row of 480 pt, so that the words keep half of it, and line up whatever the clocks say. A turn whose outcome nobody knows has no step times, as it has no total.
