# Feasibility critique of the five drafts

Written as a sceptical b4app maintainer. Everything was read at worktree HEAD `8c32e60e`; `origin/main` was `3dd6359d` (adds #526, #531, #534, #535) and was read only where named. **Nothing was built, run or timed**, so every verdict about cost is a reading of code. Line numbers marked `~` are approximate.

Paths: `UI/` = `Sources/WorkspaceUI/`, `TV` = `UI/TranscriptView.swift`, `DT` = `UI/DenseTranscript.swift`, `WM` = `UI/WorkspaceModel.swift`.

Verdicts: **sound**, **measure first** (premise about cost is unproven), **wrong premise**, **conflicts** (with a named decision; needs an amending one), **not worth it**.

## 1. What matters most

1. **Two real defects justify work without any benchmark**: the window that cuts away an opened turn (F1/F2), and reads that overwrite newer events (F4). Neither fix in the drafts is complete; see 2.1 and 2.3.
2. **The event-gap defect (F3) has a much smaller cause than the drafts repair.** One non-atomic pair of calls in `SocketServer.serve` opens the hole. Fix that and coalesce the repairs; the gate, buffer and replay are over-built, and replay cannot work on the phone at all.
3. **No draft has a number showing b4app's transcript is slow.** The recorded timings I found cover the parser, code colouring and one synthetic tick. Projection caches, equatable rows, display-link clocks, off-main decoding and tail-first opens are all copied from lessons about a DOM renderer or a per-token recompute. Hold them until a counter or a Release trace on a real-sized thread says so.
4. **Five items collide with recorded decisions** that drafts either missed or called absent: D-278, D-236, D-252, D-255, and a deliberate field rule in `loadDetail`.
5. **One item should be deleted**: "skip the follow when already at the end" removes the mechanism that follows.
6. The drafts specify **four incompatible counter designs** and three window-anchor designs. Choose one of each before any PR.

## 2. The correctness items, checked in depth

### 2.1 Window anchored while the reader holds it (pipeline 1.1, experience 1.1, architecture 1.3)
**Sound; first. Reopens a part of D-255 that was deliberately deferred.**
- Real: `DenseTranscript.window` (DT:327-339) always takes the last `shown` rows. `hold()` (TV ~58) only sets `holds`. `toggle` never grows `shown`. `page` is 150 and `tabPage` 12, so opening a turn with more than about 12 rows on the iPhone can cut the row just pressed.
- D-255 recorded it: "A window cut inside an opened turn or agent is accepted ... Real, deferred", reasoning about *150* rows. D-334 cut the phone's page to 12 and did not revisit it. That is the argument for doing it now, and the new decision must amend D-255.
- **Gap in all three drafts.** An anchor that lives only as long as the hold is not enough: when the reader reaches the end of the opened turn, `reachedEnd` releases, the window returns to the last 12, and the opened line with its Hide disappears again. `toggle` must also grow `shown` persistently, as `reveal` does. The anchor is then only for arrivals.
- **Second gap.** The anchor needs the first drawn row's id, but the window is computed in `TranscriptContent.body` and `hold()` runs from a geometry closure. The id must be noted unobserved, or the window recomputed in `hold()`. Writing observed state in `body` is not acceptable.
- `showOlderPage` on main (#531) also grows `shown`; it must use the same rule.
- Measurable: yes. Pure tests beside `DenseTranscriptTests` 975-1032, plus a hosted test like `readingBackIsNotPulledToTheEndByTheStream` (`DenseTranscriptViewTests:1296`).
- Unbounded growth while a reader holds a long live turn needs a stated cap.

### 2.2 Gap repair (pipeline 1.3, architecture 1.1)
**The hole is real; the proposed gate/replay is wrong-sized.**
- `SocketServer.serve` (~151-158) reads `eventLog.sequence`, awaits the hello's write, then calls `eventLog.subscribe()`. Events between are never sent, so the first event delivered is a gap.
- After subscribing, delivery is one unbounded `AsyncStream` over one ordered socket. I found no mid-stream source of gaps on the Mac, except an event line that fails to decode and is dropped, such as an unknown kind from a version mismatch.
- The initial snapshot normally covers what was missed: `connect()` subscribes before `refreshSnapshot`, and the server reads no request until it has subscribed. What remains is a race at connect. Events dropped after the snapshot was taken but before `resetCursor` are lost until a later event raises a new gap. `observe` registers for `desync()` only after the snapshot (WM:2592), so an earlier signal reaches nobody.
- Repairs are not coalesced: every dropped event yields one desync, and each runs a whole `reconcileAfter` (WM:2593-2595).
- `MirrorTransport` answers `events.replay` with no events by design, so architecture 1.1's repair cannot work on iOS. Its statement that no client uses replay is also wrong: `RecordingSession.swift:219-224` does.
- **Do instead:** (a) one actor method that returns the sequence and stream together; (b) register for desync before the first snapshot; (c) coalesce pending desyncs into one repair, repeated once if another arrives meanwhile. A buffer is justified only if a test still loses an event after these.
- Measurable: yes, with a transport that skips a sequence. "Zero gaps in the field" needs the counter in field item E.

### 2.3 Reads carry their sequence (pipeline 1.2, architecture 1.2)
**Sound.**
- `ThreadRead.Result` has no sequence. `loadDetail` (WM ~1665-1679) and `refetch` (~2220-2230) assign the read outright, so a read begun before an event can overwrite it.
- Read the sequence *before* the rows, as `events.snapshot` does (Router ~323-329). An event may then be applied twice, never lost.
- Must be built on #531's `patchItems`, `unfinishedItems` and `transcriptItems(of:)`, which already hold a partial newer-wins rule. The drafts were written against code that is about to change.
- On the phone, the sequence is `MirrorTransport`'s own, and its overlay already merges. Test both transports.
- `ScriptedTransport` in `AttentionModelTests.swift` can hold a reply and emit events. This test can be written today; it does not need a replay framework.

### 2.4 Keep instances when a refetch changes nothing (pipeline 2.2, architecture 1.2's second half)
**Measure first; its success measure is wrong.**
- "0 projections after a refetch that changed nothing" does not hold as drafted. `detail` is one observed value, and a finishing thread's activity and read marker usually change too. `store(_:)` already skips an equal thread (WM:2045+), but any changed field redraws the transcript, and `lineOpened` is a fresh closure on each body (TV:213).
- Swift arrays do not have React's reference identity. Merging needs the same deep comparison it aims to save.
- Take the merge for correctness (2.3). Claim no speed until a counter shows it.

## 3. plan-pipeline.md

| Item | Verdict | Evidence and correction |
|---|---|---|
| 0.1 Release counters | sound, one design only | See 7. An `@Environment` counter in `MarkdownBlockView` or `InlineText` breaks their synthesised `Equatable`, which is what makes settled blocks cheap. |
| 0.2 signposts | sound | Cheap; use the transcript's existing seams. No message text in names or arguments. |
| 0.3 Release replay harness | sound, later | The `WorkspaceSmokeHarness` target exists, but only public API is reachable from it. Local tool, never a CI gate. |
| 0.4 experiments | sound | Do the tick's floor cost and the size census first; they decide most of phases 4 and 5. |
| 1.1 anchor | sound, incomplete | 2.1 |
| 1.2 read sequence | sound | 2.3 |
| 1.3 converge | sound in part | 2.2: atomic subscribe and coalescing; drop the buffer. |
| 2.1 stop building unused text | **sound, small** | `isOwnMessage` trims whole texts (DT:487-491) and `stepRow` builds `ToolEvidence.detail` for closed rows (DT:847-856). Missed by the drafts: `WorkCard.doing(under:)` calls `stepRow` only for a duration, so the card pays it too. `hasDetail` needs an equality test against the old answer for null input, null output and whitespace. |
| 2.2 `adopting` | measure first | 2.4 |
| 2.3 `Order` and `ThreadProjector` | order: sound; projector: **measure first** | `entries` does lay out every turn before cutting the window, and `WorkCard.of` sorts and builds a second tree. A shared order is low risk. A cached projector has many invalidation inputs (folds, forms, settling, held turn, plans, open work); no timing shows it is needed. |
| 2.4 client-only live output | **sound; preferred design**, wrong claim | The 250 ms, 64,000-character updates carry the payload twice (`SessionService` ~2169-2184, 2338-2361). "No decision found" is wrong: **D-278** decided that a running Codex command shows its output as it prints. The Mac card since D-393 drops in-progress output without amending that. Ask the owner whether that was meant. |
| 2.5 holds and closures out of the content | measure first, highest risk | `unfolded(card:)` and `ClosingRows.kept` run during `body`. An equality gate can leave a kept turn unfolded after release; the draft does not say what redraws it. Architecture's `folding` bump does. Moving `lineOpened` to a stable reference is a safe first step. |
| 2.6 decode off the main actor | measure first | `JSONValue.decode` really does encode and decode again. A hop adds a suspension and thus a new ordering problem; do it only after 2.3. |
| 2.7 burst batching | measure first | Deltas already go to `MessageStream`, outside `detail`. |
| 3.1 B4 replies as a declared snapshot stream | **sound with a decision; conflicts with D-252** | Real: B4 replies arrive only by refetch, and `payload.partial` shows "Partial reply." D-252 says streaming text is never derived by comparing texts. **Traps missed:** `refetch` calls `streams.turnFinished()` whenever there is no active turn, and protocol items can have a null `turnId` (`ProtocolProjection` updates it by `COALESCE`). A run started elsewhere would have its stream ended on each refetch. `replies(in:)` also reads `partial`. The `effectsUncertain` note must stay. |
| 3.2 narrow B4 read | measure first | Comes after 3.1, which may remove the need. |
| 4.1 keep settled documents | sound, small | `reset()` clears `settled`; needs a bound and content in the key. Memory must be shown. |
| 4.2 parse before showing | measure first | `MarkdownParser` is `Sendable`, so feasible. Delays the first words if the parse is long; tail only. |
| 4.3 draft read in parallel | measure first | The order is deliberate (`draftReadsOwed`). The gain is one local socket round trip. |
| 4.4 tail first | measure first, risky | See 4, item 4.2. |
| 5.1 `streaming` to the last block only | **not worth it alone** | `InlineText` compares by text and a closed `CodeFence` is unchanged, so only a cheap body reruns. Fold into other work on that file. |
| 5.2 display-link clock | time-based pacing: sound; display link: measure first | The ticker sleeps 1/60 s and then works, and counts ticks, so it slows under load: real. Computing the reveal from elapsed time fixes that with no display link. A macOS display link needs a view or screen. |
| 5.3 open paragraph | measure first | Long single paragraphs may be rare; census first. Never split a grapheme, link or emphasis span. |
| 5.4 open table | measure first | `Grid` measures all cells; pure width rules need text measurement. |
| 5.5 pause when occluded | sound, small | `updatePacing` knows only on-screen count and Reduce Motion. The end state must be immediate on return. |
| 6.1 output append wire | conflicts with D-278's wire promise; not now | `Events.swift` and `RuntimeTurnTests:1204-1223` assert that no client sees `tool.output_delta`. |
| 6.2 smaller reads | measure first | #531 and the recent-window work already change history reads. |
| 6.3 SQL per token | measure first | Coordinator cost, not rendering; its own track. |

## 4. plan-experience.md

| Item | Verdict | Evidence and correction |
|---|---|---|
| 0.1-0.4 | duplicates | Merge with pipeline 0 and lab. The drift sampler belongs in the hosted tests first. |
| 1.1 anchor | sound, incomplete | 2.1 |
| 1.2 scroll phase as intent | measure first | `TranscriptEnd.intent` guesses from height and an 8 pt step, for reasons in D-233. `onScrollPhaseChange` works in `ThreadPager` on iOS; mouse wheels, the scroller and keyboard scrolling on the Mac must be probed. Never replace the rule by phase alone. |
| 1.3 skip the follow when already there | **wrong premise; delete** | `StreamFollower` fires on the revision *before* layout. The last geometry then still says "reached", so the skip would drop nearly every follow. D-237 records that removing the anchors failed. The threadplane lesson (#172) is about animated DOM scrolls; b4app's follow is not animated. |
| 2.1 states on the end button | owner's call | D-254 left this out on purpose. |
| 2.2 VoiceOver | sound | Headings already carry the trait; who is speaking is not said. Must be heard by hand; a test cannot settle it. |
| 2.3 keyboard commands | sound with a constraint | D-233: Command-Down belongs to the composer's text view. |
| 2.4 hold on selection | measure first | SwiftUI gives no plain selection callback for `Text`. No feasible seam is named. |
| 3.1 time pacing | sound | Same as pipeline 5.2, first half. |
| 3.2 drain the last words | sound idea, effort understated | `turnFinished()` completes and then forgets every stream, and `hasReplies` drives the handover. It is medium, not small. Count how many characters are pending at the end first. It must not delay the card's settling (D-397). |
| 3.3 tune | after 3.1 | D-252 calls its numbers a first guess. Judged by eye, not a metric. |
| 3.4 B4 stream | see pipeline 3.1 | |
| 3.5 Reduce Motion, occluded | sound | Same as pipeline 5.5. |
| 4.1 parallel reads, cache | split | Cache sound; parallel read measure first. |
| 4.2 tail first | measure first | The claim that the pager already does this is overstated: it grows *off-screen neighbours*, and D-334 gives the page being opened a twelve-row window at once. Growth above a pinned visible end is what D-237's trials found unreliable. |
| 4.3 loading cue; show the field at once | cue sound; **field: conflicts with a deliberate rule** | `loadDetail` settles the draft before publishing, so the composer is live only once settled (comment at WM ~1650). Showing it early risks overwriting typing. |
| 4.4 return to place | needs a design | Clear for finished threads; in a live thread it competes with "open at the end". Owner's call. |
| 5.1 block timing twins | duplicate of lab 3.2 | |
| 5.2 tables | sound for reading; speed measure first | Tables keep natural width and scroll sideways, as documented. |
| 5.3 fold long code | **conflicts with D-236** | D-236: code at its full height. |
| 5.4 rhythm | sound | Spacing is one value between all blocks; in dark mode the code box and surface are both `0x161617` (`LLATheme.swift:82,104`). Check captures; owner judges. |
| 5.5 copy reply | sound | Listed as not done in D-252. Check it does not displace the text-selection menu. |
| 5.6 diff colours | sound | D-287 defers it as separate. "Copy diff" already exists. |
| 5.7 maths | not worth it now | No evidence of need. |
| 6.1 one vocabulary | sound, amends D-255 | The card says "Editing X" and the line "File change (N files)". `theStepTitleIsTheCardsWas` pins it. |
| 6.2 live output on the Mac | sound, owner's call | Restores D-278 in the card; see pipeline 2.4. |
| 6.3 bound opened steps | sound | `latest(of:)` bounds only the card with no plan; `opened(work)` does not. Keep a way to show all. |
| 6.4 aligned clocks | not worth it | At most a second stale; nobody has reported it. |
| 6.5 motion repairs | sound individually | A test forbidding `repeatForever` is cheap (one use, `LLAControls:199`; D-419). Plan steps are keyed by text, so a reworded step is a new row; keying by index would break moves, so neither key is simply right. Split into separate changes. |

## 5. plan-architecture.md

| Item | Verdict | Evidence and correction |
|---|---|---|
| 0.1 work counters | sound, one design | 7 |
| 0.2 transcript scripts, `ReplayTransport` | too large as a prerequisite | Existing `ScriptedTransport` covers phase 1. Add scripts when two tests need the same one. Fixtures must be synthetic. |
| 0.3 budgets | sound after a baseline | Budgets written before a measurement are guesses. Count budgets first. |
| 0.4 time by hand | sound | |
| 0.5 real sizes | sound, owner approval | Counts and sizes only. |
| 1.1 `EventGate` with replay | **wrong-sized** | 2.2 |
| 1.2 sequence and adopting | split | 2.3 sound; 2.4 measure first |
| 1.3 window | sound, incomplete | 2.1 |
| 2.1 pure reducer | not worth it yet | Large churn in `WM` with no behaviour change, while other sessions are changing the same functions. Extract the read merge alone; it is what needs pure tests. |
| 2.2 batches | measure first | Ordering against sends, folds and settling is the risk; no evidence of event floods outside `detail`. |
| 2.3 output off the wire | **conflicts with D-278** | Use the client-only store first. |
| 2.4 declared B4 snapshots | sound, amends D-252 | Same traps as pipeline 3.1. |
| 3.1 `TranscriptIndex` | sound, modest | Same as pipeline's `Order`. |
| 3.2 `TranscriptProjector` | measure first | |
| 3.3 equatable rows | measure first, highest risk | See pipeline 2.5; this draft handles release better. |
| 4.1 document cache | sound, small | |
| 4.2 off-main decode/parse | measure first | |
| 4.3 Mac tail first | measure first | |

## 6. Telemetry

**telemetry-lab.md**

| Item | Verdict | Note |
|---|---|---|
| 3.1 DEBUG counts | sound; **basis for the one design** | The only draft that noticed the `Equatable` problem. |
| 3.2 growth tests at n and 16n | **sound; best value** | Follows `ParserTimingTests`: thread CPU time and ratios, so it tolerates a busy Mac. `entries` and `WorkCard.of` are pure. State whether projection is meant to be linear in thread or window size. |
| 3.3 seeded workload | sound | One generator, shared by all. |
| 3.4, 3.5 Release harness, paired runner | sound, later, local | |
| 3.6 signposts | sound | |
| 3.7 XCTest metrics | not worth it in CI | Shared runners, and GitHub's Macs have Reduce Motion on. |
| 3.8 memory | sound as a hand check | |
| 3.9 idle work | sound | Can be a count; D-419 is the precedent. |
| 3.10 drift, gap, input latency | drift and gap sound; input latency later | |
| 3.11 ring, HUD, watchdog | not worth it | Overlaps the field meter. |
| 3.12 keep CI's timing JSON | sound, very small | The script does not set `B4APP_TIMING_DIR`. |
| 3.13 fault injection | sound | One dropped sequence and one held read suffice. |
| 3.14 census | sound, owner approval | Same as three other drafts. |

`StreamingTickTimingTests` hosts the transcript with no `card:`, and stops before run-loop work, so it is not evidence about the current Mac thread. Fix that before quoting it.

**telemetry-field.md**

| Item | Verdict | Note |
|---|---|---|
| A main-loop meter | sound, local only | Measures main-thread stalls, not frames shown; name it so. Its own cost must be measured. |
| B, C turn stages, thread open | sound | Few spans, monotonic clock. |
| D counters | duplicate | Use the one design. |
| E broken-rule counters | **sound; do early** | Gaps, repairs, stale reads refused. The only way to tell whether F3 and F4 happen in use. |
| F storage, build identity | sound, small | |
| G Diagnostics and Copy | sound | |
| H `doctor` / report command | later | A new router method needs a place in `Router.needsAccount`; the app, not the coordinator, holds these numbers. |
| I MetricKit | trial | What it delivers for a Developer ID Mac app must be shown, not assumed. |
| J signposts, K census | duplicates | |
| L phone report over the relay | not worth it | `RelayMethod` is a closed set of nine on the hub, so it needs a hub release. The phone can copy its own report. |
| M upload | agreed: do not | README:3 says "There is no telemetry." |
| schema without strings | sound | |

Two findings there stand alone: the privacy manifest has no accessed-API entry although its own comment asks for one before `UserDefaults` is used, and `package.sh` does not mention keeping dSYMs, which any stack report would need.

## 7. One counter design

Take lab 3.1's: a small lock-free-to-read counter set in `WorkspaceUI`, reached without `@Environment` in any view with synthesised equality, reset by the test. Compile it for DEBUG first. A Release variant is added only when the Release harness exists. Count: `entries` calls and turns laid out, `WorkCard.of` calls, evidence strings built, block bodies, parses, full reads, desync repairs. Tests that share process-wide counters run in parallel in this repository, so key by thread id or an injected instance; a plain global would be flaky.

## 8. Do the threadplane lessons carry over?

| Lesson | In SwiftUI |
|---|---|
| Parse append-only; keep settled blocks | Already done (D-252). |
| One owner of scrolling; the reader's intent wins | Carries over, mostly done. The window is the missing piece. |
| Do not let a late read overwrite newer state | Carries over fully (F4). |
| Declare a provider's snapshot or delta semantics | Carries over (B4). |
| Count work, not time, in CI | Carries over fully. |
| Stable references stop redraws | Partly. Values compare by content here; closures and one large observed value are the local causes. |
| Skip redundant scroll writes | Web-only here. |
| `content-visibility`, layout reads, listener cleanup | Web-only. |
| Fade in or animate text | Web styling; b4app's paced reveal has its own rules. |
| Virtualise | No. `LazyVStack` was not chosen, and D-237's end anchoring depends on the present layout. The bounded window is the local answer. |

## 9. Merged order

Each line is one pull request unless stated. Rebase on main after #531 first. Take decision numbers with `Scripts/docs-index.sh --next` when opening the PR; main already has two D-429 files.

**A. Defects, no benchmark needed**
1. Window: `toggle` grows `shown`; anchor while held; one rule shared with `showOlderPage`. Amends D-255.
2. Connection: atomic sequence and subscription; early desync registration; coalesced repairs.
3. `thread.read` carries its sequence; pure merge used by `loadDetail` and `refetch`.
4. B4: no "Partial reply." while its run is live, with a liveness signal that also works for a null `turnId`.
5. Small, separate: privacy manifest entry, kept dSYMs, `repeatForever` test, CI timing JSON.

**B. Evidence (alongside A)**
6. One counter design, seeded generator, growth tests for `entries` and `WorkCard.of`; the tick test given a card.
7. Signposts; owner-approved size census; the tick's floor cost, traced by hand in Release.

**C. Cheap and safe whatever the numbers say**
8. Stop building evidence and trimmed text for closed rows, `WorkCard.doing` included.
9. One shared order/tree for the transcript and the card.
10. Reveal by elapsed time; stop pacing when occluded.
11. Bounded cache of settled documents.

**D. Owner decides, then build**
12. Live command output in the Mac card, through a client-only store outside `detail` (D-278, D-393).
13. B4 replies as declared snapshots (amends D-252).
14. Reading: VoiceOver speakers, copy reply, diff colours, rhythm and dark code box, one step vocabulary (D-255), bounded opened steps. Independent of each other.
15. Long-code folding (D-236), end-button states (D-254), return to place.

**E. Only if B shows the cost**
16. Kept instances, stable closures, then a per-turn projector, then equatable rows, in that order, stopping when the budget is met.
17. Off-main decode and parse; tail-first open; open tables and paragraphs; display link; Release harness and paired runner.

**F. In use**
18. Broken-rule counters first, then the main-loop meter and spans, in a local Diagnostics section with Copy. MetricKit as a trial. No upload.

**Dropped:** skip-follow-when-reached, `EventGate` and replay, whole-model reducer, output append wire, clock alignment, last-block `streaming` flag as its own change, HUD, relay report, maths.

## 10. Not established

- Any actual cost: no build, test or trace was allowed.
- Whether F3 or F4 has happened in use. Both are shown from code only.
- How often long threads, tables or paragraphs occur.
- Whether scroll phases cover the Mac's wheel, scroller and keys; whether a context menu coexists with text selection.
- I did not re-read threadplane's source; section 8 relies on `lessons.md` and b4app's code. I read `lessons.md` in full only to line 420.
- How a hub already deployed treats a new forwarded event kind. My reading is that it does not filter by kind; prove it before relying on it.
