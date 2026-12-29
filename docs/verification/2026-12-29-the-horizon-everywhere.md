## 2026-12-29: The horizon on the iPhone and in the light appearance

Decision D-414, design `docs/superpowers/specs/2026-12-29-horizon-everywhere-design.md`.

- **Tests:** `NewThreadHorizonTests` holds the iPhone's place at four widths, that it goes where the space is under 140 pt, that the light appearance has it and loses it to text, and the line's most visible point and colour at sunrise, midday, sunset and night in both appearances. The iPhone's place and the light appearance's line were seen failing first.
- **Seen, Mac, drawn off screen:** the light appearance at eight times of one day.
- **Seen, iPhone Simulator:** both appearances, over the keyboard and without it (dark), and gone under the `/` list. In a recording read frame by frame (dark), the line glides with the headline as the keyboard leaves and returns, 27 to 52 pt over it on the way and 39 at rest.
- **Seen, iPad Pro 11-inch Simulator:** the light appearance over the keyboard.
- **Full suite, in three parts on a loaded Mac:** 139, 1047 and 3536 tests. `aVersionThatDoesNotAnswerIsNotIncompatible` and `aChangeOnTheWayTurnsRoundWithoutAJump` failed and passed when run alone.
- **GitHub's Macs have Reduce Transparency on** (their image's `configure-system.sh`), under which the light rightly stays away, so its screen tests turn it off for their own view. Checked by answering "on" for the system's setting in the test process: all 12 pass.
- **Not checked:** a phone in the hand, a notice over the iPhone's light, an iPhone on its side and large text (the 140 pt rule is tested, not seen), and processor use. No test draws the iPhone's arrangement: the package's tests host only the Mac's.
