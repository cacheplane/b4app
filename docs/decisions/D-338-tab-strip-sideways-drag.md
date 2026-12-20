## 2026-12-20 (iPhone tab strip focus)

- **D-338 A sideways drag off the tab strip does not rest it (amends D-336).** A finger that comes down off the strip is read until it shows what it is. A tap rests the strip when the finger lifts. A drag up or down rests it once the finger has moved 10 pt. A sideways drag says nothing: it may be a swipe between tabs, on the thread or on the capsule, whose landing brings the strip into focus. Resting on touch-down dimmed a strip in focus and the landing brightened it again within one swipe.
  - `OffStripTouch` holds the rule. The first move past the slop decides, by the larger of its two distances. A touch the system takes away says nothing.
  - A sideways drag on anything else, a wide code block for one, no longer rests the strip either. It never brings it into focus.
  - See [the simulator checks](../verification/2026-12-20-tab-strip-swipe-flicker.md). Nothing ran on a physical iPhone.
