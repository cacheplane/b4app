# Threadplane: Angular chat transcript composition and measured history

Source: `/Users/blove/repos/angular-agent-framework` at `ae616351a` (2026-12-31, 0.5.0-rc.9). Read-only: source, tests and git history. Nothing was built or run, so every number below is quoted from a commit, changelog or spec, not re-measured. `gh` was not used, so pull request bodies and discussions were not read; "PR" means the number in the commit subject. Statements marked **(inferred)** are mine.

Paths: `CH` = `libs/angular/chat/src/lib/compositions/chat`, `PRIM` = `libs/angular/chat/src/lib/primitives`.

## 1. How it works today

### Shape

```
agent (messages signal / immutable row reader)
  -> ChatComponent (scroll region, pin state, run state, classifiers)
       -> chat-message-list[chatTranscript]   private, declares its own row views
            history container    settled rows
            response container   only the live assistant answer
            optional MeasuredHistory           experimental windowing, off by default
```

| File | Role |
|---|---|
| `CH/chat.component.ts` (2,148 lines) | Shell, following, wheel intent, focus return, classifier and markdown-document caches, status announcements |
| `CH/chat-transcript.component.ts` (428) | One row template, keyed row map, targeted reconcile |
| `CH/measured-history.ts` (704) | Opt-in windowing: heights, spacers, anchors, keyboard, disclosures |
| `CH/transcript-use.ts` (100) | "Is the person using something in the transcript?" |
| `CH/chat-navigation.directive.ts` | `scrollToMessage(id)` with outcomes `scrolled`, `not-found`, `superseded`, `unavailable` |
| `libs/core/src/contracts/message-history.ts` | Private identity token: "only the last message changed" |
| `libs/langgraph/src/runtime/shared-transcript.ts` | Immutable versions sharing one prefix; public array built lazily |
| `libs/langgraph/src/runtime/ownership.ts` | Where the runtime certifies that a prefix is unchanged |
| `PRIM/chat-message-list`, `PRIM/chat-message`, `PRIM/chat-tool-calls`, `PRIM/chat-reasoning` | Public list, and the row's parts |

### Default data flow for one streamed delta

1. The runtime publishes a new messages snapshot. When it has proved the prefix is unchanged, both snapshots carry the same history token. **Only the LangGraph runtime does this**; AG-UI and custom adapters never set the token, so they take the full scan on every delta (see Missed, 1).
2. `ChatComponent` brings its classifiers and markdown documents up to date (`chat.component.ts:1616-1719`). With a matching token it visits only the last message.
3. The transcript has a single effect (`chat-transcript.component.ts:324-340`) which calls `#reconcile` inside `untracked`.
4. `#reconcile` (343-427) loops over the last index only when the token matches (354-385). Otherwise it scans all rows, but calls `view.detectChanges()` only for a row whose message identity, content, role, index, owner or previous role changed (405-424).
5. The live answer sits in a separate view container owned by the parent's change-detection tree, so changing inputs inside it cannot dirty the history (291-296). This isolates message text. It does not isolate agent-wide tool-call signals, which every assistant row reads (see Missed, 2).
6. A resize observer keeps the bottom in view, if following (`chat.component.ts:1350-1381`, `1510-1539`).

The list declares its own views for a stated reason (`chat-transcript.component.ts:50-51`): projecting rows from `ChatComponent` "would mark every outlet for refresh on each publication". `currentMessages` is a plain field rather than a signal, so rows can look at neighbours without subscribing to the whole list (299-301). `invalidate(id)` handles a change that belongs to one row, such as classifier metadata (303-321).

### Measured history (experimental)

`ɵprovideMeasuredHistory()` (`measured-history.ts:30-41`). At HEAD I found it used only by its spec and the `examples/chat/angular/measured-history` fixture, never by an app. Without `ResizeObserver` it returns nothing and the default renderer runs.

