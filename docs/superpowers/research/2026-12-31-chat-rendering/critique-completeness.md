# Completeness critique: what the reports and drafts missed

Read-only review. b4app read at `8c32e60e`, threadplane at `ae616351a`. Nothing was built, run or timed.
Labels: **[read]** seen in code, a document or a commit; **[inferred]** my reasoning from it; **[unverified]** could not be settled by reading.
I read in full `lessons.md`, `b4app-state.md`, the three plans and the two telemetry drafts. The `tp-*` and `b4-*` reports I only searched, so "no report" below means "no match in a text search".

Plan item numbers: P = plan-pipeline, X = plan-experience, A = plan-architecture, L = telemetry-lab, T = telemetry-field.

## 0. What to change in the final plan

Ranked by value to the owner.

1. **Add column width changes as a journey, for measuring and for holding place** (c1). No draft covers it. Opening a side panel animates the transcript's width, and the feature's own gate record says the look of the slide and the drag was never seen.
2. **Add typing latency with a long draft and with a pending file approval** (c2, c3). Several whole-text passes run per key press. T lists input latency and sets it aside; no plan has an item.
3. **Tighten the measuring rules** (e1 to e4) with what the owner already learned in `pretable`: at least 10 repeats before naming a hot spot, traces cut to the interaction, a control that must pass first, swap recorded, and proof that the work happened.
4. **Add a rate sweep** (e5): the highest text rate and number of running threads at which the transcript still keeps its frame budget.
5. **Name every parse and diff cache in the shared-document design** (c4). `CardPlan` keeps its own; `FileChange` keeps none.
6. **Decide what file paths, images and interrupted replies should look like** (f1 to f3). These are ordinary in a coding-agent app and no draft raises them.
7. **Settle the disagreements between drafts before any task is written** (section g).

## (a) Threadplane areas and commits not covered

### a1. Extent
- 2,923 commits touch the chat libraries across all refs. The reports cite 233 distinct PR numbers. That is not a fault in itself: most of the rest is docs, sidebars, generative UI, themes and releases.
- About 85 rendering-related PR numbers are uncited. The ones that matter to b4app, with what I read of them:

| Commit | What it adds | Use for b4app |
|---|---|---|
| `aa188a742` #1166, `213242e4a` #1594 | Streamed messages are kept through a whole-message snapshot; the snapshot's order wins; reasoning time survives it. (Subjects and bullets only; the bodies hold no more.) | Direct precedent for P1.2, P1.3, P3.1 and A1.2: test that order, times and an open stream survive a reread, not only the text |
| `6d3e71490` #1364 | The one automatic history read ran when a stream closed normally but not when it threw | Test the repair of A1.1 on both endings: a clean close and an error |
| `28507eab3` #1518 | Finished sub-agent cards vanished on the next message, approval or reload, since each run start cleared all activity | A replay test: an ended agent's row stays through the next send and a reread |
| `507e3741c` #1635 | Answering one of several asks left focus on the page; it now goes to the next ask unless focus is already elsewhere | b4app's Mac card already has this rule in a comment (`ThreadCardView.swift:70`) [read]. Not checked for VoiceOver or the iPhone's docked list |
| `3c45540f5` #677 | A dependency's default retries delayed a connect failure by 15 to 20 s | Measure "time to say it failed", not only time to first token |
| `c501d8d48` #1830 | Chat overlapped when a dock beside it was resized | Same class as c1 |
| `576fce16a` #1579 | Says how a run ended and why Enter did nothing | b4app covers both (`TurnLine`, `CardProblem`, `FieldButton`) |
| `a61a3048a` #1440, `7af06f4fe` #1496 | Approvals inside the transcript; a streaming caret | Subjects only. b4app decided both differently (D-394, no caret) |

