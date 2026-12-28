## 2026-12-28: A held sidebar press across a lost highlight

The Swift job on [main at 5fc518a3](https://github.com/cacheplane/b4app/actions/runs/52189260231/job/161411241447)
timed out waiting for the held New thread button at 2×. The unchanged fixture
passed locally at 2× and 1×. The managed log did not record the button state.

In a diagnostic run I cleared the highlight for the first sample after the
single mouse-down. Both scales hit the same timeout. The watcher ended
before the fixture restored the highlight. A synthetic down reaches the
event monitor but leaves the physical mouse buttons unchanged. The
[previous fix](2026-12-27-sidebar-press.md) could maintain the highlight
only between run-loop passes.

The offscreen window now supplies its own button state for the duration of
this test. Ordinary windows still use the physical buttons. The test waits
for a sample with the pointer held and the highlight off, reapplies the
highlight, then requires a release sample and a return to rest. It keeps
the single delivery, ink and fill comparisons, and original timeout. The
diagnostic delay and logging are absent from the fix.

All 11 SidebarActionsTests passed locally. Twelve fresh test processes
each passed both scales with the unhighlighted sample required. Strict
Swift formatting passed across the repository. These checks used the
fixture only.

### Managed run and second iteration

[The first PR run](https://github.com/cacheplane/b4app/actions/runs/52204551932/job/161434061106)
timed out earlier, before the first unhighlighted sample at 2×. The log
cannot distinguish a missed mouse-down from a highlight restored before
the sample. The first change alone was insufficient.

The offscreen window now delivers one real mouse event directly to its
registered press handlers. The test checks the destination window and
keeps the control unhighlighted until the first sample. It checks the
resting pixels at that point. Ordinary windows still use the AppKit event
monitor. The two inputs share window and bounds checks, highlight polling,
the drawing path and teardown. The fixture does not test application-wide
event dispatch.

The same job failed the second approval's enabled check when 46 points of
its card showed. The fixture waited 1.4 seconds from the model change. The
one-second hold starts on redraw. Delaying the error by 1.1 seconds in a
diagnostic run reproduced the failure at 46, 52 and 58 points. Waiting
for the error and then for the second button to be enabled passed all three
with that delay. The test also checks at least a second elapsed and keeps
the heading position and non-overlap assertions. No delay is injected in
the committed test.

With the diagnostic delay removed, both full suites passed together, 31 tests
in total. The strict Swift formatting and documentation checks also passed.