- **Window.** Binary search over cumulative edges; one viewport of overscan on each side (44-60). At or below 32 rows everything mounts. Above that the first pass mounts 16 rows at the tail (or around the restored position), and the first measurement follows on an animation frame (284-358).
- **Heights.** Mounted rows are measured. Unmounted rows are estimated from one sample per role, scaling only the wrapping text part by character count, and only when the sample has at least two lines (73-80). With no sample the guess is 100 px (579).
- **Cache.** By message object, previous role and wrapping width; the three most recent widths are kept (87-102, 507-517). Font loading clears it.
- **Spacers.** `aria-hidden` elements; the flex basis is an integer and the fraction goes in a margin, since "a multi-million-pixel flex basis can round away the fraction" (673-703).
- **Anchor.** The actual visible element and its offset. In `applySizes`, the anchor correction applies only if `scrollTop` has not changed since the anchor was taken, and only above 0.5 px (606-613). Two other corrections have no such guard: the restore after a remap (597-605) and `refineWindow` (618-639), which run synchronously against a position just read.
- **Live answer.** Never part of the index. "Its token updates never remeasure history" (366-389).
- **State outside views.** Focused rows and open editors stay mounted outside the window. Disclosure overrides live in a weak map keyed by the immutable message, never as retained views (454-500).
- **Data.** Reads rows through `ɵagentMessageRows`, so the public array need not be materialised (324-340 of the transcript).

## 2. History

### Phase A: scrolling and bubble churn (Apr to Oct)

| Date | Commit / PR | What happened | Lesson |
|---|---|---|---|
| 04-06 | `31ecda260` #32, `520c27dc7` #34 | Smooth auto-scroll, then forced scroll on new messages | Seeds of the next bug |
| 05-01 | `a0b028609` #172 | Profiling a live reply: 37 `scrollTo` calls in 2.87 s, 33 smooth. Replaced by a direct `scrollTop` write; the same prompt then made 0 `scrollTo` calls and 1 write | Never animate a follow per token |
| 05-19 | `85e086394` #461 | Typing indicator hidden once the bubble streams | One sign of activity |
| 05-19 | `e6cc08630` #471 | Checkpoint marker and row wrappers removed; "undiscoverable" | Flatten rows; delete runtime concepts nobody uses |
| 06-23 | `a8ee48fae` #724 | Consecutive reasoning steps merged into one pill | Group by meaning, not by message |
| 10-23 | `9cef5eae5` | Idle typing indicator removed from layout | Hidden must also mean no space |
| 10-31 | `a11b2225f` | Upward scrolling survives streaming; wheel intent state machine | Position alone cannot tell the reader's scroll from your own |

### Phase B: less work per token (Nov)

| Date | Commit / PR | What happened | Lesson |
|---|---|---|---|
| 11-01 | `4e24bcddf` / #1431 | Classifier updates cached, ids indexed | Remove scans per row first |
| 11-02 | `db88560ba` #1435 | Task-level UX review in three browsers: a reply's arrival stops re-pinning a reader; focus continues when a control removes itself; "Response stopped" | Evaluate tasks, not components |
| 11-05 | `f34eca5f5` | Tail update of a 10,000-message transcript: reads of the shared `messages()` signal **15,007 to 7** (also 7 at 20 messages). Only that one getter is counted: rows were still visited and compared O(n) until #1732. Commit calls it "deterministic work-count evidence, not a native latency, CPU-time or FPS claim" | Make work independent of length and state what the number means |
| 11-06 | `12c669dc3` #1453 | Messages with no tool calls return before reading subagents or templates | Empty groups must cost nothing |
| 11-06 | `b8023da76` #1460 | iOS Safari viewport and reading position; composer cap min(40% of visual viewport, 320 px) | Keyboard and composer are part of the scroll problem |
| 11-07 | `d38a564cf` #1475 | Shared config reads once per template; at most 20 reads at both 20 and 1,000 messages | Hoist shared reads |
| 11-08 | `cb9b45c19` #1480 | Historical markdown bodies skipped on tail updates | |
| 11-08 | `7e0787edb` #1488 | **Same-day fix of #1480.** Per-row signals had been enrolled in the shared ancestor consumer. Bridge effects and untracked host reads added; dependency count may differ by at most 4 across 20, 40 and 80 rows | Fine-grained state is not fine-grained if a shared parent reads it |
| 11-11 | `cddc860e9` | Approval records moved inside the row; as siblings of every row they made long transcripts "far slower to build" | Per-row optional siblings multiply |
| 11-11/12 | `9ae2490ec`, `4f8b8bb5f`, `55c9b53e6`, `f366d9aec`, `a95fff73c` | Per-call sources added, reverted, reapplied (no reason found in the messages); then sources in rows only while the group is open | Do not render the closed group's detail |
| 11-12 | `c4ac698a8` #1569 | Test history cut from 10,000 to 2,000; the first took over two minutes in jsdom | A bound needs two sizes, not a huge one |
| 11-13 | `3c31e31af` #1580 | Hidden action row for past answers 52 px to 28 px; the gap had been 76 px | Reserved invisible space is visible space |

