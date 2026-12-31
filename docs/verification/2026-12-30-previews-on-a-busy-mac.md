## 2026-12-30: The preview tests no longer race a busy Mac

Seven tests that read a session's preview failed, or could pass for the wrong reason, on a Mac with too much to do. Each failure was made to happen on demand first, and each fixed test was seen to fail with the app's code broken where it matters. The app is unchanged; nothing it allows a preview was raised.

**Two limits were behind them**
- The coordinator gives a Codex preview 3 s, in which the fake Codex starts two Python processes. `B4APP_CODEX_PREVIEW_TIMEOUT` (seconds) replaces it in fixture tests, and `B4APP_CODEX_SHUTDOWN_GRACE` now also sets how long a preview's server has to leave (2 s without it).
- The import window has a limit of its own for the whole of a preview: 4 s for Codex and 11 s for Claude, for connecting, the account checks, waiting for an older read to stop, and the answer. It and the request's timeout now run on `ImportBrowser.limitClock` and `RequestOptions.clock`, which are the ordinary clock unless a test gives another.

**The tests**
- `aSessionChosenWhileAnotherIsReadHasItsPreview`: `2026-12-30-steady-preview-and-grid-tests.md` named only the first limit, and its fix was incomplete: the test failed again on GitHub (run 52860228210) with a preview that starts no process. Connecting 4.4 s late gave the same failure here, and in `recentsAndProjects`. The sheet's clock now stands still in both, and they pass with 11.5 s. The older read is now Codex's and is held open, so only the coordinator stopping it lets the other through.
- `claudePreviewSurvivesSlowAccountChecks`: a real 3.25 s wait and the main thread's delays passed Claude's 11 s. The old test also passed with Claude on Codex's limit, which it exists to catch; it now fails there.
- `browsingNeverAdoptsAndOwnershipTracksTheCurrentThread` and `noResume` met the 3 s limit. `rejectBadTrailer` passed when the fake never started, and now expects the error of a bad trailer.
- `movingOnStopsThePreviewBeingRead` met it too, and failed when the test stalled for 5 s, since Claude's read had ended by itself. That read now waits until it is stopped, and must end before its own limit.
- `knownWriterSurvivesPreviewShutdownTimeout` needs the limit to end while the server is leaving. The fake now answers at a set time, whatever its start took: 6 s for the starts, 4 s before the limit and 6 s after it. It also fails if the server had left before the limit.

**Left:** discovery and Claude's preview have a fixed 10 s, which a stall of several seconds could still use up. The app's output check waits 150 ms. Neither was seen to fail.

**Runs:** the discovery batch with the Codex background task and client suites passed 3 of 3 times on the combined branch, 153 tests each, four wide. The three `SidebarActionsTests` that `2026-12-30-steady-import-journey.md` saw failing passed there too, with nothing done about them.

**The build cache:** the pull request's first run on GitHub (52882339389) ended the last large batch with signal 11, two seconds in. `RequestOptions` had gained a field, and the build restored from main recompiled neither `WorkspaceMirrorTests` nor `CodexTestSupport`, which use it, as at `v7` and `v11` of the SwiftPM key. The same happened here: with `WorkspaceMirrorTests` compiled before the change it died on signal 11 twice in two runs, and recompiled its 317 tests passed twice in two. The key is now `v12`, so the build starts from clean. A local build after pulling this change may need those test files recompiled too.