### a2. Sibling repositories
- **`/Users/blove/repos/partial-markdown` does not exist.** The source is `/Users/blove/repos/cacheplane/packages/partial-markdown`. `tp-streaming-markdown.md` already knew this. Its local `main` is 0.5.11 while threadplane runs 0.6.2, so anyone reading that checkout reads an older parser.
- Parser commits worth carrying over as fixture cases: `7cd5a75` #46 (fence info with words after the language; parentheses in link addresses), `8104fcb` #44 (`snake_case` stays literal), `d3e5783` #48 (leading spaces in a paragraph), `c6658bf` #32 (repeated prefix scans in a long open paragraph), `a5f0fb2` #40 (plain table cells keep their instances).
  b4app already handles the first word of a fence's info (`LineScanner.fenceOpening`) and intraword `_` (`InlineProjection.delimiterRun`) [read]. For addresses with parentheses, `InlineProjection.skipStep` ends a destination at the **first** `)`. `[a](https://en.wikipedia.org/wiki/X_(y))` therefore changes state one character early. The scan copies the text unchanged, so the final drawing is Foundation's; whether anything flickers mid-stream is [unverified]. One fixture settles it.
- **`chat-ui-bench`**: `tp-benchmarks.md` says it read only the README, docs and `tools/threadplane-history`. Not read by anyone in detail: `docs/scroll-cause-*.md` and the two newest commits (`af01d1d`, `b1262f2`), both of which only touch the history tool. One transferable finding from `scroll-cause-first-measure-findings.md`: a virtualizer (TanStack 3.19.4) can shift the scroll on a row's **first** measurement during backward scrolling, even where its default rule suppresses that on a re-measurement. The document is careful to say this is shown by direct calls from synthetic state, not as visible motion. It is another reason to keep b4app's eager, exactly measured rows.

### a3. `pretable`, the owner's own grid: not read by any report
`/Users/blove/repos/pretable` holds streaming, height-estimate and benchmark work that threadplane draws tables with. `tp-streaming-markdown.md` mentions it in passing. What I read:

- `docs/research/2026-06-05-scroll-with-render-anomaly-closeout.md`: a 16.4 ms p95 from 3 repeats became 10.20 ms at 12 repeats, with a noise floor of 0.12 to 0.16 ms. "A p95 of 3 samples is effectively max-of-3". The rule became at least 10 repeats.
- `2026-05-16-bench-cdp-window-slicing-correction.md`: a whole-trace profile blamed a function that only ran at mount. Cut to the interaction, the hot spot was another one at 15% of 6.97 ms.
- `2026-05-16-filter-text-investigation-closeout.md`: 47% of the time was native and the gap was painting, so no script fix could move it.
- `docs/superpowers/specs/2026-04-30-streaming-rate-envelope.md`: a sweep from 100 to 25,000 patches a second, reported as the highest rate that keeps p95 at or under 16 ms with no long task.
- `dcc8c3e7` #320: results withheld because the machine was paging (41.9 of 43 GB swap) and the control itself had gone from 9.7 to 17.7 ms. The same change found a run that said "completed" though nothing had been filtered.
- `71aedb68` #284: a performance "gate" that no workflow ran and that exited 0 on failure.
- `46b67990` #37 and `ba308fb5` #304: height estimates were off through one wrong line height (22 against 24 px), then through an estimate that ignored the drawn column width (a constant 138 px against 66, 90 and 114).

Sections (d) and (e) use these.

### a4. Threadplane ideas the drafts never weigh
Listed from directories, not read closely: a timeline with a slider, search inside the conversation, message versions, and conformance suites every runtime adapter must pass (`libs/core/src/testing`). The last is the most useful here. b4app has three adapters feeding one projection, and A0.2's transcript scripts could be run as **one suite over all three fake runtimes**: same script in, same rows out.

## (b) Lessons no draft uses

"Uncited" means the lesson's number appears in none of the five drafts. Some are applied without a number, so I sorted them by checking the drafts' text.

**Already met by b4app; say so in the plan so that nobody builds them again**
- D1, H3 (hold half-typed markup): `InlineProjection` and `OpenLineProjection`. Trailing backtick runs are held, so half a fence does not flash [read].
- D5 (hostile lines): the inline scan is resumable and its bracket and opener stacks are pushed and popped once; `ParserTimingTests` guards growth. The gap is only the drawing side, below.
- D6 (one door for text): `MarkdownParser.push` cuts on `\n` bytes and handles `\r\n` split over two pushes, with tests. A lone `\r` and U+2028 are not line endings there [read]; harmless as far as I can tell.
- D7: `StressTests` and `InvarianceTests` exist. The parser is total and does not throw.
- I2 (endless motion belongs to the compositor): D-419.
- B10, H1, H2, I1, G2, G10, G11: covered in substance, or about windowing by height, which the drafts reject.