### Phase C: isolate the live row, then share data (Dec)

| Date | Commit / PR | What happened | Lesson |
|---|---|---|---|
| 12-12 | `37f7843d7` #1719 | LangGraph snapshot reconciliation batched | Fix the producer too |
| 12-12 | `0303d7b9f` #1728 | Private transcript with its own row views and a separate live container | Give the streaming row its own update boundary |
| 12-13 | `8c1de6804` #1732 | History token: skip the O(n) scan when only the tail changed | The producer knows; let it say so |
| 12-13 | `11110a8f5` #1735 | Controls observe run state themselves | A run starting must not refresh every row |
| 12-15 | `b750a0436` #1766 | Experimental measured history and navigation (2,031 insertions) | See below |
| 12-15 | `40b2b5641` / #1785 | Rows mounted inside a resize delivery made WebKit report a loop error; mounting deferred to next frame | Never extend the window inside a size callback |
| 12-16 | `5da85f71b` #1790 | Follow late growth only while pinned | Late growth is content too |
| 12-22 | `6773ceafb` #1895 | Scroll and focus work skipped in prerender | |
| 12-26 | `f210dda96` #1966 | Hold place and focus while a control is used; row rekeying; container moves avoided | Following must yield to use |
| 12-29 | `09bfe6bc9` #2009 | Immutable rows shared from runtime to measured renderer | Do not rebuild an array to read its last item |

The changelog (0.4.0-rc.3) states the combined result of #1719, #1728, #1732 and #1735: **10,000 history messages and 200 text deltas, median completion 5,124 ms to 98 ms**. The gain is not split by change, #1719 is session work rather than rendering, and I could not find the harness. It should not be read as the effect of view isolation alone.

### Measured history: five designs in one day

These prototypes are on side branches; HEAD has the squashed #1766.

| When | Commit | Design | Outcome |
|---|---|---|---|
| 12-13 03:51 | `11ec3853f` | CSS `content-visibility: auto` with intrinsic sizes | Replaced the same day. Views still exist, so the framework still owns every row **(inferred reason)** |
| 14:53 | `31288bfdf` | Real windowing, after mounting everything once to measure | Replaced: first open pays full cost |
| 19:05 | `a5b414198` | Hidden probe measures clones in batches of 24 rows or 4 ms | Replaced 81 minutes later |
| 20:26 | `732279e48` | Measure only rows actually shown; cache by width; estimate the rest | Kept |
| 21:58, 23:03 | `3e732328c`, `dcfe7d942` | Reading position, editors, focus; disclosures without retained views | Kept |
| 12-14 | `a703b28db`, `0c5a94c98` | Prepend, delete, branch, keyboard, positions; navigation | Kept |

**Not merged:** `08316fb4c` and `64b39e909` (12-20, branch `blove/multi-turn-revisions` among others) replace the cumulative array with a Fenwick tree (O(log n) per height change) and carry the exact positions of sparse corrections. `git grep` finds neither `HeightIndex` nor `ɵmessageCorrections` at HEAD.

## 3. Performance techniques

