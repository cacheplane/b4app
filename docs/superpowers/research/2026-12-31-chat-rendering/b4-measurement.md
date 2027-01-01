# b4app: what measures and reports today, what is missing, and what telemetry must respect

Repo read: worktree `tab-strip-followups-be7143` at `8c32e60e` (2026-12-31). Read only; nothing was built or run. Paths are relative to the worktree.
Labels: **[read]** in source or a record; **[inferred]** my reading; **[outside]** my knowledge of Apple's APIs, not checked against docs here.

## Short answer

b4app has good *offline* checks of algorithmic cost and one good hand-run frame probe, and **no measurement of any kind in the shipped apps**. `Sources` and `Apps` contain no `OSSignposter`, `os_signpost`, `MetricKit`/`MXMetric`, `XCTMetric` or `xctrace` use, and `WorkspaceUI` has no logger at all. The only `CADisplayLink` in shipping code (`Tabs/ThreadPager.swift:279,315`) schedules work; it does not time it.

The design set a budget, "no frame over 16 ms from our code on the Mac", in a release build (`docs/superpowers/specs/2026-11-17-streaming-text-foundation-design.md:188`). It was never measured; two gate records say so (`docs/verification/2026-11-17-streaming-text-foundation.md:44`, `2026-12-12-hill-climb-rescore-and-phone.md:65,91`).

The privacy position is explicit: `README.md:3` ends "There is no telemetry.", the spec puts "product analytics" outside v0 (`Personal_Agent_Workspace_Technical_Spec_and_Roadmap.md:59`) and says "No analytics or remote crash uploading is required for this personal release" (`:531`). Local measurement fits all of that. Anything that leaves the device needs an owner decision, a new D-entry, and changes to the README line, the privacy manifest and App Store Connect's answers.

| Surface | What it reports | Render performance? | In CI? |
| --- | --- | --- | --- |
| `ParserTimingTests` | thread CPU time, n vs 16n | parser only | Yes |
| `CodeColouringTimingTests` | same | lexer only | Yes |
| `CodeFenceTimingTests` | wall time of a hosted fence, n vs 16n | layout of one fence | **No** |
| `StreamingTickTimingTests` | ms per reveal tick in 150 rows | yes, debug, partial | **No** |
| Work-count tests (`projections`, `settledParses`, `madeChunks`) | calls | yes, deterministic | Yes |
| `TabFrameProbe` (iOS harness) | display-link gaps when switching tabs | yes, by hand (its record used Release) | No |
| `CardMotionProbe`, `FixtureTrace` (iOS harness) | card positions per frame; main-thread stalls > 0.25 s | diagnosis | Trace saved by CI |
| `os.Logger` (coordinator, adapters, mirror, phone) | lifecycle and errors | No | n/a |
| `doctor` / Diagnostics page | versions, auth, sync, relay, last 20 errors | No | n/a |
| `NavigationLayouts` (iOS harness, `testPushingThePageSettles`) | layout requests made while one main-queue block waits (limit 20) | layout loops, deterministic | **Yes** |
| Stored `Turn.createdAt/updatedAt`, `DisplayItem.createdAt` | when a turn and each item began on the Mac, ms resolution | first item, not first draw | n/a (already in the database) |
| `syntheticResumeMeasurement` (`B4APP_RESUME_BENCHMARK=1`) | peak RSS, user CPU and time of a Claude resume | No (coordinator side) | No |
| Hub request log and CloudWatch | HTTP latency per route | No (server) | n/a |
| `ci_timings.py`, `ci_resources.py` | runner time, CPU s, peak RSS | No | Yes |

---

## 1. How it works today

### 1.1 The path a token takes, and where a stamp could go

1. **Adapter** makes an `AdapterEvent`; every event is stamped `at: Timestamp.now()` (`Sources/WorkspaceProtocol/Events.swift:67-72`), ISO 8601 with fractional seconds (`Domain.swift:672-677`). This is the one timestamp that already crosses every process.
2. **Coordinator** adds the delta to `streamed` (`Sources/Coordinator/SessionService.swift:2164-2168`), publishes it through `EventLog` (unbounded `AsyncStream`s, 1,000-event replay buffer; `EventLog.swift:6-31`). Tool output is different: it is gathered and written every 250 ms (`outputFlushDelay`, `:138`, `:2169-2184`, `flushLiveOutput` `:2338`) and sent as a whole `tool.started` item.
3. **Socket, `WorkspaceClient.handle(line:)`** decodes on the client actor and yields to `events()` (`Sources/WorkspaceClient/WorkspaceClient.swift:166,213-237`), also an unbounded stream. On the phone the event comes by hub relay and `MirrorTransport` (`:905-935`).
4. **`WorkspaceModel.observe`** applies one event at a time on the main actor (`WorkspaceModel.swift:2589-2600`). `.messageDelta` goes to `streams.append` and returns without assigning `detail` (`:2806-2813`).
5. **`MessageStream.append`**: append, `recount()` (walks the backlog by Character), start the ticker (`Streaming/MessageStream.swift:61-68,94`).
6. **`DisplayTicker`**: `Task.sleep(1/60 s)`, then `onTick` (`RevealTicker.swift:18-51`). So the first character is shown at least one 16.7 ms sleep after the delta.
7. **`tick()`**: shows `ceil(backlog/12)` characters, `parser.push`, `shown +=`, `document =`, `onReveal` (`MessageStream.swift:102-130`); `onReveal` bumps the store's `revision` (`MessageStreamStore.swift:92`).
8. **SwiftUI**: the row reading that stream re-evaluates; `StreamFollower` sees `revision` and calls `proxy.scrollTo("bottom")` (`TranscriptView.swift:348-357,340-343`); layout and commit follow.

