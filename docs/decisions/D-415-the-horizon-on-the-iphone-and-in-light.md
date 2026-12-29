## 2026-12-29 (the horizon on the iPhone and in light)

- **D-415 An empty new thread's light is on the iPhone too, and in the light appearance (amends D-412 and D-413).** The owner asked why not, and chose both from a mockup on 2026-12-29. The design is `docs/superpowers/specs/2026-12-29-horizon-everywhere-design.md`.
  - **The light appearance** has the line, the glow and the shade, as the dark one does. On white a pale bright spot would be a gap in the line, so there it is the line's own colour, a little deeper (`SkyTones.onWhite`), and the rest is drawn at 0.6 of its strength. D-412 left this appearance out because the grey curve read as a hill; the sky's colours, fading at both ends, do not.
  - **On the iPhone** (any compact width) it is low in the empty space over the headline, by `HorizonPlace.top(over:)`, with the line and glow and no shade, which would lie behind the words. The mockup had the headline in the middle of the space; the app's is just over the field, and it did not move. The curve is the empty space's own background, so it goes with the words when the keyboard comes and goes.
  - **It gives way there** where the empty space is under 140 pt: a notice, a failed start, large text, or an iPhone on its side.
  - **Unchanged:** it sinks once there is text, and is not drawn with more contrast or less transparency.
