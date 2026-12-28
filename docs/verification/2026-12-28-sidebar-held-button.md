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