**Really unused, and relevant**
- **F6, F7** (a viewport change needs a stricter test than growth; shrink then grow is not a scroll). Relevant to c1. X1.2 touches it but tests only input against geometry.
- **F15** (a jump returns an outcome; the newest wins). `TranscriptView.reveal` waits one `Task.yield()` and calls `scrollTo` [read]. If the row is not laid out by then nothing happens and nothing says so. Two quick requests both run. Cheap to fix with P1.1.
- **F16** (composer and keyboard are part of the scroll problem). See c2.
- **D11** (decoration late, cached by content, no second layout). X5.6 (diffs in colour) must follow it and does not say so. See c4.
- **H8** (loading, loaded, failed, retry). X4.3 gives the open path a loading cue but no failed state or retry.
- **A3** (when an id legitimately changes, move the view with it). `PendingMessageRow` has the id `pending-…` and is replaced by the stored message's row [read]. On the phone that swaps one identity for another at the moment after Send. Whether it flashes is [unverified]; it needs a fixture.
- **A9** (missing scope means none, not all). A natural test for A3.1's index: an item whose parent is unknown.
- **J13** (a flaky test may be a product bug). b4app's last merges include `19b309eb` #530, "Tap Back again in the iPhone tests when the app never heard it", with #527 and #528 beside it. #530's title describes a tap the app missed. That may be the Simulator, or a blocked main thread. Read it as a lead: the run-loop meter on during that suite would tell.
- **J14, J18, K9, K10**: budget first; sample during the stream; include stops and failures. K9 and K10 appear in substance in T.
- **L3, L6, L9** (keep results beside the code; reproduce the reported cause; unchecked documents rot). F1 to F4 have not been reproduced. Make a failing test the first step of each.

## (c) b4app code no report read, and what it shows

Files with no mention in any report include `ComposerField`, `ComposerTextView` (one mention), `TaskListRow`, `ActivityTime`, `RuntimeRequestView`, `ThreadErrorNotice`, `ThreadCard/CardRequest`, `CardProblemView`, `CodeColours`, `LineScanner`, `Chrome/ColumnDivider`, and `Chrome/MacShell` (one mention). I read those. I did not read `BackgroundTasks/*`, `Tabs/ThreadTabStrip`, `BackGestureGate`, `Palette/SlashCommands` or `Lexer` for this purpose.

### c1. Changing the column's width lays out the whole window of rows, per frame
- **[read]** `MacShell.columns` gives the middle `.frame(width: columns.middle)` under `.animation(.easeInOut(duration: 0.22), value: [leftShown, rightShown])`. During a divider drag `liveWidth` changes with each pointer event. The transcript is one eager `VStack` of up to 150 rows (more after "Show earlier"), 720 pt wide at most with 24 pt margins.
- **[read]** The default window is 1200 wide, the sidebar 240, the panel 300. With the sidebar alone the middle is 960, so the text stays at its full width and only moves. With both sides open it is 660, so **the text rewraps**. Opening the background panel in a default window therefore passes from no rewrap to rewrap inside the 0.22 s animation. Every window under about 960 with the sidebar open rewraps on any resize.
- **[inferred]** That is up to 13 full layouts at 60 Hz, or 26 at 120, of a stack whose Debug figure is 160 ms for 100 rows (D-237; Release unknown). SwiftUI may drop steps. It could be the most visible stutter in the window.
- **[read]** It was never judged: `docs/verification/2026-12-25-mac-window-columns.md` says of the slide "How it looks was not seen", and of the drag "Its smoothness and its cursor were not seen".
- **[inferred]** A reader holding a place loses it. With `folds.holds` the size anchor is `.top`, which keeps the distance from the content's top. When rows above rewrap, their total height changes and the row being read moves by that amount. This breaks the same promise as F1, by another path, and P1.1's window anchor does not cure it. On the phone and iPad the equivalents are rotation, split view and a text-size change.
- **Proposed.** Add to the Release harness: open and close each side, one 100 pt divider drag, a live window resize; 150 rows, following and held; report frames over budget and the held row's displacement. Then choose, cheapest first:
  1. set the text's width once, at the end or start of the slide, and move the column during it;
  2. apply the divider's width at most once per frame;
  3. for the held reader, restore the first visible row after a width change, by the anchor P1.1 introduces.
  No fix before the measurement.