**No step is timed.** All the moments that matter exist as single lines of code: event received (4), first append (5), first tick (7), stream complete (`settle()`, `:145`), turn finished (`WorkspaceModel.swift:2820-2829`).

### 1.2 Thread open

`openThread` (`WorkspaceModel.swift:1506-1558`): save the old draft (awaited), then `loadDetail` (`:1607-1697`): `thread.read` over the socket (60 s limit), then `draft.read`, one after the other, then `detail = next`. (A tap on an iPhone tab is different: `tabPreparation` reads thread and draft ahead during the slide, and `loadDetail` takes that `PreparedThread` with no request when it is still valid, `:1530-1541`, `:1625-1630`. So a thread-open metric needs a `prepared` flag.) SwiftUI then runs `DenseTranscript.entries` over **all** items and lays out up to 150 rows (12 to 14 on the iPhone; `DenseTranscript.page`, `tabPage`, `:313-317`), and each settled reply is parsed on the main thread. The model's parse cache is dropped at every thread change (`keepStreams` → `streams.reset()`, `:2881-2888`); compact pages on the phone keep a settled-Markdown cache of their own (`TranscriptView.settledStreams`), so only the Mac, the regular-width iPad and a page not yet mounted always pay again. `detailLoading` brackets the reads only, not parse, layout or paint, so it is not a thread-open time.

### 1.3 Logging

- One subsystem, `com.cacheplane.b4app`, with categories (`Sources/Coordinator/Version.swift:8-12`; adapters, mirror, app and widget build their own `Logger` with the same string). **The flavour is not in the subsystem**, so prod, beta and local on one Mac are only told apart by process.
- About 130 calls, all lifecycle or error. None carries an operation's duration in the client or coordinator (`SleepWatcher.swift:54` logs how long the Mac slept); I found no `elapsed` or duration in the coordinator's `Router`, so command latency on the Mac is unmeasured too.
- Interpolated errors are often `privacy: .public` (for example `SessionService.swift:186`). A performance log must not follow that habit with content.
- `WorkspaceUI` and `StreamingMarkdown`: no logging. `StreamingMarkdown` and `CodeHighlight` are Foundation-only, so signposts belong in `MessageStream`, around `parser.push`, not inside the parser.

### 1.4 Diagnostics and `doctor`

