# Lab and CI measurement for b4app's transcript: brainstorm

2026-12-31. b4app read at `8c32e60e` (`origin/main` has moved; see `b4app-state.md` 0.2). Read only: nothing was built, run or timed. No data leaves the machine in anything below.

Labels: **[code]** I read it in b4app. **[SDK]** I read it in the headers of the installed Xcode (`/Applications/Xcode.app`). **[record]** a number from b4app's or Threadplane's records. **[inferred]** reasoning, needs a try. **[proposal]** my number or design. Lesson codes (J1, K4) refer to `lessons.md`; P and F numbers to `b4app-state.md`.

## 0. Short version

1. **Three instruments, each with one job.** Counts decide pass or fail in CI. CPU ratios at n and 16n decide growth. A Release replay harness, run by hand, gives milliseconds. Never ask one to do another's job.
2. **The largest hole is not the token path.** Text streaming has a guard; tool events, live output, turn ends, thread opening and the Mac's card have none. `WorkCard.of` has no counter at all [code].
3. **Three existing timing checks mislead or are idle.** The tick test times a tree the Mac no longer ships. The fence test is not in CI. CI's timing numbers are thrown away.
4. **For time on this shared Mac, prefer main-thread CPU and instructions retired to wall clock.** When I looked, load was 73 on 10 cores.
5. **Do not build frame-rate inference.** `XCTHitchMetric` (macOS and iOS 26), the Hitches instrument and `NSView.displayLink` exist [SDK]. Threadplane spent about a month on inferred FPS and reported `null` each time [record].
6. **First pull request:** work counts by thread for projection, card builds and row bodies, plus an n/16n test of `DenseTranscript.entries` and `WorkCard.of`. No production behaviour changes. Section 5.

## 1. Wide list

Not filtered. **S** = treated in section 3; **L** = later; **N** = not advised, with the reason.