### c2. The Mac composer measures the whole draft on each layout
- **[read]** `ComposerTextView.Coordinator.height(forWidth:maxLines:)` copies the entire draft into a second text store and calls `ensureLayout` on an unlimited container, from `sizeThatFits`, though the result is capped at a few lines. `ComposerField` lays the whole draft out again as a hidden one-line `Text(...).fixedSize()` for its width. Another `ensureLayout` runs when the caret is scrolled into view, and `updateNSView` compares the whole string.
- **[inferred]** Cost grows with the draft, several times per key press. A pasted 100 KB log would show it. SwiftUI may ask for a size more than once per pass. The composer is a safe-area inset of the transcript, so its layout may also run while a reply streams.
- **Proposed.** Count `height` calls per key and per reveal tick first. Then remember the last (string length, width) result, stop measuring once `maxLines` is reached, and skip the hidden width text for a draft that contains a newline or is longer than one line could hold. A growth test on a 1 KB and 16 KB draft fits L3.2.

### c3. A pending file approval is re-split on every key press
- **[read]** `FileChange.init` splits the whole difference into lines by `Character.isNewline` to count additions. `CardRequest.of` builds it for Codex's changes and for Claude's `Edit`, `MultiEdit`, `Write` and `NotebookEdit`. Nothing caches it.
- **[read]** `CardRequest.of` runs from two places: `WorkCard.of` (twice for the asked request, once to see whether it blocks, without its item, and once for the row) and `ComposerView.inView`, called by the computed `asked`, `answered` and `fieldAsk`. The composer's body reads the draft, so it runs again per key press, and by reading at least twice each time (the placeholder and the `DraftKey`).
- **[inferred]** Claude asks to write a 5,000-line file, and the owner starts typing a reply while it waits: each letter splits the file at least twice (Claude's input is on the request; Codex's changes are usually on the item, which the composer does not pass). Every live command-output event that rebuilds the card adds two more.
- **Proposed.** Work out the `CardRequest` once per request row and answer state, keep it with the card, and hand the composer that value. Counting newlines over UTF-8 is a one-line improvement by itself. Add a `diffSplits` counter to P0.1.

### c4. Parse and drawing caches outside the shared design
- **[read]** `CardPlan` keeps its own one-text memo round `MarkdownParser.parse`, on the main thread, in `body`. `MarkdownText(text:)` parses whole in its initialiser. A4.1's `SettledDocuments` and the `settledParses` counter must include both, or the count will read zero while they work.
- **[read]** An opened change in a request (`CardFileRow`) draws through `StepOutputBlock`, as an opened step does. X5.6 should name both, so a change looks the same before and after it is approved.
- **[read]** `CardRequestRow` draws a whole command or tool input unbounded, on purpose: what is approved is never cut. X6.3's bound on opened steps must keep that exception, and the harness needs one very long input.

### c5. Once-a-second work beside the one named
**[read]** On the iPhone and iPad `RuntimeRequestCard.protocolPrompt` wraps the choice buttons and their `ViewThatFits` in a one-second `TimelineView` while an Agent Protocol prompt waits. X6.4 names only `ActivityClock`. L3.9's idle journeys should include "a prompt has been waiting for a minute".

### c6. A layout constraint missing from the plans' rules
**[read]** `RuntimeRequestView.swift:4-9` (D-047) records that wrapping text with a fixed vertical size outside a scroll view raised the detail's least height and **blanked the whole split view** on macOS 26. `ThreadErrorNotice` carries the same warning. The iPhone and iPad still use the split view. Add it to X section 5: tables, long code and any new notice are affected.

### c7. Small identity points
**[read]** `TaskListRow` and the choices in `CardQuestionView` are identified by position, and the latter use `AnyView`. Fine for fixed lists; a plan that gains a step in the middle animates the wrong row [inferred].

