## 2027-01-01: Broken-rule counters, built and tested on CI only

The app counts gaps in its events, repairs, overtaken reads and snapshots, cut text and bursts at a turn's end, and shows them in Diagnostics. Decision: [D-437](../decisions/D-437-numbers-from-use-stay-on-the-device.md).

**Nothing was built or run locally.** Other work held the Mac, so no Swift was compiled and no test was run there, and CI's runs on the pull request are the first. No test was seen to fail before its change: that the new tests would fail without it is known only by reading. `swift format lint --strict`, `Scripts/docs-index.sh --check` and `Scripts/ci_scope.py` were run. The last needs no change: a file in `Sources/WorkspaceUI/InUse/` already selects the package tests, the app builds and the iOS layout tests.

### CI

Run [53108341579](https://github.com/cacheplane/b4app/actions/runs/53108341579), the first on commit `6d83c849`, passed every job on its first attempt. It was the first time this code was compiled.

- **Swift package tests** passed, with `InUseReportTests`, `InUseRecorderTests`, `InUseCountTests` and `InUseSectionTests` among them, and `GlyphTests` and `MirrorModelTests`, which the change touches.
- **App builds** passed: the Mac and the iPhone app both compile with the section.
- **iOS layout tests** passed.

CI ran the tests only with the change in place, so it does not show that they fail without it.

### Not checked by hand

None of these was done, in a Debug or a Release build of the Mac app or on the iPhone Simulator:

- the section shows before the coordinator answers;
- this build's title ends in 8 hexadecimal digits that are not zeros;
- those digits match `dwarfdump --uuid` of the image that holds the code, which in a Debug build may be the app's `.debug.dylib`;
- `reads` is kept when the app quits within 30 s of opening a thread and starts again;
- `reads` is kept when the iPhone app goes to the background within 30 s and is then ended;
- Copy gives JSON that holds only numbers, enum names and UUIDs;
- Clear brings back "Not measured".

The section has not been seen on screen, nor used with VoiceOver, and a physical iPhone was not tried.

### No test covers

That the apps write what is unsaved as the Mac app quits and as the iPhone app goes to the background; that pressing Clear reads the numbers again, or that Copy and Clear are disabled while there are none.

### The baseline

**It does not exist yet,** since no build with the counters has been used. It will be what Diagnostics shows for a build with the counters and without the fixes to gaps and to stale reads. To read it:

- **`gaps`, `eventsMissed` and `repairs` will be too high** until the gap fix. The client now drops every event after a hole until a snapshot moves its cursor, and the events it dropped itself can then show as a second hole. `repairs` is higher still, since each dropped event sends its own signal.
- **`staleReadsRefused` reads "Not measured"** until a read can be refused. `readsOvertaken` is not a strict upper bound on it: the fix will also refuse a read older than the last one taken, with no event between.
- **`snapshotsOvertaken` is an upper bound.** Any applied event counts, text included.
- **Bursts per turn is approximate.** `turns` counts `turn.finished` events. A burst shown when that event was lost, by a later read or turn event, has no turn beside it, and a finish published twice counts two turns.

### One rule kept against the plan

A report keeps one Debug build. The plan's test that two flavours stay apart used two Debug builds, which that cap does not allow. The cap stands. `InUseRecorder` takes its build's identity through an internal property, `identity`, and the test gives it two that are not Debug. So two Debug flavours that share one store keep only the one used last.
