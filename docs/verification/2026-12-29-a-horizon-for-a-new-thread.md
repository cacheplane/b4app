## 2026-12-29: A horizon for a new thread

Decision D-412, design `docs/superpowers/specs/2026-12-28-new-thread-horizon-design.md`.

- **Tests:** `NewThreadHorizonTests` holds where the curve goes and where it does not (no room, the light appearance, the iPhone, Increase Contrast, Reduce Transparency, an iPad's keyboard), that a hosted new-thread screen draws it for an empty draft, loses it to text and has it back when emptied, that a draft with text never shows it, and that the screen's, the field's, Send's and the choices' frames are the same with and without it at 480 by 600 and 1400 by 900. Each rule was seen failing first. The full ordinary suite passed on the Mac in three processes; four tests outside this change that failed under a load average of about 400 passed alone.
- **Seen, Mac, drawn off screen:** 740 by 600 and 1000 by 860. In the light appearance it read as a hill at both, so it is left out there.
- **Seen, iPad Pro 11-inch Simulator, portrait:** drawn with the field focused and no keyboard; gone with the keyboard up. The first build left it standing on the keyboard; the second took the system's thin bar for a keyboard and never drew it. Both are now tested.
- **Not checked:** the shipped app by hand, the sinking motion by eye, a failed start or the folder palette over it, an iPad in landscape, and processor use at rest (it is one still drawing with no timer).