| # | Option | Verdict |
| --- | --- | --- |
| 1 | Work counters: projections, card builds, row bodies per event | **S** 3.1 |
| 2 | Block-body, inline-parse and text-layout counters | **S** 3.1, second step |
| 3 | n/16n CPU tests of projection and card | **S** 3.2 |
| 4 | Hosted n/16n tests: paragraph, table, list, fence, one huge line | **S** 3.2 |
| 5 | Seeded transcript generator shared by every layer | **S** 3.3 |
| 6 | Release replay harness, Mac and iPhone | **S** 3.4 |
| 7 | Busy time per main run-loop turn | **S** 3.4 |
| 8 | Display-link hitch time, generalising `TabFrameProbe` | **S** 3.4 |
| 9 | Paired A/B runner across two commits | **S** 3.5 |
| 10 | Signposts for open, read, project, tick, turn end | **S** 3.6 |
| 11 | A saved Instruments workflow (SwiftUI, Hitches) | **S** 3.6 |
| 12 | `XCTHitchMetric`, `XCTOSSignpostMetric`, `XCTCPUMetric`, `XCTMemoryMetric` | **S** 3.7 |
| 13 | Footprint, leaks and thread-model release | **S** 3.8 |
| 14 | Idle window: CPU and redraws while nothing changes | **S** 3.9 |
| 15 | Anchor drift in points, sampled during the stream | **S** 3.10 |
| 16 | Wheel-to-movement latency | **S** 3.10 |
| 17 | Local ring buffer and Diagnostics section | **S** 3.11 |
| 18 | On-screen overlay | **S** 3.11 |
| 19 | Hang watchdog with stacks in local builds | **S** 3.11 |
| 20 | Keeping CI's numbers as artifacts, with a trend | **S** 3.12 |
| 21 | Fault injection to prove the instruments | **S** 3.13 |
| 22 | Size census of the owner's own database, counts only | **S** 3.14 |
| 23 | Layout requests per served main-queue block, as `NavigationLayouts` does | **L** The best detector for layout loops. It patches `UIView.setNeedsLayout` and reads stacks; a Mac twin needs its own design |
| 24 | `scrollTo` calls per tick | **L** Cheap, but F12: fewer writes gave no layout gain in Threadplane |
| 25 | Coordinator timing: SQL per delta, publish wait, socket bytes | **L** Wanted for P9 and P11. Separate process and separate harness |
| 26 | Replay through the whole stack with `fake-codex.py` | **L** One smoke-level run per release. Too many moving parts for tuning |
| 27 | Recording real streams (`docs-record`) for cadence | **L** B4 threads only [code]. Keep timings and lengths and synthesise the text |
| 28 | High-speed camera or slow-motion capture | **L** The only proof of what the panel showed. Good for U6 and U8 |
| 29 | Energy: Power Profiler, `powermetrics` | **L** After the idle window; `powermetrics` needs root |
| 30 | A physical iPhone at 120 Hz | **L** Needs the owner (question 3) |
| 31 | `Self._logChanges()` in a scratch build | **L** For diagnosis. Never commit it |
| 32 | Source-scanning guard against `repeatForever` and unpaused `TimelineView(.animation)` | **L** Cheap; closes D-419's gap, one dormant use remains |
| 33 | Mutation check: break an optimisation, expect the guard to fail | **S** within 3.13 |
| 34 | Snapshot pixel difference per frame to count visible steps | **N** Costs more than the thing measured. Count reveals |
| 35 | Wall-clock gate in CI | **N** The tick test failed at 478 ms from load alone [record] |
| 36 | FPS as the headline number | **N** An average hides one long stall. Use hitch time and the longest interval |
| 37 | XCTest baselines committed to the repo | **N** Tied to one machine model; a Queue Mac is not the owner's Mac |
| 38 | Swizzling `NSHostingView.layout` for timing | **N** Private behaviour; run-loop busy time gives the same answer |
| 39 | Comparison with other chat apps | **N** Threadplane never managed a fair one |
| 40 | A dedicated benchmark Mac as a self-hosted runner | **N for now** One owner; a security and upkeep cost. Reopen if paired runs cannot settle a decision |

## 2. What the existing checks really say

| Check | What it is good for | What to change |
| --- | --- | --- |
| `ParserTimingTests`, `CodeColouringTimingTests` | CPU-time growth, five interleaved rounds, limit 64 against 16 expected. Sound | Copy the method. Note its blind spot: a growth of up to 4 times linear passes |
| `CodeFenceTimingTests` | Hosted layout growth | Uses `ContinuousClock` and so is wall time. Change it to thread CPU time, then add it to CI |
| `StreamingTickTimingTests` | A gross regression | Hosts `TranscriptView` with no `card:`, so it draws the `.line` form. Leaves the 5 ms run-loop turn out of its clock. Debug. Under Reduce Motion the reveal happens in `append`, outside the clock. Replace by 3.4; do not repair in place |
| `aTokenDoesNotRerunTheGrouping` | The best guard here: exact zero | Extend to card, rows and events other than text |
| `settledParses`, `madeChunks` | Exact counts | Keep |
| `TabFrameProbe` | Honest method and warnings | Its threshold is a fixed 16.7 ms and it knows nothing of 120 Hz. Take the expected duration from the link |
| CI Test step | Runs the timing batch last, alone | Set `B4APP_TIMING_DIR` and keep the JSON |

Three facts shape everything below:

- **`DenseTranscript.projections(of:)` is under `#if DEBUG`** [code], so a Release harness cannot read it.
- **A release `swift test` cannot run** [record], so Release numbers need a harness app.
- **The harness projects link the package from outside** [code]. They see public API only: no `ManualTicker`, no `MessageStreamStore(pacing:makeTicker:)`. That is a benefit. It forces measurement through `WorkspaceModel` and a transport, which is the public behaviour J4 asks for.

## 3. The serious options

### 3.1 Work counts per event (the gate)