| Technique | Problem solved | Evidence / effect |
|---|---|---|
| Producer-certified tail change (`message-history.ts`, `ownership.ts`) | Comparing the full list per token | 0 historical classifier updates at 1,000 rows; 200 deltas over 10,000 rows with 0 public array reads and under 128 history reads per step (`measured-history.spec.ts:18-77`; measured renderer only, with a hand-made reader, a stub `ResizeObserver` and no layout). The default renderer's equivalent is `chat-render-work.spec.ts:87-117`: 0 history id reads for a certified delta over 20 rows |
| Token is never inferred from ids, length or a shallow freeze; unmarked snapshots reconcile fully | Silent staleness | In-place mutation and mid-history edits are tested to still render |
| Live answer in a separate container | Its dirtiness reaching the history | #1728 |
| Per-row view with a changed check | Refreshing siblings | Only row 8 checked in `chat-shared-template-reads.spec.ts` |
| Per-row effect as a bridge (`chat.component.ts:1675-1683`) | Shared consumer subscribing to n rows | At most 64 dependencies, spread at most 4 over 20/40/80 rows |
| Controls subscribe to run state (`2119-2147`) | Run start or end refreshing all rows | `chat-render-work.spec.ts` |
| Shared computation per agent for loose subagents (`chat-tool-calls.component.ts`, `loosePlacement`) | Each row reading agent-wide data | Reads messages only while some child names no call |
| Early return for empty groups | Cost on ordinary messages | 0 subagent reads asserted |
| Clock runs only while a group is active | Idle timers | One 1 s interval, cleared when idle |
| Versions share one base, no chain; array materialised lazily | Memory and O(n) copies | "Do not retain earlier arrays: a long stream publishes many of them" |
| Instant bottom write from resize | Smooth-scroll queue | 37 calls to 1 write |
| Windowing with on-demand heights | View count | At most 32 mounted of 500 in unit test; under 40 of 240 to 480 in browsers |
| Width cache of 3 | Re-measuring on resize without keeping a layout per pixel | Tested as LRU |
| Deferred parts | Start-up weight | #1696: initial JS 1,071 to 998 kB; budget now 471,712 bytes in `scripts/footprint/budgets.json` |

## 4. UI and UX rules

