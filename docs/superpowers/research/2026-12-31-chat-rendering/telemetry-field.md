# Field measurement and telemetry for b4app's transcript rendering

Brainstorm, 2026-12-31. b4app read at `8c32e60e` (the worktree); a few points on `origin/main` (`3dd6359d`) are marked. Read only: nothing was built, run or timed.

Labels: **[code]** read in b4app source. **[sdk]** read in the headers of the installed Xcode's macOS SDK 26.5 (`MetricKit.framework`, `AppKit.framework`, `Foundation.framework`). **[report]** taken from a sibling report in this directory. **[inferred]** my reasoning. **[outside]** general knowledge of Apple platforms, not checked here.

Short paths: `UI/` = `Sources/WorkspaceUI/`, `WM` = `UI/WorkspaceModel.swift`. F1 to F4, P1 to P16 and U1 to U12 are the numbered suspicions in `b4app-state.md` section 3.

---

## 0. Short answer

1. **Start with one instrument: how long the main thread stays busy between two waits**, filed by what the transcript was doing (opening, streaming, settling, scrolling, idle). It is one `CFRunLoopObserver`. It works on both platforms and does not depend on where the work comes from (parse, projection, layout, commit, decode). The iOS test harness already uses the same hook (`Tests/iOSLayout/Harness/DrawnScreens.swift:17-24`, order 2,000,001, just after Core Animation's own observer) [code].
2. **Store wall time and the main thread's CPU time for each busy span.** The owner's Mac runs agents and compilers beside the app; load averages of 500 are on record. Wall time says what was felt, CPU time says what our code cost. Without the second number, field data from this Mac cannot be compared between builds.
3. **Keep it local.** Fixed histograms per build, held in memory, written through the existing `LocalPreferences` seam, shown in Diagnostics, copied as JSON. Then `doctor`. Nothing leaves the device, so `README.md:3` ("There is no telemetry.") stays true.
4. **MetricKit is worth adding, for hang stacks, on both platforms.** The SDK marks hang, crash and CPU-exception diagnostics as available on macOS 12 and later, and an overall hitch ratio on macOS 26 and iOS 26. What it actually *delivers* to a Developer ID app is unknown until tried.
5. **Two things make any field number useless today, and should be fixed with the first slice:** a packaged Mac build cannot be told from the next one (both are `0.1.6`), and no debug symbols are kept to read a hang stack with.
6. **Do not build upload now.** With one owner, Copy and the relay answer the phone question. The hub is changing (entitlements, self-service beta), so other people's devices may come; then upload becomes a real question, and section 6 has a design to hold until that day.

First slice: section 8. Owner's questions: section 9.

---

## 1. Facts that shape the design

### 1.1 What I checked and what it changes

| Fact | Source | Consequence |
| --- | --- | --- |
| No signpost, MetricKit or hitch code in `Sources` or `Apps` | [report], confirmed by several | A clean start |
| `LocalPreferences` is an injected `Data`-by-key store on the model; both apps pass `UserDefaults.standard` | `UI/LocalPreferences.swift:7-19`, `Apps/macOS/B4App/B4AppMac.swift:17`, `Apps/iOS/B4App/MirrorHost.swift:224` [code] | A durable store exists on both platforms without the UI touching a file. Each flavour is its own bundle, so stores are separate already |
| `DiagnosticsView` exists on Mac and iPhone (`SettingsPage.allCases`) | `WM:35-39`, `UI/DiagnosticsView.swift` [code] | One section serves both |
| `diagnostics.read` is answered by the coordinator, or by the phone's `MirrorTransport`, and never by the app | `Sources/Coordinator/Router.swift:198`, `MirrorTransport.swift:1083` [code] | `doctor` cannot see render numbers unless the app hands them over |
| `DiagnosticsService` is shared by every account; `diagnostics.read` needs no account | `Sources/Coordinator/Diagnostics.swift:8-13`, `Router.swift:145-153` [code] | The right owner for device-level numbers. PostgreSQL is per account, so it is the wrong place |
| Every optional field of `DiagnosticsReport` is "absent in older reports" | `Sources/WorkspaceProtocol/Domain.swift:638-669` [code] | Adding `performance:` follows an existing pattern |
| A packaged Mac app has `CFBundleShortVersionString` and `CFBundleVersion` both from `CoordinatorVersion.current` (`0.1.6`) | `Scripts/package.sh:44,251`, `Version.swift:5`, `project.yml:20-21` [code] | **Two Mac builds a week apart look the same.** The iPhone build number is the UTC time, `yymmddHHMM` (`upload-ios.sh:39`), so it is fine |
| `package.sh` never mentions a dSYM; `upload-ios.sh:67` removes the last archive before making a new one (it does upload symbols, `:119`) | [code] | A hang stack from last week's build could not be read locally |
| `TranscriptView` observes the scroll geometry; there is no scroll-phase observer | `UI/TranscriptView.swift:237-256` [code] | "Scrolling" needs `onScrollPhaseChange` (new) or the `folds.holds` flag (exists) |
| `DenseTranscript.projections(of:)` is `#if DEBUG` and keyed by thread id | `UI/DenseTranscript.swift:195-208` [code] | It cannot ship as it is; a field counter must be a plain integer with no thread |
| `desync` fires for `.gap` and `.epochChanged`; the model discards which | `Sources/WorkspaceClient/WorkspaceClient.swift:228-236`, `WM:2592-2594` [code] | F3's frequency costs one counter |
| `MessageStreamStore.turnFinished()` sets `.immediate`, then completes | `UI/Streaming/MessageStreamStore.swift:103-110` [code] | The size of the final burst (U4, P13) can be read there |
| `ThreadPager` is the only shipping user of a display link | [report] | A second permanent link would be new cost; see 3.3 |

### 1.2 MetricKit, from the headers

This corrects "what does MetricKit deliver on macOS" from pure unknown to a smaller unknown.

| Item | iOS | macOS | Note |
| --- | --- | --- | --- |
| `MXMetricManager`, `MXMetricPayload` | 13 | 12 / 10.15 | "can be expected at least once per day when conditions permit"; not guaranteed |
| Hang diagnostic (`MXHangDiagnostic`: duration and call stack tree) | 14 | 12 | The one that matters |
| Crash and CPU-exception diagnostics | 14 | 12 | CPU exceptions might have caught D-419 (42% of a core); the system's threshold is not in the header |
| Launch *diagnostic* | 16 | **unavailable** | Launch *metric* histogram exists on both |
| `signpostData` on a diagnostic | 17 | 14 | Signpost records attached to a hang: they can say which phase it fell in |
| `scrollHitchTimeRatio` | 14 | 11 | "only applies to UIScrollViews": expect nothing on the Mac |
| `hitchTimeRatio` | 26 | 26 | "during tracked animations"; "many animations are tracked by default". Whether SwiftUI scrolling and streaming count is not said |
| Custom interval histograms and `cumulativeHitchTimeRatio` (`mxSignpost`, `mxSignpostAnimationIntervalBegin`) | 13 / 15 | 10.15 / 12 | "MUCH MORE EXPENSIVE THAN NORMAL" signposts, and the system limits how many it processes. At most one per reply, never per tick |
| Exit counts (memory, watchdog, bad access) | 14 | 11 | Marked available on both; some reasons are iOS ideas |
| Metadata | 13 | 12 | Includes region format, device type and OS version. Drop the region |

Availability in a header is not delivery. b4app's Mac app is notarized Developer ID, not App Store. Whether macOS delivers payloads to it needs a one-day trial.

### 1.3 Rules this must obey

- **README and spec.** `README.md:3` says "There is no telemetry."; spec lines 59 and 531 put product analytics out of scope and say none is required. Local numbers break neither. Any upload makes the README line false.
- **The UI never touches files or sockets.** The recorder writes through `LocalPreferences`; MetricKit files belong to the app targets; anything for `doctor` goes through `WorkspaceClient`.
- **Redaction is not a defence.** D-035: the redactor "masks known shapes; it is not proof". So content must be impossible by type.
- **The hot path.** Threadplane's stamps "are kept apart from the snapshot, so they cause no transcript render" (#1651) [report]. The recorder must not be `@Observable`, and no transcript view may read it.
- **The iOS privacy manifest already misses an entry for `UserDefaults`** (`Apps/iOS/B4App/PrivacyInfo.xcprivacy`, empty `NSPrivacyAccessedAPITypes`, against its own comment) [code]. Writing more through `UserDefaults` makes that fix due. It is a separate, small pull request.

---

## 2. The questions, and the decision each would drive

A metric with no decision beside it should not be collected.

| # | Question | Metric | Decision it drives |
| --- | --- | --- | --- |
| Q1 | Is streaming smooth in real use, on the real window with the card? | Busy spans over budget while streaming, wall and CPU, per platform | Whether to work on ticks at all (P5, P7, P8), or leave them |
| Q2 | Does it get worse with long threads? | Same, split by size band | Whether projection caching (P2) comes before anything else |
| Q3 | How long does opening a thread take, and which part? | Open: read, publish, first settled layout; cold or prepared; size band | Paging the read, against caching parses, against fewer first rows (P4) |
| Q4 | Of the wait after Send, how much is ours? | Send → accepted → first delta → first shown | UI work, against a better waiting state (U12) |
| Q5 | How large are the owner's real threads? | Census: items, turns, characters per thread | Fixture sizes for every benchmark; whether windowing ever matters |
| Q6 | Does the event stream lose its place? | `desync` by reason; re-reads per hour | Priority of F3 and F4 |
| Q7 | How much work does one tool step cost? | Projections and detail changes per turn, against tool events | P2 and P3 |
| Q8 | Is the app quiet when nothing happens? | Busy share while idle, and while a turn runs with no text | Catches the next D-419 |
| Q9 | Did this release make it better or worse? | All of the above per build, beside the last build | Ship, or go back |
| Q10 | What was running when it froze? | MetricKit hang stacks, and the phase | The two unexplained one-minute freezes on record |
| Q11 | Is text dumped at the end of a reply? | Characters shown by `turnFinished()` in one step | U4, and tuning of 12 and 9 (U5) |
| Q12 | Does memory grow over a day? | Footprint at open, after 10 and 50 turns; peak from MetricKit | Bounding `settled` and the coordinator's `streamed` |

---

## 3. The wide list

Not censored. **S** marks options treated in section 4.

**In-app instruments**

1. **S** Main-loop meter: busy spans per phase, wall and CPU.
2. **S** Per-turn stage record: send, accepted, first delta, first shown, last delta, settled, outcome.
3. **S** Thread-open record.
4. **S** Work counters: projections, card builds, detail changes, reads by reason, settled parses, `desync`.
5. Tick lateness from the reveal ticker itself: the gap between two `tick()` calls. Free, since the ticker already runs.
6. Display-link gap histogram while streaming or scrolling.
7. **S** Idle and working busy share (falls out of 1).
8. Reveal backlog high-water mark; final burst size.
9. Scroll intent: how often the reader leaves the end while a reply streams, "Jump to latest" presses, how long they stay away.
10. **S** Scroll faults: a held reader's first row moved with no input (F1), or a pressed line left the window (F2). Count of a broken rule, not a time.
11. Visible steps per reply, to find "arrives in lumps" (B4 threads against Codex and Claude).
12. Block-kind mix per reply: tables, lists, fences, longest paragraph (as bands).
13. Memory footprint samples.
14. Hang watchdog: a background thread pings the main queue and samples its stack, as `FixtureTrace.watchMainThread` does in the harness.
15. Last-phase marker, to see after an unclean exit what the app was doing.
16. Live `body` evaluation counts for rows and blocks.
17. Input latency: key press to composer text; click to selection drawn.
18. Core Animation commit time, GPU time and window-server cost.
19. Energy: package power or battery drain.

**System-provided**

20. **S** MetricKit diagnostics: hang, crash, CPU exception.
21. **S** MetricKit daily metrics: hang histogram, launch, hitch ratio, memory, exits.
22. MetricKit custom animation interval per reply, for a system-measured hitch ratio.
23. **S** `OSSignposter` intervals for Instruments, on by default.
24. Xcode Organizer's aggregates for TestFlight (thin with one user).
25. `log collect` or `sysdiagnose` by hand.

**From data already stored**

26. **S** Thread census from PostgreSQL, counts and lengths only.
27. **S** Runtime wait from `Turn.createdAt` and the first item's `createdAt`, over all past turns.
28. How often `turn.finished` follows `message.completed` within 150 ms.

**Where it goes**

29. **S** Diagnostics section, with Copy.
30. **S** `agent-workspace doctor --json`, through the coordinator.
31. A floating developer overlay in the local flavour: last tick, worst span, phase, rows.
32. "Report a stutter": a menu item that marks this moment and keeps the last 30 s of spans.
33. **S** Phone to Mac through the relay, stored on the Mac only.
34. Phone to Mac by Copy and Universal Clipboard, or a share sheet.
35. A synced table, so every device sees all numbers.
36. **S** Opt-in upload to the user's own hub, as rows.
37. Opt-in upload to the hub, as one log line only (D-196's log-to-metric path).
38. A third-party service (Sentry, PostHog, OpenTelemetry collector).
39. A TestFlight feedback attachment with the summary.
40. An agent that reads `doctor --json` weekly and says what changed.

**Dismissed, with the reason**

- 6: a permanent link on top of the ticker costs a wake per frame, may hold a ProMotion display at a higher rate [inferred], and reports scheduling only. Better in the lab harness, where `TabFrameProbe` already does it.
- 14: MetricKit gives stacks without our own sampler. Reconsider if macOS delivers nothing.
- 16: belongs in tests (deterministic, by cause). Field counts of bodies are noise.
- 18, 19: no per-process API that is honest and cheap. Use Instruments.
- 24: too few users.
- 35: sync tables replicate to every device, need equal columns in triggers, migrations and `SyncColumns`, and D-424 now meters them. Wrong tool.
- 38: a new processor of the owner's data, a dependency and a privacy change, for one user.
- 9 and 17: product analytics in part. Keep 9 only as the fault counter in 10.

---

## 4. The serious options

### A. Main-loop meter (1 and 7)

**Measures.** The run loop's `afterWaiting` to `beforeWaiting` is one busy span: every main-actor job, event, layout pass and commit in it. If a span is longer than a frame, no new frame could start in that time.

**How.**
- `CFRunLoopObserverCreateWithHandler` on the main loop, `.commonModes`: one observer for `.entry`/`.afterWaiting` at the lowest order, one for `.beforeWaiting`/`.exit` at order 2,000,001, so that Core Animation's commit (order 2,000,000) is inside. `DrawnScreens.swift` has the second half working on iOS [code].
- New `UI/Performance/MainLoopMeter.swift`, a main-actor class, not observable. Clocks: `ContinuousClock` for wall time, `clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)` for CPU, as `ParserTimingTests.swift:114` does.
- A phase, set by what already knows it:

| Phase | Set when |
| --- | --- |
| `opening` | `openThread` changes `selectedThreadId`, until the first wait after the detail's rows were laid out |
| `streamingFollowing`, `streamingHeld` | a stream has backlog or is accepting; `folds.holds` decides which |
| `settling` | 1.5 s from the turn's end: drain, refetch at 200 ms, the 0.5 s settle and the 0.35 s spring |
| `scrolling` | a scroll phase that is the reader's, with no stream (`onScrollPhaseChange`; later slice) |
| `working` | a turn runs and no text streams |
| `idle` | none of these and the window is visible |
| `hidden` | occluded, minimised or in the background |

- Per phase, two 14-bucket histograms (wall and CPU), with upper edges in ms: 1, 2, 4, 8.33, 12, 16.67, 25, 33.3, 50, 100, 250, 500, 1,000, and above. The edges include one frame at 120, 60 and 30 Hz, so the budget can be chosen later. Also: time in the phase, summed time beyond 16.67 ms, the maximum, and the sample count.

**Reported as** "ms over budget per second of streaming", with maximum and count. Do **not** call it a hitch rate: it sees the main thread only, not the render server or the GPU, and two short spans in one frame look fine when they are not.

**Overhead [inferred].** Two callbacks and four clock reads per loop turn; some hundreds of turns a second while streaming. It should be far below 0.1% of a core. Prove it by running the harness with the meter on and off.

**Noise.** The loaded Mac is the main source. Wall and CPU together separate "we were slow" from "we were not scheduled". Also tag each turn with a load band (load average divided by cores: under 1, 1 to 2, 2 to 5, above), thermal state and low-power mode.

**Traps.**
- Menus, live resizing and modal sheets run nested loops: count depth and close the outer span at `.entry`.
- A span also holds unrelated work (the sidebar, for example). That is right for "what was felt" and wrong for blame. Blame needs D or signposts.
- On macOS 26 SwiftUI may draw in a later loop turn than the state change. The meter still counts it, since it counts every turn; do not attribute it to one tick.
- **Validate by fault injection first** (lesson J11): a deliberate 40 ms stall must land in the 33 to 50 bucket in the right phase, and a stall by `sleep` must show wall without CPU.

**Privacy.** Numbers only. **Decides** Q1, Q2, Q8, Q9.

### B. Turn stages (2)

**Measures.** Per turn, on a monotonic clock: `sendPressed` (`WM.send`, about `:2281`, and `relaySend`, `UI/SendState.swift:431`), `accepted` (the send returned), `firstEvent`, `firstDelta` (`WM:2806-2813`), `firstShown` (first `reveal` in `MessageStream`), `lastDelta`, `settled` (first wait after the `settling` phase). Plus closed enums: outcome (finished, stopped, failed, abandoned), runtime kind, stream kind (`delta` or `reread`), pacing (paced, immediate), form (`card`, `line`), steer or new turn.

**How.** An unobserved dictionary in the recorder, keyed by thread in memory; the key is never stored. The finished record goes to a ring of the last 100.

**Rules.**
- *Received* and *shown* stay apart. The reveal is late on purpose, about 150 to 200 ms; it is pacing, not latency.
- A missing stage is absent, never zero. B4 replies have no delta today (P1): `streamKind = reread` and no `firstDelta`. Without that tag B4 threads look perfect.
- Stopped and failed turns are recorded with their outcome. Threadplane loses them in one adapter and calls them normal in the other [report].
- Never subtract times made on two devices.
- `firstEvent` matters because Claude's reasoning arrives whole (U12).

**Overhead.** A few clock reads per turn. **Noise.** The model's own time is most of it, so report the parts, never only the sum. **Privacy.** Send times would reveal working hours: store durations only, with the day at most. **Decides** Q4, Q11.

### C. Thread open (3)

**Measures.** From `openThread` to: read answered, detail published (`detail = next` in `loadDetail`), first wait after rows were laid out. Tags: `prepared` (an iPhone tab opened with a read-ahead), form, rows drawn, item band, character band, first or repeat open since launch.

**How.** Stamps in `openThread` and `loadDetail`; the last from the meter: the first `beforeWaiting` at least one loop turn after the publish. Without a separate stamp before it, the owner's draft save (awaited first, `WM:1522-1535`) would be blamed on the read.

**Traps.** `loadDetail` also runs for a refresh of the open thread, with the same function: tag only calls from `openThread`. An open that another replaces is `superseded`, not slow.

**Decides** Q3, which has the most visible effect of all.

### D. Work counters (4)

**Measures.** Plain integers per turn and per hour, all at existing single lines of code:

| Counter | Where | For |
| --- | --- | --- |
| Projections | `DenseTranscript.entries` | P2, P6 |
| Card builds | `WorkCard.of` | P2 |
| `detail` changes, by event kind | `applyToDetail` (`WM:2858`), `refetch` (`WM:2230`) | P2, P3 |
| Live-output events | `.toolStarted` for an item already known | P3 |
| Thread reads by reason: open, refetch, peek, reconcile | the callers | P9 |
| `desync` by reason | `WM:2592-2594` | F3 |
| Settled parses | `settledParses`, already in release code | P4 |
| Final burst, characters | `turnFinished()` | U4 |

**How.** `entries` and `WorkCard.of` are pure functions, also called by previews and neighbours. Count at the *caller* (`TranscriptContent.body`, `ThreadCardView.body`), not inside, or the counts mix. Both writes are to an unobserved object, which this code already does knowingly in `body` [report].

**Overhead.** Nil. **Noise.** None: counts do not depend on load. That makes them the best field signal for a regression, and the same counters serve the CI work-count tests (lesson J16). **Decides** Q6, Q7. They also show whether a fix worked.

### E. Broken-rule counters (10)

**Measures.** Not a time but a fault: while a reader holds the view, the first visible row's position in the window moved more than 2 pt in a pass with no input (F1); a line the owner pressed is not among the drawn entries after it opened (F2).

**How.** F2 is pure and cheap: check the entries after `toggle`. F1 needs a marker row's frame, so geometry work during scroll; keep it to Debug and local builds until its cost is known.

**Decides** whether F1 and F2 happen in life, and whether they stay fixed. **Note:** failing tests should come first. This is a guard afterwards, not the proof.

### F. Storage and build identity

**Shape.** One `Codable` value, `PerformanceReport`, under one preferences key:
- cumulative histograms and counters for each of the last **6 builds**, split `quiet` and `loaded`;
- the last **100** turn and open records;
- the **10** worst spans, each with phase, durations and day.

By build, not by day, because the question is "did this build change it". Histograms add up, so they can be merged. My estimate is 40 to 60 KB of JSON at most; measure it, and cap it in code by dropping the oldest build.

**Writes.** After a turn or an open, at most once in 30 s, and when the app goes inactive or quits. Never on a tick. `UserDefaults` is meant for small values; if the size grows, inject a second `LocalPreferences` backed by a file from the app target, with no change to the UI.

**Build identity.** `0.1.6` is not enough. Use the UUID the linker puts in each executable (`LC_UUID`), which changes with the binary, beside version and build number. MetricKit's stack trees name the same binary UUID [sdk], so stacks and numbers join. No packaging change is needed. A Debug build's UUID may identify a stub rather than the code [outside]; tag Debug and keep only its latest.

### G. Diagnostics section and Copy (29)

**What the owner sees.** One "Performance" section at the end of `DiagnosticsView`, read from the model (not from `model.diagnostics`), so it shows with no coordinator. For this build and the one before:

```
Performance                         this build      build before
Opening a thread (median, worst)    n=41            n=212
Send to first word, our part        ...
Streaming: over budget, ms per s    ...
Longest pause                       ...
Lost its place in the event stream  ...
```

- Every line carries its sample count. Under 20 samples it shows median and worst, no p95. No samples reads "Not measured", never 0 (lesson K8).
- Percentiles from buckets are the bucket's upper edge, written "under 25 ms".
- Buttons: **Copy** (the JSON, exactly what is stored) and **Clear**.
- Limits in the footnote: "Main thread only."

**Traps.** On iOS, `LLAFacts` and the settings sheet exist already. Drawing the page must not change what it measures: read the report once on appearing, and do not observe.

### H. `doctor --json` (30)

**Why.** An agent working on b4app reads `doctor --json`, not a settings page. That makes field numbers part of ordinary work.

**How.** A new method, `performance.report`: the Mac app sends its `PerformanceReport` after it writes it; `DiagnosticsService` keeps the latest and returns it as `DiagnosticsReport.performance`.
- `Router.needsAccount` must place it (false); `isMutation` must place it. It only replaces a value, so a repeat is harmless.
- **The coordinator outlives the app, and the CLI is used while the app is closed.** So the coordinator keeps one JSON file in its data directory (`performance.json`, owner-only), not a table: PostgreSQL is per account, and a table brings a migration.
- `doctor` prints five lines; `--json` gives all. Everything is decoded by the closed type first, so a strange app cannot put text there.
- The report says when it was received; an old one must not look current.

**Overhead.** One small message in 30 s at most. **Decides** nothing by itself; it makes the rest used. Threadplane's weekly report was "Unavailable" in every row and nobody saw it: an unread number is only a cost.

### I. MetricKit (20 to 22)

**Measures.** Hangs with stacks, crashes, CPU exceptions; daily hang and launch histograms, memory peak, exits, `hitchTimeRatio`.

**How.** A small `MXMetricManagerSubscriber` in each app target (`AppDelegate` in both), added at launch. It hands `WorkspaceUI` only a closed summary: hang durations in buckets, counts by kind, the ratio, the peak. Raw diagnostic JSON goes to a folder of the app's own (Mac: the data directory's `logs/metrickit`; phone: Application Support), at most 20 files and 5 MB, oldest first out. Diagnostics shows "3 hangs, longest 2.4 s" and a "Reveal" or share button.

**Platform.** Both, by section 1.2. Delivery is about daily and concerns the past, so it cannot confirm a fix the same day. Payloads are per bundle id, so per flavour.

**Signposts and hangs.** If the phases of A are also emitted as intervals on `MXMetricManager.makeLogHandle(category:)`, a hang's `signpostData` may name the phase it fell in [sdk for the field; inferred for the use]. Emit phase changes only: the header warns twice about cost and volume.

**Needs symbols.** Stacks are offsets into a binary UUID. Keep the dSYM of every packaged and uploaded build (for example `dist/symbols/<uuid>`), or option I gives numbers one cannot read. `package.sh` and `upload-ios.sh` each need a line or two.

**Overhead.** None that we control. **Noise.** The system decides what is a hang. A Mac at load 500 hangs for reasons that are not ours; compare with A's CPU time. **Privacy.** Stacks hold symbol offsets, not variables. Exception reasons and termination text are free text: **never in the closed summary, never uploaded**; `regionFormat` is dropped. **Decides** Q10, Q12.

### J. `OSSignposter` intervals (23)

**Measures.** Nothing by itself; it makes Instruments readable and gives the lab harness its phases.

**How.** One `OSSignposter` (subsystem `com.cacheplane.b4app`, category `transcript`) used by the same recorder: `open`, `read`, `project`, `card`, `parse` (around `parser.push` in `MessageStream`, not in the Foundation-only parser), `turn`. Names are `StaticString`; metadata is integers. **Overhead** is very small with no tool attached [outside]. **Decides** nothing alone; it explains what A reports. Same seam, so the lab and the field speak of the same intervals.

### K. Census and past waits from stored rows (26 to 28)

**Measures.** Real thread sizes (items, turns, characters, steps per turn, longest reply, share with tables or long fences) and, for every past turn, `Turn.createdAt` to its first assistant item.

**How.** A read-only query in `WorkspaceStorage`, behind an explicit `agent-workspace doctor --census`, never on a timer: it reads every row of `displayItems`. Counts and lengths by role and type, as percentiles and bands. SQL reads `length("payload"->>'text')` and returns no text. Times in rows are ISO strings with milliseconds.

**Traps.** Imported history carries other times; steered messages have no turn; an item starts before its first text; `updatedAt` moves when an agent outlives the turn. **Noise.** None. **Privacy.** It reads the owner's own data on their own Mac and prints numbers; the owner should still say yes. **Decides** Q5, and gives half of Q4 with no new instrument. **The cheapest useful number in this document.**

### L. Phone to Mac over the relay (33)

**Measures.** The phone's report beside the Mac's in `doctor`.

**How.** Another `RelayMethod` (it has nine), `performance.report`, handled as in H and stored by the coordinator per device *kind* and build, not by device name. The hub passes frames in memory and stores nothing.

**For:** no new route, table or retention. **Against:** it needs a hub release, since the hub's method list is a closed enum and it routes each method by thread (`Hub/crates/b4hub-core/src/relay.rs:75-91`), which a device report does not have; a change to `Tests/Fixtures/sync/relay.json` in both languages, and the numbers do pass through a server, even if it is the owner's. So it needs its own sentence in the README. **Until then:** Copy on the phone, paste on the Mac. For one owner that may be enough for good.

### M. Opt-in upload to the hub (36, 37)

Not recommended now. The design is in section 6, so that a later decision starts from something concrete.

---

## 5. Schema: one closed contract

Threadplane's list is closed by name and length, yet `model`, `provider` and `errorClass` are free strings of up to 128 characters, and its browser path skips the check [report]. Swift can do better: **a type with no `String` in it.**

```swift
// Sources/WorkspaceProtocol/PerformanceReport.swift (Foundation only)
public struct PerformanceReport: Codable, Sendable, Equatable {
  public var schema: Int                    // 1
  public var platform: Platform             // mac, phone, pad
  public var flavor: FlavorTag              // prod, beta, local, hosted
  public var builds: [BuildSummary]         // at most 6
  public var recent: [Record]               // at most 100
  public var worst: [WorstSpan]             // at most 10
}
public struct BuildSummary { /* version triple, build: Int, binary: UUID, debug: Bool,
  firstDay: Int (yyyymmdd), phases: [PhaseSummary], opens, turns, counters */ }
public struct PhaseSummary { /* phase, load, form, durations, wall: Histogram, cpu: Histogram */ }
public enum Record { case turn(TurnStages), open(OpenStages) }
```

**Rules**
- Enums decode an unknown value to `.unknown`, so an older reader keeps working and no foreign text passes through.
- Durations are whole microseconds. Sizes are bands (1 to 12, 13 to 50, 51 to 200, 201 to 1,000, 1,001 to 5,000, more), not exact numbers.
- Every optional is absent when not observed.
- Days, not times.

**Fixture.** `Tests/Fixtures/performance/report-v1.json`, beside the other contracts. Tests:
1. It decodes and encodes back to the same JSON.
2. **No free text:** walk the encoded JSON; every string must be an enum's raw value or a UUID, and every key must be in a list in the test. Positive control: a type with a string field must fail the walk.
3. Caps hold: 10,000 records in, 100 out; the size stays under the limit.
4. **Silence:** a model that streams a whole turn over a fake transport sends no performance method (until H lands), and nothing else than the one preferences key is written.
5. If M ever lands, the hub decodes the same file in Rust with unknown fields refused.

**Taxonomy.** Names say what the owner did: `open`, `turn`, `scroll`, `idle`. Not `render_perf_event_v2`. A new metric needs a row in section 2's table; that is the test for adding one.

---

## 6. If numbers ever leave the device

Recorded for a later decision. The trigger should be a second person's device, or a phone problem that Copy cannot show.

**Is that near?** D-416 (self-service beta), D-424 (entitlements: "Anyone with a passkey or an Apple ID can sign in to the hosted hub") and the operator commands (#535) on `origin/main` say the hub is being readied for others. Then the owner cannot walk over and press Copy.

| Point | Proposal |
| --- | --- |
| Sink | The account's own hub, never a third party. `local` → `localhost`, `beta` → the test hub, `prod` → production. `hosted` (pinned, private): off, no switch |
| Form | A separate `POST /v1/performance`, at most 16 KB, once a day, the closed summary only: no `recent`, no `worst`, no stacks |
| Storage | Its own table under row-level security, not a sync table, 90 days, erased with the account. The cheaper form is one structured log line turned into a CloudWatch metric (D-196's path). It needs no migration, but log lines also carry the device id and live 90 days in prod (`Infra/envs/prod/main.tf:47`), and cannot be erased on request. I prefer the table |
| Wording | "Linked to your account." The hub knows who sent it; "anonymous" would be untrue |
| Consent | Off. Never prompted. A switch in Diagnostics, with **the exact JSON to be sent shown above it**. Kept per device: `viewSettings` syncs, so consent must not live there |
| Terms | A version string bound to the field list, as the LangSmith preview binds consent to its terms (D-395, D-422). A new field makes a new version and the switch goes off until agreed again |
| Withdrawal | Turning it off stops sending **and** deletes what the hub has |
| Failure | One attempt, 3 s, no queue, no retry before the next day. Loss is acceptable |
| Sampling | None by event. If ever needed, by device and week, whole reports, with the rate in the report |
| Also changes | README line 3; `NSPrivacyCollectedDataTypePerformanceData` in the manifest [outside] and App Store Connect's answers; `Hub/API.md`; a decision record |

The precedent sets a high bar: the LangSmith prompt names the folder, what may be sent, where, how often, for how long and at what cost (`Sources/Coordinator/HubSync/ProjectWatcher.swift:92-97`). The warning example is Threadplane's install script, which sends a git name and email by default, from the same library as its clean events.

---

## 7. What not to collect

- **Any text:** messages, titles, commands, tool names or arguments, model output, paths, URLs, project or server names, error messages.
- **Any id:** thread, turn, item, account, device, native session. In memory only, as a key.
- **Hashes of the above.** A hash of a path is still a path to anyone who can guess it.
- **Exact sizes together with times.** Bands and days.
- **Clock times of turns.** They are the owner's working hours.
- **Model names** in version 1. The runtime kind is enough for rendering. A model name is a free string from outside.
- **Clicks, screens visited, feature use.** Product analytics; the spec rules it out.
- **Typing cadence.** Not even as a histogram.
- **Raw stacks or exception text in anything that is not the owner's own folder.**
- **Per-tick logs.** D-423: copying the log cost 31.5 of 76.7 test minutes [report].
- **A number nobody reads.** If a metric has decided nothing after two releases, delete it.

---

## 8. Ranking and first slice

Value is for the decisions in section 2. Cost includes tests and records.

| Rank | Option | Value | Cost | Why here |
| --- | --- | --- | --- | --- |
| 1 | **A** Main-loop meter | High | Small to medium | One hook answers Q1, Q2, Q8, Q9 on both platforms |
| 2 | **K** Census and past waits | High | Small | No instrument, answers today, sets every fixture's size |
| 3 | **C** Thread open | High | Small, once A exists | The delay most likely to be felt |
| 4 | **D** Work counters | High | Small | No noise; shared with CI |
| 5 | **F + G** Store, build identity, Diagnostics, Copy | Needed by all | Small to medium | Without it nothing is read |
| 6 | **I** MetricKit hangs, with symbols kept | Medium to high | Small, plus a trial | The only field source of stacks |
| 7 | **B** Turn stages | Medium | Medium | Many paths: Mac, relay, steer, start, stop |
| 8 | **H** `doctor --json` | Medium | Small to medium | Makes agents use the data |
| 9 | **J** Signposts | Medium | Very small | Add with the lab harness |
| 10 | **E** Broken-rule counters | Medium | Small (F2), medium (F1) | After the fixes |
| 11 | **L** Phone over the relay | Low to medium | Medium | Copy may do |
| 12 | **M** Upload | Low today | Large | Only with other users |

### The first pull request

**"Measure the main thread while a thread opens and streams, on this device only."**

1. `Sources/WorkspaceProtocol/PerformanceReport.swift`: the closed type, the histogram, the fixture and its tests.
2. `Sources/WorkspaceUI/Performance/`: `MainLoopMeter` (injected clocks), and `PerformanceRecorder` (phases, one open record, writing through `LocalPreferences`). Unobserved, owned by `WorkspaceModel`.
3. Phases `opening`, `streamingFollowing`, `streamingHeld`, `settling`, `other`, and `hidden`. Not `scrolling`, `working` or `idle` yet.
4. Four counters only: projections, `detail` changes, thread reads by reason, `desync`.
5. Build identity by binary UUID.
6. The Diagnostics section, with Copy and Clear.
7. A decision record: local only, the closed list, the section 7 list, and "README line 3 stays true".

**Left out on purpose:** turn stages, `doctor`, MetricKit, signposts, upload.

**Tests.** Pure histogram and cap tests; the no-free-text walk with its control; phases from a scripted event sequence; an injected stall in a hosted run loop that lands in the right phase and bucket; a proof that recording re-evaluates no transcript view (beside `aTokenDoesNotRerunTheGrouping`). No test asserts a time.

**Done when**
- a `sleep` stall shows wall time without CPU time, and a busy loop shows both;
- the meter's own cost, on against off, is measured once in a Release harness and recorded: target under 0.1% of a core while streaming;
- the owner has used the build for a day on both devices and pasted both reports into the gate record. That is also the baseline for all later work.

**Beside it, in small pull requests of their own:** the census (K), since it needs no app build; the `UserDefaults` entry in the privacy manifest; keeping dSYMs.

**Next, in order:** MetricKit trial (start early: it needs days to answer whether macOS delivers); turn stages; `doctor`; signposts with the lab harness.

### What would make me stop

- If after two weeks the streaming phases show almost nothing over budget on a quiet Mac, P5, P7 and P8 are closed as "not felt", and work goes to opening and tool events.
- If wall and CPU disagree widely nearly always, field wall times on this Mac are useless; keep counters and CPU, and take wall times from the phone and the lab.

---

## 9. Questions only the owner can answer

1. **Is "local numbers, no upload" the line?** If yes, should `README.md:3` stay as it is, or say so more exactly: "Nothing about how the app is used or performs leaves your devices"?
2. **May a read-only census count your stored threads** (numbers only, printed on your Mac)?
3. **Is Copy on the phone enough,** or should the phone's numbers reach the Mac by themselves, passing through your hub?
4. **On for everyone, or only in local and beta?** I suggest on in every flavour, since it is local and prod is where you work. The `hosted` build could be off.
5. **Will other people use b4app soon?** That is the trigger for section 6, and the reason to have no account data in the report from the first day.
6. **What is smooth enough?** 16.7 ms everywhere, or 8.3 ms on ProMotion? The histogram allows both; the page needs one.
7. **Is a visible page wanted, or only JSON for agents?** Only JSON makes the first slice about a third smaller [estimate].
8. **May MetricKit's raw hang files stay on the device?** They hold stack offsets, and for crashes a system text.
9. **Should Clear also run at sign-out?** The numbers belong to the device and name no account, so I would say no.

---

## 10. Not established

- Whether macOS delivers MetricKit payloads to a Developer ID app; what `hitchTimeRatio` counts for SwiftUI.
- The meter's real cost, and whether on macOS 26 all of SwiftUI's layout and commit falls before `beforeWaiting` at order 2,000,001. The precedent is iOS only.
- Whether a display link would really raise a ProMotion display's rate during streaming.
- The stored size of the report; my figure is an estimate.
- Apple's required-reason list for `getloadavg`, thermal state and footprint calls: check before shipping on iOS.
- No sibling report was contradicted, except that "MetricKit on macOS is unknown" is now narrower (section 1.2).