**Measures.** For one thread and one event: calls of `DenseTranscript.entries`, calls of `WorkCard.of`, and *which* rows' bodies ran. Second step: blocks, inline parses, evidence formatting.

**Implementation.** Generalise the private counter in `DenseTranscript.swift:196-207` into one small file, `Sources/WorkspaceUI/RenderWork.swift`, still `#if DEBUG` and still keyed by thread id, since parallel tests share the main actor:

```swift
#if DEBUG
enum RenderWork {
  struct Counts: Equatable { var projections = 0, cards = 0; var rows: [String: Int] = [:] }
  static func counts(of thread: String) -> Counts
  static func reset(_ thread: String)
}
#endif
```

- `entries(...)` and `WorkCard.of(_:)` note a call. `TranscriptRow.body` and `StepRowView.body` note their item id; `TranscriptRow` has `item.threadId`.
- Block views carry no thread id, and `MarkdownBlockView` and `InlineText` rely on synthesised `Equatable`, so an `@Environment` property cannot simply be added. An always-equal `DynamicProperty` wrapper is one way **[inferred, needs a compile check]**. Hence the second step.
- The test drives the *real* detail view. `ThreadCardViewTests` already hosts `ThreadDetailView` over a `ScriptedTransport`, whose `emit(_:)` sends events on demand [code]. The Mac's card form is therefore covered with no new scaffolding, and the test survives a rewrite of the internals.

**Journeys**, each at 20 and at 1,000 items: one text delta; `tool.started`; a live-output flush; a read marker; a usage event; a connection event; the first scroll away from the end; opening a line; a turn's end; two seconds of a running turn with no event.

**Expectations** (from code reading; the first run must confirm the "today" column):

| Event | Today | Target |
| --- | --- | --- |
| Text delta | 0 projections, 0 cards, rows = the live one | the same, now for all three |
| Tool event, turn running, Mac | 1 projection and 1 card | 1 pass in total, rows = those that changed |
| Live output flush, Mac | as a tool event, up to 4 a second | 0 (the card draws none of it) |
| Read marker, usage, connection | reruns the card, and for `detail` changes the projection | 0 |
| First scroll away | 1 projection | 0 |
| Turn end | several | at most a fixed small number, not dependent on size |

**Rules.** Assert the exact set of row ids where possible, not `count < n` (J3). Write today's number as the limit and lower it in the change that improves it: a ratchet. Pair each "not touched" with "an edit in the middle still shows" (J2). Wait for a settled layout after each event, since SwiftUI may merge or repeat evaluations; so zeros and sets are exact, but busy moments such as a turn's end get an upper bound.

**Reduce Motion.** Count per *reveal*, not per tick. With motion reduced an append is itself one reveal, so the count holds on GitHub's Macs without `SystemMotion.on()`. Only journeys with a moving card need the separate process.

**Overhead** none in Release. **Noise** near none; the risk is evaluations merged under load. **Privacy** ids stay in the test process. **Informs** P2, P3, P6 and every later claim of "this no longer redraws".

### 3.2 Growth tests on CPU time

**Measures.** Whether cost grows faster than its input.

**Implementation.** `Tests/WorkspaceUITests/TranscriptGrowthTimingTests.swift`, on the `ParserTimingTests` pattern: `CLOCK_THREAD_CPUTIME_ID`, five interleaved rounds, best of each, `B4APP_TIMING` only.

- **Pure, first:** `DenseTranscript.entries` in both forms and `WorkCard.of`, growing (a) items and (b) text length at a fixed item count. Case (b) exposes `isOwnMessage`'s trimmed copies and `ToolEvidence`'s pretty-printing, which item growth hides. Use an opened turn with object inputs.
- **Sequence:** apply n tool events to a model. One event is O(n) today, so a whole turn is O(n²). The honest test records the *per-event* ratio at n and 16n. It should be about 16 today and near 1 when P2 is done. State it as a recorded number now and a limit later.
- **Hosted:** paragraph, table and list growing 24 characters at a time, cuts in mid-row; one 100 KB line. Expect paragraph and table to fail at 64 today **[inferred]**. Land such a test with its fix or mark it as a known issue; do not raise the limit.