## (d) Claims that rest on one source, or on none

| Claim | What it stands on | What would settle it |
|---|---|---|
| F1 to F4 are faults | Traced through code; the reports say none was reproduced | One failing hosted or model test each, before the fix |
| Equal writes to an `@Observable` property do not notify | A string in the compiler plug-in, not a compiled app. P2.2, A1.2 and the event counts rely on it | A ten-line test in `WorkspaceUITests` that counts `withObservationTracking` calls |
| Unchanged values compare fast through shared storage | Assumed in P2.3 and A3.2. The language does not promise it | Growth test: compare two equal 500-item arrays, shared and rebuilt |
| B4 replies skip the paced reveal (P1) | Effect on screen "inferred, not viewed" | One recording over the B4 fixture |
| `CardMotion`'s ring snaps | Inferred from code | One recording |
| 160 and 510 ms for 100 and 300 rows | Debug, one record (D-237). It carries P4.4 and X4.2 | The Release harness. P4.4 should have a number below which it is dropped |
| Threadplane 5,124 to 98 ms (#1719) | Three runs. By `pretable`'s rule its p95 is a maximum | Quote as an order of magnitude only |
| Threadplane's windowing pairs | A local report folder; 0 of 6 pairs met the stated criteria | Do not use as evidence for a benefit |
| MetricKit works in a Developer ID Mac app | Headers only | T says so; test before any design depends on it |
| Run-loop observer order | An iOS precedent | Test on the Mac, with a deliberate 100 ms block as positive control |
| Links behave safely in replies | `LinkPolicy` filters schemes [read]. Whether Foundation's Markdown parser also turns a bare address into a link, and so makes a **half-typed** one live, is [unverified] | One test on `InlineText` with `see https://exa` (lesson D9) |
| Bursts are merged by SwiftUI | Unknown, as the drafts say | P2.7 rightly waits for a count |

## (e) Measurement ideas missing from both brainstorms

1. **Repeats.** L3.5 proposes six pairs, and claims nothing under 10% or without 5 of 6 agreeing. Keep that for go or no-go, and require 10 or more per side before naming a cause or claiming a percentage in a tail. State the noise floor beside each result.
2. **Cut traces to the interaction.** Mark start, first change and settled, and read only between them. P0.2's signposts give the marks; the rule about reading is missing.
3. **A control that can refuse the run.** Time a fixed, unrelated job first. If it is more than a set margin off its own record, print no timings and keep the counts. Record swap use and memory pressure beside the load average, which no draft does. This Mac runs many sessions.
4. **Prove the work happened.** Each replay ends by comparing the text on screen with the script's. L3.13 and L's first pull request already plan a mutation check for the counts; extend it to every gate, and check that a workflow runs each one.
5. **Rate sweep.** Raise tokens per second, tool events per second, and running threads (1, 3, 10) until a tick exceeds the budget; report the rate. It answers "how much headroom do agents have" in one number and shows whether P2.7 (batching) is needed at all.
6. **Work outside our main thread.** A run-loop meter does not see painting in the system's render server; `pretable` lost time to that. For streaming with a card's glow or the horizon in view, take one Instruments hitch recording, and say in the diagnostics screen what the meter cannot see.
7. **Unprompted movement score.** Over a journey, add up how far visible rows moved when the reader did nothing. One number covers F1, c1, late tables, folds and the dock growing. X0.1 counts scroll corrections, which is a cause; this is the effect.
8. **Width and typing journeys** (c1, c2). T lists input latency among 40 ideas and drops it. Kept on the device as a duration with no text, it is an ordinary frame measure.
9. **Stall, seen from the reader.** The longest gap between two deltas, and the longest gap between two visible changes while text was waiting. Together they say whether the runtime, the link or b4app was slow.
10. **Soak.** Two hours of scripted turns across ten threads; the footprint and the size of the stream, parse and event stores must level off. L3.8 measures memory per journey, not growth over time.
11. **"That felt slow."** One command that keeps the last minute of counters and main-thread intervals locally. T idea 32 has it; T's shortlist drops it. With one user it is probably worth more than any percentile.
12. **Phone delay without two clocks.** Time a round trip that the Mac echoes and halve it, or compare only gaps between arrivals. T section L must not subtract one device's clock from another's.

## (f) Experience questions nobody asked

Ordered by how often I expect the owner to meet them.

1. **File paths in replies are dead text.** `LinkPolicy` opens only `http`, `https` and `mailto` [read]; agents name files constantly, often as `path/File.swift:12`. Even a Markdown link to a path draws as plain words. Opening in the editor or Finder on the Mac needs a decision about safety (only paths inside the thread's folder, never run anything), and the phone needs a different answer, such as copy.
2. **Images.** An image in a reply draws as its alt text and nothing is loaded (D-252) [read]. Remote images should probably stay off for privacy. A local screenshot an agent just made is a different case, and drawing it needs its size reserved first (lesson F9).
3. **A reply that is cut off.** If the coordinator or hub link goes while text is arriving, what tells the reader that the visible half is not the whole? The composer and card have notices; I did not find a mark on the partial reply itself, and did not trace every path. Pair it with a quiet "still waiting" state when nothing has arrived for some seconds.
4. **Paste and long drafts** (c2), and the draft's state when a message is waiting to be steered into a running turn.
5. **Side panels and resizing** (c1).
6. **Find in this thread.** P4.4 and X1.1 both keep rows undrawn, so ⌘F could never find them by itself. A search over stored items that jumps to a result needs F15's outcome. Even if it is not built now, the window's design should leave a way to open around a given row.
7. **Text that is not English prose.** The reveal counts characters. Chinese or Japanese says more per character, so the same pace reads faster; X3.3 tunes by feel in English. Right-to-left replies are untested as far as I found. Low priority for one English-speaking owner; one snapshot is enough.
8. **Italics.** Emphasis draws upright, since the bundled sans has no italic face (D-252). `*word*` therefore looks like plain text. X5.4 (rhythm) is the place to decide.
9. **Coming back.** After the Mac wakes, or the phone returns from the background, a burst lands in a visible thread. Should it reveal at pace, or appear whole with the place kept? X3.5 covers unseen windows; the return is unspecified.
10. **Two windows on one thread.** They share a model and stream store. Windows with different scroll positions, holds and widths should be in the harness, since P5.5 stops pacing for a thread "nobody sees" and must ask every window.
11. **Low power and heat on the phone.** The drafts record the state. None says whether the app should do less, for example a slower reveal beat.
12. **Taking a thread elsewhere.** X5.5 copies a reply. Exporting or sharing a thread is not mentioned; note it as out of scope.

## (g) Where the drafts disagree

The final plan must pick one of each.

| Topic | Positions | My recommendation |
|---|---|---|
| Counters | Debug only (L3.1, X0.1) or also in Release (P0.1, A0.1) | Release, behind a switch: T needs them and J12 says to test what ships |
| Live command output | Client only (P2.4) or through wire and storage (A2.3) | Client first. It removes most of the cost and can be undone |
| B4 replies | The client compares prefixes (P3.1, A2.4) or the coordinator declares snapshots (X3.4) | Declare at the source, compare at the edge, and fall back to a whole replacement on a mismatch |
| Repairing a gap | Buffer events until the reads return (P1.3) or replay from the log (A1.1) | Replay first, reread when it cannot; one owner for both |
| First pull request | Counters and growth tests (L), a main-loop meter (T), or a fix (plans) | Counters and growth tests, with one failing test for F1. The meter second |

The disagreement about first pull requests matters most: three drafts each assume theirs is the base of the others.

There is also no single list of **what would stop each item**. L and T say when to give up on instruments; the plans say "speculative" but rarely give the number that cancels the work. P4.4, P5.2, P5.3 and A3.2 are the largest and should each carry one.

## Not established

- No timing here is measured. c1 to c3 are the best candidates for a first measurement, not proven problems.
- How many times SwiftUI calls `sizeThatFits`, or whether it lays out every step of the 0.22 s slide.
- Whether missed taps in the iPhone tests (#530) come from a busy main thread.
- The commit survey matched by PR number and hash, so a report that described a commit without either would look like a gap.
