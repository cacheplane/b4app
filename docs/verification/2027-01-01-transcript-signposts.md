## 2027-01-01: Transcript signposts, with nothing built or run locally

Seven `os_signpost` marks around a thread's open, reads, events, projection, card and reveal, and a turn's end, with sizes and no content. Decision: [D-448](../decisions/D-448-transcript-signposts.md), which lists the limits.

**Nothing was built or run locally.** Other sessions held the Mac, and the owner said this step's test runs lean on CI. No Swift was compiled, no test was run and neither app was built, so CI's run is the first build of this change. **No test was seen to fail before its change,** and CI cannot show it, since it gets the tests and the code together. Which tests fail without the marks is known by reading only, and is listed below.

**No Release build with the marks exists.** CI builds the apps' code only in Debug: the package by a plain `swift build`, and both apps by the plain schemes, whose run configuration in `project.yml` is Debug. The next `Scripts/package.sh` or `Scripts/upload-ios.sh` would be the first. By reading, with the `#if DEBUG` blocks of `TranscriptSignposts.swift` taken out, the signposter and every call on it remain and nothing names the probe, in that file or in its callers.

**No recording was made, so nobody has seen the marks in Instruments.** The tests hear a Debug probe in the wrapper. That `OSSignposter` gets the same names and values is known by reading only. The recording waits for a free Mac and the owner's yes, as `xctrace --all-processes` records the logs of every process for 60 s. The plan's commands (Task 4, Step 2) were not run as they stand, and `--all-processes` was never tried.

`swift format lint --strict`, `Scripts/docs-index.sh --check`, `Scripts/check_target_dependencies.py`, `git diff --check` and `Scripts/ci_scope.py` were run. This change selects the package tests, the app builds and the iOS layout tests. Neither `ci_scope.py` nor `test-swift.sh` needs a change, by reading. `TranscriptSignpostsTests` hosts a window in two tests, as `DenseTranscriptViewTests` and `MarkdownViewTests` do, and runs with them in CI's last ordinary batch. The suites that run alone follow animation frames, turn motion on, lay out whole long threads or wait on short deadlines, and this one does none of that: its threads have 40 items at most, and a layout's 30 s limit only ends a test that would hang.

The change was built on `1793ce04`. It touches only `Sources/WorkspaceUI`, `Tests/WorkspaceUITests` and documents.

### CI

Run 53235866246 on `f165067c` (this change with main merged in) passed the macOS and iOS app builds, so both apps compile in Debug, and the Swift package tests: 3863 tests in 358 suites in the main process and 1098 in 142 in the coordinator's, with `TranscriptSignpostsTests` passing. The iOS layout tests had not finished when this was written. No Release build has been made.

### Which tests fail without the marks, by reading

Without the wrapper, `TranscriptSignpostsTests` does not compile. What follows is with the wrapper in place and nothing in the app calling it.

**Proofs of the marks**

- `openingAThreadMarksTheOpenAndTheReadInIt`, `aReadThatFailsEndsBothWithNoValue`, `aLinkThatDropsDuringTheReadEndsBothWithNoValue`, `anOpenOvertakenByAnotherStillEnds` and `theReadCountsItsAnswerAndTheOpenWhatItShows`: `open` and `read`.
- `aRereadOfTheOpenThreadIsMarkedAndAPeekIsNot`: its reread of the open thread, the only proof of the `read` in `refetch`.
- `anEventAppliedToTheThreadOnScreenIsMarkedButNotAToken`: the tool's `apply`.
- `onlyATurnsOwnEndIsMarkedAsOne`: its first case for `turn-ended`, and the `apply` in all three.
- `aRevealIsMarkedWithTheBytesItShowed`.
- `aProjectionIsMarkedWithItsItemsAndEveryEntryItBuilt` and `theCardIsMarkedWithItsRows`, which would time out after 30 s.
- `GlyphTests.onlyTheModelTheRevealAndTwoViewsMakeMarks`, which is a guard from now on.

**Proofs of the wrapper,** which need no mark in the app

- `anIntervalEndsOnceWithItsValues` and `anEndCanHaveOneValueOrNone`.
- `aProbeHearsOnlyItsOwnTest`: a list shared by all tests in place of the task local would fail it.
- `GlyphTests.theSignposterIsInOneFile` fails before the wrapper exists, and is a guard from then on.

**Guards**

- `theWrapperTakesNoText`.
- The peek in `aRereadOfTheOpenThreadIsMarkedAndAPeekIsNot`, with its "no `open`" and "no `turn-ended`".
- No `apply` for 50 tokens, none while a thread opens, no `reveal` before the first tick, and the two cases of `onlyATurnsOwnEndIsMarkedAsOne` that mark no end.
- The existing suites hold that nothing else changed: `AttentionModelTests`, `ThreadOpenRequestTests`, `MirrorModelTests`, `MessageStreamTests`, `MessageStreamStoreTests`, `MarkdownViewTests`, `DenseTranscriptViewTests`, `ThreadCardViewTests` and `TranscriptWorkTests`, whose budgets are unchanged.

### What changed against the plan

- **The plan was amended first,** for what had landed since (D-436 to D-444): where `read` ends, the two returns of the projection, and one more test.
- **After review,** tests were added or made stricter, with no change in `Sources`. `aProbeHearsOnlyItsOwnTest` could not fail as the plan wrote it. `theWrapperTakesNoText` now lists the types allowed and not the ones refused, and reads each function, `init` and `subscript`. New are an end with one value or none, a link that drops, and a neighbour page's projection.
- The failing runs, the run of the whole suite and the Debug builds were left out or to CI. The Release build and the recording are deferred.

### Not shown

- That a mark reaches the system's log, or that one is in a Release build. No test holds either.
- Neither app was run, on the Mac or the iPhone. Nothing was timed, and no speed or cost of the marks is claimed.
- The two hosted tests rest on a view's `body` seeing the task's probe as it is laid out. They read only the first mark, so how many a drawing makes is `TranscriptWorkTests`' to hold, by its own counts.
- No test covers what D-448 lists as not marked, except the peek, a token, an event while the thread opens, and a turn that ends while another runs.