**Noise.** CPU time removes waiting, not cache pressure, efficiency cores or clock speed. The minimum of interleaved rounds removes most of the rest. Main-thread CPU misses work that moves to another thread, so a change that moves work off main must also report process CPU.

**CI cost.** The pure tests belong in the last batch (`Scripts/test-swift.sh:50`). `Scripts/tests/test_swift_batches.py` checks that filter's text and must change with it. **Informs** P2, P5 and the order between them.

### 3.3 One seeded workload

Threadplane's timed history was uniform 512-byte prose, so it never exercised code, tables or tools, and its tool-delta path was never measured (B5, J8). One generator should serve counts, growth tests and replay.

- `TranscriptWorkload(seed:turns:mix:)` returns turns, items and an ordered script of `{atMs, event}`. Pure Foundation and `WorkspaceProtocol`; one source file compiled into the test target and both harness projects. Pin each named workload by a hash, and version the *workload*, not the harness.
- **Mixes:** prose; Markdown-heavy (`MarkdownViewTests.everyKind` is a start); tool-heavy (60 commands with object inputs); agents; a noisy command (64 KB over 30 s); one 20,000-character reply; a hostile line. Include failures, a plan and an opened state, so skips are tested on real rows (J17).
- **Sizes [proposal]:** 20, 150, 1,000 and 5,000 items. 150 is the Mac's window and has never been measured by itself [record]. Replace these with the owner's own sizes once 3.14 is known.
- **Cadences:** as recorded, steady (24 characters each 33 ms), burst (all at once), and B4's whole-thread rereads each 200 ms.

### 3.4 Release replay harness (the clock)

**Measures.** What the owner feels, in the real window, with an optimised build and the shipped views.

**Mac.** A new app target beside `WorkspaceSmokeHarness` that mounts `WorkspaceRootView` over an in-process `ReplayTransport: WorkspaceTransport` [the protocol is public]. No coordinator, PostgreSQL, socket or UI automation. `ScriptedTransport` in the tests is the model for its answers. Build with `-configuration Release`; the project's generated configurations include one, though no scheme or script uses it. It measures from the client inward and must say so.

**iPhone.** `LAYOUT_STREAM_FRAMES=1` in the existing harness beside `LAYOUT_TAB_FRAMES`, over its fake relay, in Release with `ARCHS=arm64 ONLY_ACTIVE_ARCH=YES`.

**Metrics**

| Metric | Definition | Note |
| --- | --- | --- |
| Tick cost | Main-thread CPU in each run-loop turn in which a reveal happened, from wake to the point after Core Animation commits | Includes the layout SwiftUI defers, which today's test leaves out. Use a `CFRunLoopObserver` pair: `.afterWaiting` and a late-ordered `.beforeWaiting`. That the commit runs before a late order is **[inferred]**; verify with a trace |
| Over budget | Sum of time beyond the frame duration, and counts at 1 and 2 frames | Report sum, counts, longest and the phase together. Threadplane's count stayed at 118 against 119 while the longest task fell from 5,145 to 165 ms |
| Hitch time ratio | From the display link: Σ max(0, gap − expected) ÷ window, in ms per s | Expected = `targetTimestamp - timestamp`. Main-thread scheduling, not presentation |
| First text | Delta handed to the transport → first reveal → first commit after it | Three stamps. The first part has a floor of one 16.7 ms sleep in `DisplayTicker` [code]. The runtime's wait is never in it |
| Open | `requestOpenThread` → detail assigned → first commit with rows → first quiet turn | By size, cold and A→B→A. `prepared` flag on the phone |
| Turn end | Last delta → settled layout; longest turn in that interval | Its own phase. Threadplane's worst freeze was here |
| Instructions | `proc_pid_rusage`, `ri_instructions` | Mac only. In `sys/resource.h` [SDK]. Less sensitive to clock speed and load than time |