- `agent-workspace doctor [--json]` calls `diagnostics.read` (`Sources/AgentWorkspaceCLI/Main.swift:58-75`, `Format.swift:5-37`). The report is `DiagnosticsReport` (`Domain.swift:638-669`): coordinator, host, runtimes, `recentErrors`, and optional `sync`, `relay`, `keepAwakeHeld`, `threadDeletes`.
- `DiagnosticsService` (`Sources/Coordinator/Diagnostics.swift`) keeps 100 errors in memory, returns 20 (`:51-54,75`), redacts through `LogRedactor` (D-035).
- `DiagnosticsView.swift` draws it, on demand (Refresh, or when the link changes). The phone answers the same method from its mirror (`MirrorTransport.swift:1083-1102`).
- **It is the natural home for a "Performance" section**: later fields were all added as optionals, "absent in older reports". But the report comes from the *coordinator* (or the mirror's transport), and render numbers live in the *app*. A Performance section would be read from the model, or pushed to the coordinator for `doctor` to show.
- There is no "copy report" or export action.

### 1.5 The timing tests

| Suite | What it does | Bound | Notes |
| --- | --- | --- | --- |
| `Tests/StreamingMarkdownTests/ParserTimingTests.swift` | 8 tests, 9 cases: fences, tables, long lines, JSON, backticks, a character at a time | 16n < 64 × n, best of 5 interleaved rounds, `CLOCK_THREAD_CPUTIME_ID` | Also checks streamed document == whole parse. Robust to load |
| `Tests/CodeHighlightTests/CodeColouringTimingTests.swift` | 5 tests, streamed and one-line | same | Same method |
| `Tests/WorkspaceUITests/CodeFenceTimingTests.swift` | hosted `CodeFence`, 20 vs 320 lines, 24 characters a step | < 64 ×, wall clock | Not in CI, and **missing from AGENTS.md** |
| `Tests/WorkspaceUITests/StreamingTickTimingTests.swift` | hosted `TranscriptView`, 150 rows, one 1,366-character reply | worst tick < 250 ms, wall clock | Not in CI |

`B4APP_TIMING` enables them; `B4APP_TIMING_DIR` writes JSON (`streaming-tick.json`: ticks, characters, medianMs, p95Ms, worstMs). CI runs only `ParserTimingTests|CodeColouringTimingTests`, as the last process of `Scripts/test-swift.sh --ci` (line 50), called from `.github/workflows/ci.yml` step `swift-tests`. **CI does not set `B4APP_TIMING_DIR`**, so the numbers are thrown away and there is no history.

**What the tick test does not measure [read; consequences inferred]:**
- It passes no `card` (`TranscriptView(detail:streams:)`), so it draws the `.line` form. The Mac has shipped the card form for everyone since D-399: the measured tree is not the shipped Mac tree.
- It times two `layoutSubtreeIfNeeded` calls and leaves out the 5 ms run-loop turn between them (`tick()` in the test). Work done and committed inside that turn is uncounted.
- `ManualTicker` removes the real ticker's drift; the window is offscreen; the build is debug; settled rows are one short line each.
- **It cannot simply be added to CI.** GitHub's Macs have Reduce Motion on, `transcriptAppeared(reduceMotion:)` then makes the store `.immediate`, and `append` (called outside the timed region) does the reveal and the parse; the ticker never runs. The test would pass while timing layout only. It must call `SystemMotion.on()` first, in a process of its own. [read; not run]
- It has failed from load alone: 478 ms at a load average over 480 (`docs/verification/2026-12-25-mac-window-columns.md:14`). A wall-clock gate would flake in CI.
- A release build of the package test suite cannot run at all: the runner starts the `agent-workspace` entry point (`docs/verification/2026-11-17-streaming-text-foundation.md:28`). **Release numbers need a harness app**, not `swift test`.

### 1.6 Probes in the harnesses

- **`Tests/iOSLayout/Harness/TabFrameProbe.swift`** is the best measurement in the repo. A `CADisplayLink` gathers timestamps while eight tab switches run through the real model; it prints median, p95, max, counts over 16.7 and 20 ms for five windows (landing, motion, 320 ms, extended, handoff). Turned on by `LAYOUT_TAB_FRAMES=1`, with `LAYOUT_TAB_LARGE`, `_SYNC`, `_DRAFTS` (`Tests/iOSLayout/README.md:58-66`). Its comment is careful: gaps "measure main-thread scheduling, not GPU presentation". It covers switching only: no streaming, no scrolling. It is iOS only, and the harness's stack sampler needs ARM64, so a Release build needs `ARCHS=arm64 ONLY_ACTIVE_ARCH=YES`. `Scripts/test-ios-layout.sh` and `Tests/macOSSmoke` name no Release configuration, so a Release Mac host does not exist yet and must be set up.
- **`FixtureTrace.watchMainThread`** (`FixtureTrace.swift:21-44`): a background thread pings the main queue and logs a stall over 0.25 s with the main thread's stack each second. A ready design for a hang watchdog. CI collects its lines (`Scripts/collect_layout_trace.py`).
- **`CardMotionProbe`** reads presentation layers each display-link frame.
- **`Tests/macOSSmoke`** mounts the shipped `WorkspaceRootView` over the real coordinator and a fake Codex: the right host for a Mac streaming measurement. It has none, and it needs an unlocked desktop with automation allowed.

### 1.7 Recording real streams

`agent-workspace docs-record` (D-189; `Sources/WorkspaceClient/RecordingSession.swift`) records one fresh **B4** thread with `elapsedMs` on a `ContinuousClock` per event, `message.delta` included; limits 50,000 events and 900 s; allowlisted fields; secrets and home paths masked; private output path. It is not for performance, but its format (kind, elapsedMs, delta) is exactly what a replay benchmark needs. It accepts B4 threads only (`notB4`). The adapters' fixture recordings (`Tests/*/Fixtures/*.jsonl`) have frames; I did not check them for timings.

### 1.8 Hub and infrastructure

- `tracing` with JSON lines; `request_log.rs:27-72` logs request id, method, **matched route pattern, never the raw path**, device id, status, `elapsed_ms`. "Headers and bodies are never logged."
- `logging.rs` has a fixed second filter that drops all `webauthn*` targets whatever `B4HUB_LOG` says, with canary tests. A good model for "content cannot be logged".
- No Prometheus, OpenTelemetry, Sentry or analytics in `Hub/`.
- **Metrics come from logs**: a CloudWatch log metric filter turns `elapsed_ms` into `RequestLatencyMs`, alarm at p99 > 2,000 ms for ten one-minute periods (`Infra/modules/hub/observability.tf:115-144`, D-196). D-196 is also a lesson: the first latency alarm was permanently red because long polls dominated the p99.
- Log retention: 90 days in prod (`Infra/envs/prod/main.tf:47`), 30 by default.
- No route takes client metrics (`routes/`: apple, auth, changes, devices, enroll, health, me, pairing, push_token, snapshot, step_up).

### 1.9 CI

`ci_timings.py` (GitHub job times), `ci_resources.py` (CPU seconds, wall, peak RSS of a command, into the job summary), `ci_compare.py` (two windows of runs). None is about rendering, but `ci_resources.py` is a ready wrapper for a benchmark process's memory.

---

## 2. SwiftUI invalidation, as it bears on measurement

Other reports cover this in depth. What a counter should prove:

- **A delta** changes no observed state. **A tick** changes `document`, `shown` and `revision`. Expected per tick: one `TranscriptRow`, one `MarkdownText`, the changed block(s), one `StreamFollower`, one `scrollTo`. The only part held by a test is that the grouping does not rerun (`MarkdownViewTests.aTokenDoesNotRerunTheGrouping`, through the DEBUG-only `DenseTranscript.projections(of:)`, `DenseTranscript.swift:202`). Row and block evaluations are **not** counted.
- **A stream appearing or going** changes the observed `streams` dictionary (`MessageStreamStore.swift:14`). Every assistant row reads it through `document(for:)` and `isStreaming`, so all drawn replies re-evaluate at each message start and each turn end **[inferred]**. No test counts this.
- **Every other event** ends in `detail = current` (`WorkspaceModel.swift:2858`): the whole `TranscriptContent.body` runs, sorting and grouping all items. That includes a running command's output every 250 ms, and the re-read 200 ms after every turn or request event (`refetchDelay`, `:473`, `scheduleRefetch`, `refetch` replacing turns and items at `:2215-2230`). `ThreadDetail` is `Equatable` (`:63`), but whether the `@Observable` setter skips an equal value depends on the toolchain; I did not verify it.
- **Identity** is stable (item ids, `steps-<turn>`, block path ids). `InlineText` caches nothing and relies on `Equatable` to skip (`MarkdownText.swift:140`). `CodeFence` chunks compare by index and generation (`TranscriptView.swift:889-899`).
- **Layout**: the stack is eager by decision (D-237), so every tick's `scrollTo` sits on a stack of up to 150 rows. Whether SwiftUI's cached sizes make that cheap in a release build is the central unknown.

---

## 3. Existing performance work

| Decision | What it did | Evidence |
| --- | --- | --- |
| D-237 | Eager `VStack`, latest 150 rows, "Show earlier" | Debug layout: 160 ms for 100 rows, 510 for 300, 1.1 s for 600, 2.5 s for 1,200, 6.1 s for 2,400. "150 was not measured by itself." Release never measured |
| D-252 | Own append-only parser, a stream per message, one parse and one redraw per tick | Ratios 14.9 to 20.6. Tick, debug, M1 Max: median 7.4–7.8 ms, p95 12.0–13.4, worst 17.5–19.1. `-O` parser: 100,000 characters in 0.355 s |
| D-292, D-294 | Each code line coloured once; ended lines in 8-line chunks | 320 lines 6.9 s, ratio 19.4; at 160 lines 529 s before, 3.3 s after; a late tick 1.95 s before, 6 ms after |
| D-331 and PR #376 (`58530401`) | iPhone tab switches | See below |
| D-379 | A covered list's clocks stop | Found because CI crossed a minute boundary in a redraw-count test |
| D-419 | Endless motion moved to Core Animation | Working marks 42.2% of a core to 0.2%; one waiting card 24.0% to 0.0% (debug, 12 s; `docs/verification/2026-12-30-the-redesigns-open-items.md`) |
| D-196 | Hub latency from its own log | p99 about 20 ms on test afterwards |

**The tab-switch record (`docs/verification/2026-12-19-tab-frame-pacing.md`) is the model to copy.** Release harness, fixed fixtures (201 items), eight switches a run, three interleaved runs per scenario. Largest gap 460 ms at first (320 ms window from the tap); at the end no interval over 16.7 ms in 2,303 handoff intervals (72 switches). These are different windows and a changed harness, so they are not one before/after pair; the series just before the last had 5 misses in 2,297. Median tap to live detail was still 364 ms: smooth frames, not a fast open. It isolated causes by removing one part at a time, excluded runs that a sampler disturbed, recorded host load, and states that the display link does not show GPU presentation. Along the way it learned that a 320 ms window "misses most work after landing", so later windows go past the landing.

**D-419 shows the hole.** A SwiftUI repeating animation cost 42% of a core and no running instrument reported it (the records do not say what first drew attention to it). An idle-CPU check would have caught it. The same record measured the thread card itself: with a step under way it kept the main thread at work 10.3 of every 10.6 ms before the change and 0.1 of 12.5 after. So any Mac number taken with the card before D-419 is obsolete (the tick test, which draws no card, is not affected).

**Never measured, by the records' own words:** the 16 ms release budget; the running app under Instruments (`2026-11-17-…:44`, `2026-12-12-hill-climb-rescore-and-phone.md:65-67,91`, where R12.1 latency, R12.2 unnecessary layout and R12.3 memory are all "Untested"); a physical iPhone; frame time with a long running turn (`2026-11-18-the-activity-line.md`); the reveal's constants 12 and 9 ("the design's first guess").

**Unexplained field reports:** the Mac twice did not answer for about a minute with the background panel open, "a sample showed the main thread in layout passes" (`2026-12-17-background-tasks-running-mac-app.md:43`); three minutes of CPU in one layout pass with `ComposerTextView…height` among the frames, at a load average of 500 to 800 (`2026-12-13-stop-and-steer-live.md`). Hang diagnostics would have kept the stacks.

---

## 4. Suspected hot spots, and the measurement that would settle each

| # | Suspicion | Evidence in code | How to confirm |
| --- | --- | --- | --- |
| 1 | Ticks are not on the display's beat | `Task.sleep(1/60)` *then* work, so the period is 16.7 ms + work + timer slack; half rate on 120 Hz. "DisplayTicker is not frame-aligned" was left open by D-252's review | Signpost each tick; histogram of tick-to-tick time against display-link timestamps |
| 2 | Per-tick layout of up to 150 eager rows plus `scrollTo` | `TranscriptView.swift:395-409,340-356` | Release tick cost at 12, 150, 450 rows; Instruments' SwiftUI template |
| 3 | Thread open does parse and layout on the main thread, uncached | `streams.reset()` on switch; review measured 0.115 s for 150 rows of 6 KB, `-O` | Interval from selection to the first commit with rows, split into read, parse, layout |
| 4 | Structural events re-project and re-diff everything | `detail = current`; live output each 250 ms; re-read after each turn event | Count `entries` calls per turn; duration at 150, 1,000 and 5,000 items |
| 5 | One long paragraph costs the square of its length | `InlineText` runs Foundation's `AttributedString(markdown:)` over the whole open paragraph each tick; `ParserTimingTests` covers our parser only | Hosted test like `CodeFenceTimingTests`, one paragraph at n and 16n |
| 6 | A growing table or list redraws whole | one top-level block is one `Equatable` unit (`MarkdownText.swift:42-46`) | Same method with table rows and list items |
| 7 | Queue lag behind a busy main thread | event streams are unbounded and applied one per main-actor turn | Received time less `event.at` on the Mac; p95 and max |
| 8 | Relay adds jitter on the phone | relay plus catch-up; clocks differ between devices | Do not subtract `at` across devices; measure delta inter-arrival gaps on the phone |
| 9 | Memory grows in a long session | `settled` keeps every parsed reply until the thread changes; the coordinator keeps `streamed` text | `phys_footprint` at open, after 1, 10 and 50 turns, and after leaving. Nothing measures the app's memory today |

---

## 5. Transcript behaviour a metric must understand

- **The reveal is deliberately behind the text**: a twelfth of the backlog a tick (about 200 ms), drained within 9 ticks (150 ms) after `message.completed`, unless the turn ends first: `turnFinished()` makes every stream `.immediate`, so what is left of the last message appears at once (`MessageStreamStore.swift`, `turnFinished`). That burst is a single larger parse and layout, worth its own number. So report *received* and *shown* separately, and do not call pacing latency.
- **Reduce Motion, or no transcript on screen**: everything is shown per delta (`MessageStreamStore.swift:75-77`), so there are no ticks. Record the mode with each sample, or the two populations mix. GitHub's Macs have Reduce Motion on.
- **Scroll**: following pins the bottom; `folds.holds` stops following. Hitch rate should be split: streaming and following, streaming and held, scrolling at rest.
- **Code**: an open fence is chunks plus a plain tail; it becomes one text on close, a single large layout that deserves its own number.
- **Forms**: Mac = card; iPhone and iPad = lines; iPhone pages of 12 rows with neighbours mounted. Never pool the platforms.
- **Motion**: endless marks are Core Animation and invisible to main-thread numbers; what the window server spends was not measured either (D-419's record). `ActivityClock` ticks once a second through a `TimelineView` (`TranscriptView.swift:684-697`).

---

## 6. Gaps, constraints, and a shape that fits

### 6.1 What is missing

| Metric | Today | Smallest useful definition |
| --- | --- | --- |
| Time to first token drawn | none drawn; first item's start is derivable from stored rows (see "Missed by the first pass") | Send pressed → turn acknowledged → first delta received → first tick shown. Three parts, so the model's wait is not blamed on us |
| Tick cost | debug, offscreen, wrong form | main-thread ms per tick: reveal and parse, then the rest of the frame |
| Hitches while streaming | none | display-link gap time beyond the frame duration, ms per s, only while a stream is open |
| Scroll hitch rate | none | same, during a scroll phase |
| Thread open | `detailLoading`, reads only | selection → rows committed, with item count, characters, cold or warm |
| Re-evaluations | one counter | rows, blocks and projections per tick and per event |
| Memory | none in the app | footprint at open, per turn, after leaving |
| Hangs | harness only | main thread not answering for 250 ms and more |
| Idle CPU | by hand | CPU share over 10 s with an agent at work and nothing streaming |

### 6.2 Constraints

1. **"There is no telemetry"** (`README.md:3`), and spec lines 59 and 531. Local signposts and an on-device page change none of these; uploading does.
2. **Secrets and content** (AGENTS.md; spec :529 "collect the minimum diagnostic content needed"; D-035). Redaction "masks known shapes; it is not proof". So a performance record must be a **closed set of numbers and enums**, with no free text, thread id, title, path, command or model output. Do not lean on `LogRedactor`.
3. **"The UI never touches processes, sockets, files"**. `WorkspaceUI` may hold signposts and counters in memory; writing goes through an injected protocol, as `LocalPreferences` does (`LocalPreferences.swift:7-19`), or to the coordinator.
4. **Module rules**: `StreamingMarkdown`, `CodeHighlight`, `WorkspaceProtocol` and `WorkspaceClient` are Foundation-only. MetricKit belongs in the thin app targets.
5. **Flavours**: prod, beta, local, and the pinned private `hosted` one (`Sources/WorkspacePlatform/Flavor.swift:12`). Each has its own hub and data directory. Extra collection can default on in local and off in prod. Put the flavour in every record.
6. **Privacy manifest** (`Apps/iOS/B4App/PrivacyInfo.xcprivacy`): it declares name, email and user id for app functionality only. Uploading performance data would need `NSPrivacyCollectedDataTypePerformanceData` **[outside]** and matching App Store Connect answers. Its comment demands an accessed-API entry before using `UserDefaults` or system uptime. **It looks already out of date**: `UserDefaults.standard` is used in `Apps/iOS/B4App/MirrorHost.swift:224` and `Sources/WorkspaceUI/LocalPreferences.swift:15` (since `01c26e29`, 2026-11-04), while `NSPrivacyAccessedAPITypes` is empty and the file was last changed 2026-11-02 (`5de0d9c9`). Worth its own fix. Prefer `ContinuousClock` or `CACurrentMediaTime` (both in use) to `mach_absolute_time` or `systemUptime`, which are on Apple's required-reason list **[outside]**.
7. **Distribution**: the Mac app is notarized Developer ID, outside the App Store (D-051), so it gets no App Store or Xcode Organizer metrics; the iPhone is TestFlight. With one owner, Organizer's aggregates would be thin or empty **[outside]**. `MXMetricManager` delivers to the app itself about daily, so it is the useful half on iOS; what it delivers on macOS must be checked before planning on it **[outside]**.
8. **Observer cost**: the tab record had to throw out runs disturbed by the sampler, and D-423 found that copying the log to stderr took 31.5 of 76.7 test minutes. Record into fixed buffers; never log per tick.
9. **Statistics of one person**: a few devices and shared, loaded Macs (load averages of 500 occur). Percentiles need a sample count; store thermal state, low-power mode and display rate with them.

### 6.3 Consent precedent

The LangSmith preview (D-395, D-422, #523) sets the bar, and it is high:
- It is asked for **separately** from backup, off by default, with a CLI flag that must name the project (`--consent-project-id` with `--preview`, `ProjectSyncCommands.swift:26-45`).
- The Mac prompt says what may be sent, where, how often, for how long and what it costs (`Sources/Coordinator/HubSync/ProjectWatcher.swift:92-101`).
- Consent is bound to a **terms version** (`b4run-us-release-notes-v1`) and a content digest, and the server must echo both (`Sources/WorkspaceSync/HTTPHubAPI.swift:419-440`). State is checked again after every wait.
- It lives in the coordinator, not the UI; pausing ends it.

For performance data, carry over: off until asked, plain words on what is sent and where, a versioned list of fields, an off switch that also deletes. The per-submission approval does not carry over.

### 6.4 The hub as a sink

For: already authenticated per device, separate per flavour, owned by the user, and D-196's log-to-metric path works. Against: no route exists; a new one needs `Hub/API.md`, a contract fixture decoded in Swift and Rust, a limit in the WAF's terms, and a hub release. Sync tables are the wrong place: they replicate to every device, and `SyncColumns` must match triggers and migrations. The request log joins a device id to each call, so "anonymous" would be untrue; say "linked to your account".
The Mac could also relay: phone → its own hub → nothing else. **A local file or PostgreSQL table on the Mac, read by `doctor --json`, answers most questions with no privacy change.** It misses the phone.

### 6.5 Layers, cheapest first [proposal]

- **L0, counters in ordinary CI.** Rows, blocks, projections and parsed bytes per tick; the same at 20 and at 1,000 items. Deterministic, immune to load, and the repo already has the pattern. Do this first.
- **L1, linear checks.** Add `CodeFenceTimingTests` to CI (its filter omits it; it uses wall time, so it is less immune to load than the CPU-time suites) and add paragraph, table and list streaming tests by the same ratio method. Set `B4APP_TIMING_DIR` in CI and keep the JSON as an artifact.
- **L2, signposts in the app.** One `OSSignposter`, intervals for open, read, project, parse, tick, turn; events for first delta and first shown. Near-free when no tool listens; makes Instruments readable.
- **L3, replay benchmark.** A Release harness (iOS layout harness and macOS smoke harness) that replays recorded deltas at real cadence through `WorkspaceModel` into the *shipped* form, with a generalised `TabFrameProbe`. By hand, warn and never gate. Extend `docs-record`'s format to Codex and Claude, or use synthetic text with real timing.
- **L4, on-device summary.** Per-turn numbers in a small ring, shown in Diagnostics and in `doctor --json`: first token parts, tick p95, hitch ms/s, open time, rows, characters, footprint, version, flavour, platform, Reduce Motion. MetricKit payloads on the phone, a hang watchdog modelled on `FixtureTrace`.
- **L5, opt-in upload to the owner's own hub.** Only if L4 shows a phone problem that cannot be seen otherwise.

### 6.6 Open questions

1. Is on-device-only enough, or does the owner want the phone's numbers beside the Mac's? This decides whether the README line changes.
2. What budgets: 16.7 ms, or 8.3 ms on ProMotion? From our code, or the whole frame? The design's 16 ms was "My call".
3. Is a physical iPhone available for a trace? If builds reach it only through TestFlight, attaching Instruments is not possible, which favours L4 on the phone.
4. Does the current toolchain's `@Observable` skip equal assignments? It decides how bad `detail = current` is.
5. What does MetricKit deliver on macOS 26?

### 6.7 Not found or not checked

- Any search hit for crash upload, analytics or product telemetry in `docs/decisions`: none.
- Test environment's log retention: not set in `Infra/envs/test/main.tf`, so the default of 30 days applies.
- `Preview/` (the hosted preview service) was read only for its consent flow. I did not look for metrics in it.
- I did not verify any timing; every number is from the records cited.

---

## Verification

Second reader, 2026-12-31, same commit. Source, records and history were read; nothing was built or run.

| # | Claim | Verdict | Evidence |
| --- | --- | --- | --- |
| 1 | No performance instrumentation in the shipped apps | **Confirmed** | Grep of `Sources` and `Apps` for OSSignposter, os_signpost, MetricKit, MXMetric, XCTMetric, xctrace: none. No `Logger` in `Sources/WorkspaceUI`. `ThreadPager.swift:279,315` holds the only `CADisplayLink`; its `step()` lands tabs. `CACurrentMediaTime` in `BreathingLight` and `LayerMotion` places animations |
| 2 | The 16 ms release budget was never measured | **Confirmed**, count corrected | Design `:188`; records `2026-11-17:44` and `2026-12-12:65,91`. The report said three records; I found two. The plan (`docs/superpowers/plans/2026-11-17-streaming-text-foundation.md:854`) had said how: Release Mac app, fake Claude, 150 rows, Instruments |
| 3 | CI runs only parser and colouring timing, and keeps no numbers | **Confirmed** | `Scripts/test-swift.sh:50`; `ci.yml:253-258` sets only `B4APP_TEST_POSTGRES_DIR`. `CodeFenceTimingTests` (added `819e203f`, #304) is absent from AGENTS.md |
| 4 | The tick test understates and misrepresents tick cost | **Confirmed, and worse than stated** | No `card:` argument, whose default is nil; the 5 ms `RunLoop.main.run` is outside both timed spans; `ManualTicker`; debug. 478 ms failure at `2026-12-25-mac-window-columns.md:14`. Added: under Reduce Motion it does not time the reveal or parse at all |
| 5 | Release numbers need a harness, not `swift test` | **Confirmed**, with a gap | `2026-11-17:28`. Compiling only the parser's sources with `swiftc -O` also worked there, so pure modules need no harness. The Mac smoke harness mounts `WorkspaceRootView` (`SmokeApp.swift:48`) but has no Release run set up |
| 6 | The tab probe is proven and generalises | **Corrected in part** | Method and the 2,303 figure are right. "460 ms to nothing over 16.7" joins different windows, builds and host loads. Taps to live detail stayed at 364 ms median. It is proven for iOS Simulator switching only; use for streaming, scrolling or the Mac is a proposal |
| 7 | Every latency stamp point exists and none is timed | **Corrected in part** | The lines are as cited, and `at` is kept through `SessionService` and the relay. "None is timed" holds for the app, but turns and items are stored with creation times, so part of time to first token already has history. No single line marks "drawn": `tick()` is before layout and commit |
| 8 | The ticker is not aligned to the display | **Confirmed** | `RevealTicker.swift:27,36-41`: sleep 1/60 s, then work. Open item at the end of `2026-11-17`. The jitter is inferred, not measured |
| 9 | D-419's cost figures | **Confirmed**, "found only by hand" softened | 42.2% to 0.2%, 24.0% to 0.0%, debug, 12 s, one core. The records say how it was measured, not how it was noticed |
| 10 | Uploading contradicts README and spec; local measurement does not | **Confirmed**, wording narrowed | `README.md:3`; spec `:59`, `:531`. The spec says analytics and remote crash upload are not *required* and that product analytics are out of v0's scope. Only the README line is a flat statement that an upload would make false |
| 11 | The LangSmith flow is the consent precedent | **Confirmed** | `ProjectWatcher.swift:92-101`; `HTTPHubAPI.swift` `consentProject` checks project, terms and tree digest in the answer; `ProjectSyncCommands.swift`; D-395, D-422 |
| 12 | The iOS privacy manifest is out of date | **Confirmed** by the file's own rule | Empty `NSPrivacyAccessedAPITypes`; `UserDefaults.standard` at `MirrorHost.swift:224`, since `50f393e8` (2026-11-09); the `LocalPreferences` conformance is from `01c26e29` (2026-11-04); manifest last changed `5de0d9c9` (2026-11-02). `QRScannerView.swift:24` also uses it, in DEBUG only. Whether Apple would refuse a build was not checked |

Also corrected in place: thread open on the phone (read ahead, and a parse cache per page), the drain at a turn's end, and the note that no log carries a duration.

## Missed by the first pass

### 1. Part of the latency history is already stored

Nothing new has to ship to get a first baseline of the runtime's share of the wait.

- `Turn` has `createdAt` and `updatedAt`, `DisplayItem` has `createdAt` (`Sources/WorkspaceProtocol/Domain.swift:341-355,407-417`), all from `Timestamp.now()` with milliseconds, in the coordinator's PostgreSQL store and synced to the phone's mirror.
- An item is first written at `message.started` or `tool.started`, and the later upsert keeps that `createdAt` (comment at `SessionService.swift:2539`). Both the Codex and the Claude adapter emit `.messageStarted` (`CodexEvents.swift:75`, `ClaudeEvents.swift:571`).
- So for a turn: first assistant item's `createdAt` less `Turn.createdAt` is about "send recorded to first message begun". Item-to-item gaps give tool time. The app already ships a computation of this kind: `ThreadCard/StepTimes.swift` (D-409) works out each plan step's seconds from the same fields.
- Limits: it is when the message *began*, not its first text (an item can start empty); it is on the coordinator, so socket, main-actor queue, reveal and paint are not in it; a steered message has no turn of its own; imported history carries other times; `updatedAt` moves when an agent outlives the turn.
- Use: take the runtime's wait from these rows, and spend new instrumentation only on the app's side (delta received, first tick, first commit). A read-only aggregate with counts and percentiles needs no text and no upload.

### 2. A deterministic layout-loop detector that already runs in CI

`Tests/iOSLayout/Harness/FixtureTrace.swift:42-110`, `NavigationLayouts` (#449, D-377), is the strongest existing model for a render check that load cannot break.

- **The bug.** Opening a thread's Background page froze the iPhone. A `navigationDestination` whose value SwiftUI could never find equal to the last one (it held `@Environment` values or was an `if`) asked for a new layout on every layout, so the main queue was not served. Cut-down screens showed 791 to 6,137 layouts in 6 to 10 s against 13 to 15 with a plain struct (`docs/verification/2026-12-26-background-page-freeze.md`).
- **The measure.** It replaces `UIView.setNeedsLayout`, counts requests on the window's root view whose call stack has `NavigationAuthority`, and resets the count when a block posted to the main queue runs. `BackgroundPageTests.testPushingThePageSettles` fails at 20 or more between two served blocks. Before the fix 59 to 153; after it 3.
- **What it learned.** The first version counted *all* layouts and failed once in 4 with the fix, at a load average over 110, because an animation's frames also follow one another on a slow Mac. Counting work by its cause was stable; counting total work or time was not. UIKit's own "Observation tracking feedback loop detected" message missed most loops and is no measure.
- **For the plan.** The same idea fits the transcript: count layouts or `scrollTo` calls per tick between two served main-queue blocks. It would also be a test for the unexplained "main thread in layout passes" reports in section 3. The rule behind the bug (a view that holds the environment or a closure never compares equal) is a rendering lesson in itself.

### 3. Counters of view evaluations already exist, in tests

Section 2 says that row and block evaluations are not counted. That is true of the transcript, but the pattern for doing it is in the repo: `Tests/WorkspaceUITests/PhoneListViewsTests.swift` has a `Counter`, and probes whose `body` does `let _ = drawn.add()` (`ShellProbe`, `NewsProbe`, about lines 1422-1455), and `countsReads(of:)` (line 319), which counts a real view's redraws with no change to the app by replacing the model's injected `now` closure. `MacShellTests` counts how often the shell offers new menu actions. `DenseTranscript.projections` is under `#if DEBUG`, so a Release harness cannot read it. For L0, use injected closures or probes where possible, and DEBUG-only counters where not.

### 4. A memory and CPU benchmark exists, on the coordinator side

`syntheticResumeMeasurement` (`Tests/ClaudeAdapterTests/ClaudeTaskFoldTests.swift:444`, `B4APP_RESUME_BENCHMARK=1`) builds an 85 MB Claude session file and prints peak RSS and user CPU through `getrusage`. Its record (`docs/verification/2026-12-25-resume-task-memory.md`) shows peak RSS of 320.6 MB falling to 124.6 MB and user CPU from 4.37 s to 2.47 s, single observations in debug. It is not in AGENTS.md or CI. Two things to copy: a fresh process for each sample, since peak RSS never falls, and the plain statement that it "does not establish an app-wide memory bound". It does not measure the app.