**Following**
- Pinned tolerance is 150 px, strict (`chat.component.ts:187-194`). While a control is in use nothing scrolls at all; `below < 33` only decides whether the state counts as pinned, that is, whether the return button shows (`#followIfPinned`, 1516-1519).
- Re-pin on the person's own send, retry or regenerate, on transcript replacement, and on the return button. Never because a reply arrived.
- **Unpinning is still a distance test.** A confirmed upward wheel only gets past the guard for programmatic scrolls; `#syncPin` (1461-1468) then unpins only at 150 px or more from the end. A reader who scrolls up 149 px is put back at the bottom by the next follow (tested: `chat.component.spec.ts:1380-1402`, "within tolerance", 1851 returns to 2000).
- An upward wheel is considered only if it really moved this scroller: cancelled, downward, no-movement and nested-scroller wheels do not count (1262-1314).
- If a control is pressed or focused, or text is selected, following waits (`transcript-use.ts`). Scrolling to the end ends the hold only if the person did it.
- The return button floats over the transcript, says there is streaming when there is, and takes no layout. React had it in its own row, which resized the transcript by 44 px plus a gap and moved content under the pointer (`1347fa5d4` #1955).

**Rows**
- Typing indicator only until an assistant bubble streams, then nothing extra.
- Reasoning: one pill per run; opens by itself only for the first step; a manually opened pill stays open; no invented duration when timing is unknown.
- Settled tool work collapses to one line; failures and confirmed receipts stay visible outside the closed group; opening is kept by keyboard focus inside.
- Actions have reserved space at opacity 0, so hover moves nothing; always shown on the latest answer and on touch. The wrapper and the row must share one reveal rule, or touch devices get invisible, tappable buttons (`db88560ba`).
- No actions on an empty answer. Stopped is distinct from finished.
- A reasoning-only row is rekeyed to the answer's new id rather than replaced (368-373).

**Focus and accessibility**
- Transcript is a named, keyboard-scrollable region; speakers are named; `dir="auto"` per message.
- Tokens are not announced one by one; only "Response complete." or "Response stopped." (440-442).
- When a control removes itself, focus continues in the composer, and only if focus would otherwise be lost.
- Windowed rows expose logical position and set size; Home, End and arrows move between messages but do not steal keys from editors or controls.

**Design guide** (`docs/design/chat-ui-guide.md`): "The conversation is the interface"; words carry state and colour supports it; quiet by default; one moving element per view; never claim what has not happened. Column width 48rem; no bubble for answers; animate only opacity and transform (150 ms, 250 ms for travel). The motion section is marked "Target", so it is a decision, not a description of all code.

## 5. How it is tested and measured

- **Work counts instead of clocks.** Specs count signal reads, classifier calls, template update passes, reactive dependencies and array element visits, usually at two or more history sizes. `chat-render-work`, `chat-shared-template-reads`, `chat-owned-presentation-dependencies`, `chat-owned-markdown-compat` (`CH/*.spec.ts`). Some emit JSON.
- **Honest limits in the test.** The 1,000-row compat spec notes that a raw content scan "remain[s] necessary O(N)" and asserts it happens (at least 501 reads), so a skip is not mistaken for no work.
- **Correctness beside skipping.** The same suites prove that same-object mutation, shortened content, role change, thrown classifier (retried) and thread replacement still update.
- **Following**: `chat-following.spec.ts` (532 lines) and about 25 event-order cases in `chat.component.spec.ts:1190-1660`.
- **Real browsers**: `examples/chat/angular/measured-history`, Chromium, Firefox and WebKit, one worker, no retries, any page error fails. Anchor drift at most 1 px across prepend, delete, branch and regenerate; 240 disclosures reopened; observers counted after teardown; compared with the full renderer. Its README says: "This is a correctness suite. Timing comparisons belong in the benchmark harness."
- **Flakes**: Firefox reveals the caret a frame after an editor is filled and undid the test's jump. Fixed by settling first, with assertions unchanged (`2e9b916d9`, `e6ca4f4a5`).
- **A manual browser profiler does exist** (corrected): `libs/answer-ui/e2e/transcript.ts`, run with `nx run answer-ui:profile-transcript`. With `--control` it measures "the cost of the transcript alone": main-thread, script, layout and style ms while an answer streams, ms per event, long tasks, DOM mutation batches, heap, RSS, idle work and reload time. Details in Missed, 3.
- **Not found**: the harness behind 5,124 to 98 ms, any committed result from that profiler, a CI gate on transcript time, frame-interval or dropped-frame measurement, or field telemetry about rendering. `tools/tool-rendering-benchmark` compares tool presentation, not latency.

## 6. Lessons (platform-neutral)

1. **Give the live reply its own update boundary.** Settled rows should not share an invalidation scope with it. (#1728)
2. **Carry "only the tail changed" as a fact from the producer.** Do not rediscover it by comparing n rows; do not guess it from ids or counts; fall back to a full compare when it is absent. (#1732, `ownership.ts`)
3. **Check who subscribes, not only how small the state is.** #1480 split state per row and still made the shared parent depend on every row until #1488. In SwiftUI terms **(inferred)**, reading per-row observable values in a parent's body has the same effect.
4. **Let small controls observe volatile global state.** Running, disabled and connected flags should not be parameters of every row. (#1735)
5. **Assert that work does not grow with history.** Count at two sizes. 15,007 to 7 is robust in CI on a busy machine; milliseconds are not.
6. **But also measure time, and keep the harness.** The most persuasive number here cannot be reproduced from the repository, or divided among its four changes. The later transcript profiler (Missed, 3) is the pattern to copy, together with its results, which were not committed.
7. **Follow with direct positioning, coalesced by layout.** Never one animation per token. (#172)
8. **Following is a state with intent, not a distance test.** Own send re-pins; arrival does not; an upward gesture that ends 150 px or more from the end unpins; use of a control holds. Threadplane still lacks a true intent rule for small upward scrolls, which a native design should not copy. (`a11b2225f`, #1435, #1966)
9. **Never undo a newer scroll with an older correction.** Record the position with the anchor and skip if it moved.
10. **Anchor to the visible element, not to an estimated offset**, with an order of fallbacks when it is deleted: successor, then predecessor.
11. **Measure on demand.** Measuring all first and measuring in the background were both built and dropped within a day in favour of measuring what is shown.
12. **Key a height by everything that changes it**: content identity, neighbour, width and fonts. Bound the widths kept.
13. **Avoid mounting or growing inside a size callback.** Correct sizes now, extend the window next frame. (#1785. The code defers window extension only: a `reflow` inside a delivery can still mount when nothing is mounted yet, or mount everything when rows are hidden, 545-555.)
14. **Keep interactive state outside row views.** Disclosure, draft, focus and selection must survive recycling; pin the focused row or editor instead of all rows.
15. **Windowing is mostly correctness work.** Editors, focus, keyboard order, accessibility positions, prepend, branch and late growth needed more commits than the range calculation, and it is still experimental. Isolate the live row and cut per-token work first.
16. **Do not render what is closed, and make empty parts free.** (#1453, `a95fff73c`)
17. **Avoid optional siblings per row** in a lazy or keyed list; put them inside the row. (`cddc860e9`)
18. **Preserve identity when the runtime changes ids**, or a view flashes, loses focus and restarts its animation. (#1966)
19. **Do not let controls change the transcript's geometry** on hover or when they appear. (#1580, #1955)
20. **Commit a cache witness only after the work succeeded**, so a failure is retried. (`chat.component.ts:1616-1719`)

## 7. Open problems and weak spots

- **The default renderer still mounts every row.** Per-token work is bounded, but initial build, memory and layout grow with the thread. Windowing is off by default.
- **The default path reads `agent.messages()`**, which materialises the public array: a `slice` of n references plus a freeze for every published LangGraph version (`shared-transcript.ts:61-79`). So default per-delta work is O(1) in row checks but still O(n) in one cheap copy. The transcript uses the shared reader only when measured; `ChatComponent`'s own effects use it always.
- **Index is part of every row's context**, so prepending older messages makes every default row count as changed.
- **An unmarked snapshot is O(n)**, including one correction in the middle. Sparse corrections exist only on an unmerged branch.
- **Height edges are a cumulative array**: a changed height rebuilds an O(n) suffix or more. The Fenwick alternative is unmerged.
- **Estimates by character count are coarse** for tables, code and images **(inferred)**; correction depends on the row being shown.
- **If the transcript is hidden, the measured renderer mounts everything** (547-555).
- **Interactive blocks restart** when their row is unmounted (`docs/superpowers/specs/2026-12-22-generative-ui-design.md:311`).
- **Saved disclosures depend on template order** within the row, so a changed row structure could restore the wrong one **(inferred)**.
- **Browser find cannot see unmounted rows (inferred).** Selection across the window edge is not something I found tested.
- **Three following thresholds** (150 px, 33 px, 1 px) and a wheel-only state machine; touch and keyboard take other paths. Much of `ChatComponent`'s 2,148 lines is this.
- **Tool ids are looked up linearly**: `resolveMessageToolCalls` runs `all.find` for each id in each message, so tool-heavy threads can be quadratic on a full refresh **(inferred from code)**.
- **No field telemetry** for jank, first paint of a long thread, or follow errors. Regressions are caught by counts, by the manual profiler, or by a person.
- **Tool-argument streaming touches every assistant row** (Missed, 2), and **AG-UI never gets the tail-only path** (Missed, 1).

## Verification

Second pass at `ae616351a`, by reading code, specs and commits. Nothing was run. Statements above were corrected where they stood.

1. **Live answer has its own update boundary: confirmed for message text, corrected as a general statement.** `chat-transcript.component.ts:50-51, 291-296, 402-424` as cited; `chat-shared-template-reads.spec.ts:49-71` shows that only row 8 of 9 is checked. It does not hold while tool arguments stream (Missed, 2). Also, the boundary moves: when a new message follows, the finished answer is detached from the response container and inserted into history, and is checked once more (413-424).
2. **Producer certifies the tail; the renderer never guesses: confirmed, scope corrected.** `message-history.ts` uses weak-map tokens; `ɵrecordMessageHistory` requires equal length, assistant tails and the same tail id. It is called in production code only from `libs/langgraph` (`ownership.ts:391, 419`, `shared-transcript.ts:67`). The 10,000-row / 128-read test covers the measured renderer with a synthetic reader, not the default renderer or a real session. A single unmarked snapshot costs one full compare, as does any append (a new user message, a tool result): the default path requires equal length, while `ɵonlyTailChanged` (one assistant append) is used by `ChatComponent` and the measured path.
3. **Per-row state read by a shared parent: confirmed.** #1480 landed 2026-11-08 01:26, #1488 at 15:58 the same day. The reason is in the code comment (`chat.component.ts:1675-1677`), not the commit body. Bounds of 64 and 4 are at `chat-owned-presentation-dependencies.spec.ts:81-82`.
4. **Work per token independent of history, 15,007 to 7: number confirmed, meaning corrected.** The spec spies on `agent.messages` only and publishes fresh wrappers for all 10,000 messages. It proves one getter is no longer read per row, not that total work was O(1). Row-level independence came later (#1728, #1732), for LangGraph.
5. **5,124 ms to 98 ms is a combined result: confirmed.** `CHANGELOG.md:333`. No commit message in any branch between 12-10 and 12-20 contains the figures or a harness. The sentence attaches the number to "The LangGraph session processes a snapshot as one batch", so #1719 may be most of it **(inferred)**.
6. **Smooth scroll per token was the jank: confirmed.** `a0b028609` body and the comment at `chat.component.ts:1316-1321`.
7. **Following is a state with intent: partly corrected.** Send, replacement and hold rules hold (1235-1240, 1335-1347, 1516-1519). The upward gesture still unpins only at 150 px or more. The 33 px value is for the button's state during a hold and never resumes scrolling.
8. **Three windowing designs dropped within a day: confirmed.** Timestamps 03:51, 14:53, 19:05, 20:26 (-0800) and the diffs match: `content-visibility` with observed intrinsic sizes; mount all, then measure; hidden clone probe with 24 rows or 4 ms per batch. No commit records why, so the reasons remain inferred. Each was opt-in and unmerged. `content-visibility` was dropped for the transcript only; the website still uses it for documentation code blocks.
9. **Strict correction rules: confirmed for the anchor, narrowed for the rest.** See the corrected Anchor bullet and lesson 13. `40b2b5641` is the branch commit; `f44df101b` is the merged #1785.
10. **Disclosure, focus and editor state outside recycled rows: confirmed.** `measured-history.ts:457-470, 478-479`; `history.spec.ts:407-449` (240 opened, 240 restored, fewer than 40 mounted), three engines in `playwright.config.ts`, run in CI (`.github/workflows/ci.yml:971-973`). Limit: an edited or regenerated message is a new object, so its disclosure restarts by design, and arbitrary component state inside a row is lost.
11. **Default mounts every row; no transcript timing: first half confirmed, second half wrong.** `ɵprovideMeasuredHistory` appears only in its source, its export, its spec and the fixture. A transcript profiler does exist (Missed, 3). Rendering telemetry: none found; the lifecycle signals (`streamStartedAt`, `inputSubmittedAt`) are session milestones, not render timings.
12. **Fenwick tree and sparse corrections not shipped: confirmed.** Neither commit is an ancestor of HEAD; no match in `libs`. `08316fb4c` contains both `HeightIndex` and `ɵmessageCorrections`; `64b39e909` extends the runtime side only and does not touch `measured-history.ts`. `applySizes` rebuilds from 0; `refineWindow` rebuilds from the first mounted row.

Not checked: pull request discussions (`gh` was not used), and any timing on a real machine.

## Missed by the first pass

### 1. The tail-only fast path exists for LangGraph only

`git grep ɵrecordMessageHistory` finds no caller in `libs/ag-ui`, `libs/react` or anywhere outside `libs/langgraph` and tests. AG-UI's `projectMessages` (`libs/ag-ui/src/runtime/message-projection.ts:494-506, 625-`) states "Selection is O(N)": on each publication it rebuilds drafts for all messages and a `Map` of the previous ones, then returns the same object for each unchanged message and the same list if nothing changed. In the chat, every AG-UI delta therefore means:

- a full reconcile loop: one `Map` lookup and seven comparisons per row, plus the `structural` scan;
- a full classifier/markdown reconcile (`chat.component.ts:1642`), the user-message scan (1331) and the live-id cleanup pass (1404-1428);
- but still only one `detectChanges()`, because unchanged messages keep their identity.

So there are two independent layers: **identity preservation** avoids re-rendering, and the **certificate** avoids comparing. The first is the essential one. For b4app, stable equality or identity per message is the first requirement on every runtime adapter; a "tail only" flag is a second step, and must be set by every adapter (or by the shared session layer) or the slowest runtime keeps the old cost.

### 2. Streaming a tool call's arguments invalidates every assistant row

Each assistant row holds a `chat-tool-calls` and a `chat-tool-views` component. Each computes from `resolveMessageToolCalls(agent, message)` (`PRIM/chat-tool-calls/resolve-message-tool-calls.ts:21-41`), whose first statement reads `agentToolCalls(agent)`, that is `agent.toolCalls()` and `agent.streamingToolCalls()` (`agent/read-agent.ts:63-76`), **before** checking whether the message has any call. The consequences follow from the code; none was measured:

- Every assistant row subscribes to the thread-wide lists, including rows with no tool calls.
- The function returns a new array each time (`[]` or a fresh `filter` result), and `toolCalls` (`chat-tool-calls.component.ts:342`) has no `equal`. `groups` (363-438) also returns a new array each time. So a change in the lists marks every such row's tool component for refresh.
- `streamingToolCalls` changes on every argument delta. Cost per delta is thus O(assistant rows), plus one linear `all.find` per call id, so O(calls squared) over a tool-heavy thread.
- With `views` configured, `chat-tool-views` rebuilds a spec for every matching historical call, and `resultRecord` runs `JSON.parse` on string results again (`chat-tool-views.component.ts:67-73, 116-127`). Each new spec object is a changed input to its renderer.
- Existing guards miss this. The early return of #1453 comes after the subscription, and it avoids subagent and template reads, not the call-list read. The work-count specs vary text, run state and configuration, not `streamingToolCalls`, at two history sizes.

This is the "shared parent" mistake of #1480 reversed: many rows reading one volatile collection. For b4app, an agentic app where most deltas may be tool activity, the rule is: file steps by message or turn **once**, at the producer; give each row only its own steps with value equality; and add a work-count test for *tool* deltas as well as text deltas.

### 3. A real transcript profiler exists

`libs/answer-ui/e2e/transcript.ts` (841 lines), first added as part of #1920 (`5981cb9c9`, 2026-12-23) and moved to its present path by #1967; target `profile-transcript` in `libs/answer-ui/project.json`. It is filed under Answer UI, which is why a search of the chat folders does not find it.

- **Setup.** Drives the built production React and Angular example chats in Chromium against the real Python graph, with the model replaced by recorded answers replayed 12 characters every 60 ms. No model call or network.
- **Workload.** Conversations of 1, 5 and 20 answers (`--counts`). The last answer streams slowly while earlier ones sit idle.
- **Control.** `--control` sends the same prompts and text but leaves the fences as quoted code: "That is the cost of the transcript alone" (408-412).
- **Streaming metrics.** Chrome DevTools `TaskDuration`, `ScriptDuration`, `LayoutDuration` and `RecalcStyleDuration` before and after the stream; `taskMsPerEvent` and `scriptMsPerEvent`, dividing by the number of message events received; long-task count and total ms from a `PerformanceObserver`; DOM mutation batches.
- **Settled metrics.** After a forced collection: main and worker heap, and renderer RSS.
- **Idle metrics.** A 10-second window after the run which records main-thread ms, DOM mutations, messages and requests. This catches animation or timers that never stop.
- **Reload metrics.** Time to composer, first block and all blocks.
- **First frame mode.** `--first-frame [--trials n] [--network kbpsxms]` measures from the token that opens a block to its first usable frame, placeholder and frame separately.
- **Correctness inside the profile.** It asserts block counts, no page errors and preserved edits, so a fast but broken run fails.

It is not in CI (no reference in `.github`), and I found no committed transcript results, so there are no baseline numbers to quote. `libs/answer-ui/BENCHMARK.md` (#2004) is a sibling for interactive blocks; it reports p95 input and restore times, targets under 100 ms and 250 ms, warns rather than fails on timing because hardware varies, and says to investigate increases over 10% in median across comparable trials. It explicitly excludes the enclosing chat UI and streaming.

What transfers to b4app: replay a recorded reply at a fixed rate; report **main-thread ms per event at several thread lengths**; add an **idle window** (b4app has had whole-window redraws from repeating animations); a **control** run that separates transcript cost from feature cost; correctness assertions in the same run; timings advisory, work counts gating.

### 4. A row in use is not moved, because moving it loses focus and drags

#1966 (`f210dda96`) changed the split between the two containers. While `inUse(list)` is true (pressed, focused or selected), rows already in the response container stay there and later rows join them (`chat-transcript.component.ts:376-384`); they move to history once the use ends. Test: `chat-following.spec.ts:400-430`, which also prepends an older message during the hold. This is the cost of having a separate live container: the promotion from "live" to "settled" is itself a disruptive event. A native design should either let the live row and the settled row be the same view with the same identity, or defer promotion while the row is in use.