**Journeys:** following; reading back while a reply streams; scrolling at rest; opening; turn end with an approval; idle.

**Controls.** An almost empty tick (one character into a short paragraph) at 1 and 150 rows answers P8: does a tick have a floor set by the window? Run it first, because it decides between cheaper ticks and fewer ticks. A run with the feature off gives "the cost of the rest" (J10).

**Overhead.** Preallocated arrays, no logging until the end. Run once without the probe and compare process CPU. **Noise** high in wall time, moderate in CPU, low in instructions **[inferred]**. **Informs** P4, P5, P7, P8, P10, P13, and at last the 16 ms budget written in the design (`2026-11-17-…-design.md:188`).

### 3.5 Paired runner

`Scripts/render_bench.py --base <commit> --head <commit> --workload … --pairs 6`: two derived-data folders, each app built once, a fresh process per sample, order A B B A.

- Print every pair, the median of the paired differences and how many pairs agree in sign. Claim nothing below 10% or without agreement in at least 5 of 6 [proposal]. The same Threadplane commit measured 36 and 86.5 long tasks in two sessions [record], so numbers from different days are never compared.
- Record commit, configuration, chip, OS, display rate, form, Reduce Motion, workload hash, thermal state, low-power mode, and load before and after.
- Do not refuse to run on a busy host; this Mac is rarely idle. Mark wall-time results "not qualified" when load exceeds the core count, and still print CPU and instructions.
- Keep failed samples in the table. Put results in `docs/verification/`, including what got worse.
- It must check out into its own worktree, never this one, and take a lock so that two sessions do not measure at once.

### 3.6 Signposts and Instruments

**Implementation.** `Sources/WorkspaceUI/RenderSignposts.swift`: one `OSSignposter(subsystem: "com.cacheplane.b4app", category: "render")`.

- Intervals: `open` (selection to detail), `read`, `project` (item count), `card`, `reveal` (characters), `settle` (turn end). Events: `first-delta`, `first-shown`, `detail-write` with the event kind.
- Around `parser.push` in `MessageStream.reveal`, not inside the Foundation-only parser. Metadata is numbers and enum names only; no title, path, text or id.
- Names are `StaticString`, so a typo cannot be caught by a test. Keep them in one enum-like place.

**Availability** all targets (macOS and iOS 26). **Overhead** small when nothing records **[outside knowledge]**; still, one interval per reveal, never per block. **Limits.** A signpost around `project` does not contain layout. "First shown" is a reveal, not a drawn frame.

**Use.** `Scripts/render_trace.sh` wraps `xcrun xctrace record` for the harness with the SwiftUI template. This Xcode ships `SwiftUI.tracetemplate` and a Hitches instrument package [SDK]; I did not run `xctrace` to confirm template names. Traces are for finding causes. Never parse frame rates out of them, and do not commit them: a trace of the real app can hold paths and window titles.

**Informs** which part of an interval to attack: `b4app-state.md` ranks its hot spots from code alone.

### 3.7 XCTest metrics

| Metric | Availability [SDK] | Use |
| --- | --- | --- |
| `XCTHitchMetric(application:)` | macOS 26, iOS 26 | Streaming and scrolling journeys in the two UI-test projects |
| `XCTOSSignpostMetric` on an *animation* interval | reports frame count, hitches, hitch time and ratio | `beginAnimationInterval("streaming")` in the harness only |
| `XCTOSSignpostMetric.scrollingAndDecelerationMetric` | macOS 11, iOS 15 | Scroll journey |
| `XCTCPUMetric` | instructions retired and CPU time, process or one thread | The steadiest of these on a shared host |
| `XCTMemoryMetric` | physical memory | With 3.8 |

