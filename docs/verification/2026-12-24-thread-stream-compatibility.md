## 2026-12-24: Thread stream compatibility

The focused Swift suite ran 78 tests in three suites on an isolated checkout.
The first run on the previous reader rejected a supported capability and
accepted seven malformed event shapes. After the change, all 78 tests passed.

- The reader accepts the 0.0.20 baseline and the 0.0.21 and 0.0.22 additions.
  Unsupported declarations remain unavailable.
- Only a negotiated B4 Thread stream requests the extensions. A loopback peer
  recorded the preference and verified its absence on generic observation.
  Authentication cannot overwrite the preference.
- A root answer carries a nonempty set of interrupt IDs. A message can be
  suspended. Neither signal changes the saved cursor. Replayed signals at a
  committed sequence are ignored and fresh signals require a new image.

These checks used synthetic frames. They made no device, pairing or Hub changes.