They report from outside the app and from the supported source, which is their value as a cross-check of 3.4. Against them: these are `XCTestCase.measure` APIs in UI-test bundles, slow, needing an unlocked desktop on the Mac, and with five iterations by default. Whether hitch metrics give real values in the Simulator is **unknown; try it before planning on it**. Run by hand and per release. Never in the merge gate, and never with stored baselines.

### 3.8 Memory

- **Leak check, a gate:** open A, then B, close; a `weak` reference to A's streams and document holders must become nil. Deterministic, and G11 shows why (121 of 241 old messages kept alive by a closure). `TranscriptFolds`, `MessageStream` and `RevealTicker` are candidates.
- **Footprint, by hand:** `task_vm_info.phys_footprint` at launch, open, after 1, 10 and 50 turns, after leaving, and 15 s later. A fresh process per sample.
- **Allocations** come from Instruments only. An in-process count of live blocks shows what stays, not what was churned.
- **Informs** whether a parsed-document cache across threads (P4) is affordable.

### 3.9 Idle

Ten seconds with an agent at work and no event: process CPU, instructions, and projections. D-419 was 42.2% of a core for working marks and no running instrument reported it [record].

- **Gate:** counts in two seconds, as `theClockCountsAndTheProjectionDoesNot` does, extended to the card and to a hidden window (P15).
- **By hand:** CPU share, budget under 1% of a core [proposal; D-419 reached 0.2%].
- The window server's cost is not in the app's CPU. Say so beside the number.

### 3.10 What the reader feels while scrolling

- **Drift.** While held, the first visible row's frame *in window coordinates* must move at most 1 pt through arrivals, folds and turn end. Sample each layout pass during the stream: Threadplane's bug finished at 0 px in every run although the largest gap on the way was 117. This belongs in ordinary tests; a 12-row version is the failing test for F1.
- **Follow gap.** While following, the end is never more than 1 pt away at a settled layout.
- **Input to movement.** Replay harness: post a scroll event, stop at the first commit in which the offset changed. Threadplane measured 246 ms against 34 for this while position looked perfect in both; position tests cannot see it.
- Synthetic wheel events may not carry real phases. Check momentum and mouse wheels by hand.

### 3.11 A look inside the running app

**Local ring.** `RenderLog`, unobserved, on the model: the last 64 turns and 64 opens in fixed storage. A struct of numbers and enums with **no `String` field**, so the compiler enforces "no content". Fields: form, platform, build, Reduce Motion, item and row counts, first-delta to first-shown, tick p95 and longest, time over budget, open parts, an outcome that includes stop and failure.

- **Diagnostics section "Performance"** read on Refresh. Show sample count, median and worst, not p95 alone (K8). The report comes from the coordinator while these numbers live in the app, so the section reads the model directly; `doctor --json` would need a push and can wait.
- **Overlay** for local builds only, by `B4APP_RENDER_HUD=1`. Its own `NSPanel` with Core Animation text, twice a second. Inside the SwiftUI window it would cause the redraws it reports (D-419). Lowest value here: Instruments shows more.
- **Hang watchdog** in local builds: the `FixtureTrace.watchMainThread` design, logging only duration and phase. Two field reports of about a minute "in layout passes" have no stack [record]. Stacks in a local file are useful, but MetricKit's `MXHangDiagnostic` (macOS 12, iOS 14 [SDK]) may supply them. That is the field report's subject.

**Overhead.** A handful of clock reads per tick. **Privacy** stays in memory; nothing is written. "There is no telemetry" remains true. **Informs** whether lab workloads resemble real use.

### 3.12 Keep what CI already measures

Set `B4APP_TIMING_DIR` in the `swift-tests` step, upload it, and put the ratios in the job summary as `ci_resources.py` does. The step is shared by the Queue Mac through a YAML anchor, so the upload must exist in both jobs or be part of the script. Show the trend by hand from artifacts; no dashboard. A ratio drifting from 16 to 30 passes today and nobody sees it. Baselines should admit only runs of commits that landed.

### 3.13 Prove the instruments, then stop

In the harness only, by environment: a 100 ms stall every tenth tick; one dropped delta; one extra `detail` write per delta; a retained closure over A. Each must be reported by exactly the instrument meant for it. For the counters, one mutation check in the gate record: read `streams.revision` in the parent and see the guard fail. This was the best idea in Threadplane's harness; the month of tooling after it was the worst. **Limit the whole harness to about 1,000 lines [proposal].**

### 3.14 Real sizes, once

A read-only query over the local database printing histograms only: items and turns per thread, characters per reply, tool items per turn, output bytes, longest table and paragraph. No text, titles, paths or ids. It decides P2 against P4 and the sizes in 3.3. Stored `createdAt` values also give the runtime's own wait at no cost. It reads the owner's data, so it waits for the owner's word (question 1).

## 4. Budgets and stability

### 4.1 Which number may do what

| Class | Example | Merge gate | Release checklist | Notes |
| --- | --- | --- | --- | --- |
| Count or exact set | rows drawn per delta | **Yes** | yes | Debug, ordinary batch |
| Position | drift ≤ 1 pt | **Yes** | yes | Settled layouts; no clock |
| Lifetime | A is released | **Yes** | yes | |
| CPU ratio n/16n | projection < 64 | **Yes**, alone in the last process | yes | Never beside other tests |
| Instructions, main-thread CPU | tick cost | no | paired | Release |
| Wall time, hitches | open time | no | paired, host noted | Release, visible window |

### 4.2 First budgets [all proposals]

- **Tick:** main-thread CPU p95 under 8 ms and longest under 16 ms, Release, 150 rows, card form, 60 Hz. The design's 16 ms is marked "My call" there and was never measured. On a 120 Hz screen the whole frame is 8.3 ms, so p95 should then be near 4 ms.
- **Streaming hitch time:** under 5 ms per s while following.
- **Open:** first rows under 100 ms at 150 rows, no run-loop turn over 50 ms.
- **Turn end:** no turn over 33 ms.
- **Idle:** under 1% of a core.

Measure before adopting any of these. Set each at the measured value plus headroom, lower it in the pull request that earns it, and write who may raise it.

### 4.3 Noise

| Source | Answer |
| --- | --- |
| Load on this Mac (73 on 10 cores today; 500 recorded) | Counts and ratios; paired runs; record load |
| GitHub's Macs have Reduce Motion on | Count per reveal; `SystemMotion.on()` only in a process of its own |
| Parallel suites on one main actor | Key by thread id; separate batch for anything timed |
| Debug against Release | Counts in Debug, milliseconds only in Release |
| Hidden or offscreen window | Offscreen is fine for counts; a display link needs a visible window |
| Simulator | Its frames are the Mac's. Compare Simulator only with Simulator; no claims about a phone |
| Warm caches | Fresh process, warm-up excluded, cold and warm reported apart |
| Polling that disturbs | Stamp in the path. `TabFrameProbe` polls each 10 ms, so its open times carry that error |
| D-419 | Discard Mac figures from before it |
| Flaky result | Sort failures by signature first. In Threadplane one of two was a real bug |

### 4.4 Keeping a budget alive

Threadplane fixed a quadratic merge, deleted its guard in a rewrite and shipped a 5.1 s freeze [record]. So: write budgets against events through `WorkspaceModel`; and a change that deletes a work test names its replacement in the pull request. One line in AGENTS.md covers that.

## 5. Ranked recommendation

| Rank | Work | Why here | Size |
| --- | --- | --- | --- |
| 1 | **Counts for projection, card and rows + growth of the two pure projections** (3.1, 3.2 pure part) | Confirms or kills P2, P3, P6 and becomes their guard | 1 PR |
| 2 | Seeded workload; hosted paragraph, table, list; fence test to CPU time and CI; keep the JSON (3.2, 3.3, 3.12) | P5, and stops losing data | 1 or 2 PRs |
| 3 | Mac Release replay harness, with the empty-tick control and injected faults first (3.4, 3.13) | P8 decides the strategy | 1 PR |
| 4 | Signposts (3.6) | Names the parts of what rank 3 finds. Could swap with 3 | Small PR |
| 5 | Paired runner and first baseline record (3.5) | Before-and-after for real changes | 1 PR |
| 6 | Drift, leak and idle gates (3.8 to 3.10) | Drift goes with the F1 fix, not after it | With each fix |
| 7 | iPhone streaming scenario; XCTest hitch metrics as a cross-check (3.4, 3.7) | After the Mac method is trusted | 1 PR |
| 8 | Ring buffer and Diagnostics section (3.11) | Only if lab and felt performance disagree | 1 PR |
| — | Overlay, camera, physical phone, coordinator timing | On demand | |

F1 to F4 are faults and need no part of this; their failing tests can start at once. Ranks 1 and 3 should precede performance work.

### The first pull request

1. `Sources/WorkspaceUI/RenderWork.swift`, DEBUG only, replacing `DenseTranscript`'s private counter. Hooks in `DenseTranscript.entries`, `WorkCard.of`, `TranscriptRow` and `StepRowView`. Move the two existing callers (`MarkdownViewTests`, `DenseTranscriptViewTests`).
2. `Tests/WorkspaceUITests/TranscriptWorkTests.swift`: `ThreadDetailView` over `ScriptedTransport`, at 20 and 1,000 items. Journeys: text delta, tool event, usage event, first scroll away. Each with its "still shows" partner. Limits are today's measured numbers with a comment naming the target.
3. `Tests/WorkspaceUITests/TranscriptGrowthTimingTests.swift`: `entries` (both forms) and `WorkCard.of` at n and 16n, by items and by text length. Added to the last CI batch, and to `test_swift_batches.py`.
4. AGENTS.md command notes (include the missing `CodeFenceTimingTests`), a decision file for "counts gate, time informs", and a gate record with the numbers and one mutation check.

**Left out on purpose:** block counters, signposts, harness, budgets in ms. **Done when:** the record states, for each journey and size, the three counts and the two growth ratios. **What it decides:** if projection at 1,000 items costs little even in Debug, opening (P4) comes before narrowing `detail`; if it is large, P2 leads. **Risk:** 1,000 items in a hosted Debug view may be slow. The window draws 150 rows, so the extra cost is projection only, but if it hurts, use 400.

## 6. Questions for the owner

1. **May a read-only query of your local database print size histograms** (counts and lengths, no text, titles or paths)? Without it the workload sizes are guesses.
2. **Which target: 60 Hz or 120 Hz?** 16.7 and 8.3 ms lead to different designs, and an iPhone also needs a plist key for 120 Hz.
3. **Is a physical iPhone available for Instruments?** Developer Mode was off when builds went through TestFlight. Without one, phone results stay "Simulator, relative only".
4. **When may a run take the visible screen?** Hitch figures need a visible window on a quiet Mac, for perhaps minutes at a time. Counts do not.
5. **Should a Performance section appear in Diagnostics in every flavour, or only in local builds?** It would stay in memory either way.
6. **What thread length must feel fast?** Is 5,000 items a case to support well, or only one that must not freeze?
7. **Should a running command's output show in the Mac thread (U1)?** It decides whether the target for a live-output flush is zero or one row.

## 7. What I did not establish

- No number here was measured by me, apart from the load average.
- Whether hitch metrics work in the Simulator; whether a late run-loop observer runs after the commit in all cases; how far instructions retired vary between runs on this Mac. Each is a small trial in rank 3.
- Whether SwiftUI's evaluation counts are stable enough for exact limits outside the zero and single-row cases. The two existing count tests suggest so for zeros.
- `origin/main`'s `OlderHistory` changes were not re-read. PR 1 must start from main and re-anchor its hooks.
