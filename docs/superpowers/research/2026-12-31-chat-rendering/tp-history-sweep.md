# Threadplane chat rendering: chronological history sweep

Repository read: `/Users/blove/repos/angular-agent-framework`, HEAD `ae616351a` (0.5.0-rc.9), 2,388 commits from 2026-03-20 to 2026-12-31.
Method: `git log/show`, grep and file reads only. Nothing was built, run or measured here; every number is quoted from a commit, changelog, spec or test. Pull request descriptions were not read (no `gh`), and many late squash commits have empty bodies, so some measurements may exist only there. Statements marked **[inference]** are mine; the rest was read in code, diffs, commit messages or specs.

Dates are the repository's commit dates. Paths moved over time: `libs/chat` (April to 21 Nov), then `libs/angular/chat`, with shared parts in `libs/core`, `libs/content` and `libs/langgraph`.

---

## 1. How it works today

### Data flow

```
wire events (LangGraph / AG-UI)
  -> message reducer: one mutable draft per event batch, Map index by id
  -> immutable, frozen snapshot (finished rows keep identity)
  -> "history certificate": is everything but the tail provably the same?
  -> transcript component: finished rows | live response row (separate containers)
  -> row -> content classifier -> Markdown document (generation, phase, content)
  -> incremental parser (push suffix / finish) -> structurally shared AST -> view per node
  -> scroll follower (pinned? user intent? transcript in use?)
```

### Key files

| Concern | File | Notes |
| --- | --- | --- |
| Certifying unchanged history | `libs/core/src/contracts/message-history.ts` | WeakMap tokens shared by arrays with an identical prefix. **Only the LangGraph session issues them** (`ownership.ts`, `shared-transcript.ts`); AG-UI and app-supplied agents always take the full path. `ɵsameMessageHistory`, `ɵonlyTailChanged`, `ɵcontinuesReasoning`. No certificate means full comparison, so it is an optimisation and never a correctness assumption |
| Session and publication | `libs/langgraph/src/runtime/create-session.ts` (throttle at about 367 and 995-997), `session-hooks.ts:270-295` | Throttle is opt-in and **off by default**. When on: leading plus trailing, urgent updates bypass, and only the notification is delayed, never the snapshot |
| Shared tail rows | `libs/langgraph/src/runtime/shared-transcript.ts` | A transcript version is `(immutable prefix, length, last message)`. Versions point straight to the base, never to a chain of versions. The full public array is materialised only when read, but the **default** transcript reads it on every publication (`agent.messages()`, `chat-transcript.component.ts`), so only measured history avoids that O(n) copy of references |
| Incremental reduce | `message-reducer.ts`, `stream-projection.ts`, `ownership.ts`, `reasoning-timing.ts` (same directory) | `createMessageBatch` (#1719), certified prefixes for reasoning and publication (#1827) |
| Markdown documents | `libs/content/src/document/create-owner.ts`, `libs/content/src/markdown/{create-markdown,projection}.ts` | One lifecycle for JSON and Markdown owners: `noop / append / replace / violation`. If a parser throws half way, only the last accepted snapshot survives |
| Angular Markdown view | `libs/angular/chat/src/lib/streaming/streaming-markdown.component.ts` | One atomic input `{generation, phase, content}`. A contract violation throws in development and rebuilds in production |
| Transcript rows | `libs/angular/chat/src/lib/compositions/chat/chat-transcript.component.ts` | Owns embedded views itself, with a tail-only fast path; the live answer sits in its own `responseContainer` |
| Scroll | `.../chat/chat.component.ts` | Pin tolerance 150 px (:187); wheel intent (:1262-1314); why scrolling is instant (:1316-1321); re-pin rules (:1326-1348); resize follow (:1350-1380); `onScroll` (about :1441); `followIfPinned` (about :1510) |
| Windowing | `.../chat/measured-history.ts` | Opt-in, experimental, Angular only |
| React | `libs/react/src/chat/message-list.tsx` | `Row = memo(RowView)` (:916), pin threshold 32 px (:272), follow (:1014-1028), resize observer (:1246-1259). No windowing found |
| "In use" rule | `libs/react/src/chat/internal/transcript-use.ts`, `libs/angular/chat/src/lib/compositions/chat/transcript-use.ts` | Never move or unmount what holds focus or a selection |
| Tracing | `libs/angular/chat/src/lib/streaming/trace.ts` | Off by default; `localStorage THREADPLANE_CHAT_STREAM_TRACE='1'` |
| Design rules | `docs/design/chat-ui-guide.md` | Principles, tokens, motion, tool rows, approvals, gap list |

### Measured (windowed) history in detail

- The window is the viewport plus or minus one viewport. At or below 32 messages everything mounts. The first paint uses a 16-row tail sample.
- Unmeasured heights are estimated per role, scaled by character count and line height. Real heights are cached per width (three widths at most) and dropped when fonts finish loading.
- Sizes are a `Float64Array` with prefix sums; the visible range is a binary search.
- The reading position is an **anchor row plus a fractional offset**, not a pixel offset. A correction is applied only if the scroll position has not changed since measuring and the error exceeds 0.5 px, in at most three passes.
- The focused row or open editor stays mounted, through gaps in the window. Disclosure state is kept outside the row, keyed by the immutable message.
- The live answer is **outside** the window and always mounted.
- Rows expose their position and set size to assistive technology, with Home/End/Up/Down.

---

## 2. History

### Era A. First chat, and "append-only" (5 to 10 April)

| Commit | Date | What and why | Outcome and lesson |
| --- | --- | --- | --- |
| `d2a8bd631`, `e3ac24a58` #27 | 04-05/06 | First chat; whole-string Markdown rendered to innerHTML | Replaced twice |
| `31ecda260` #32 | 04-06 | Smooth scroll on each update, only within 150 px of the bottom | **Undone 1 May** (#172). The 150 px rule stayed; the animation was the jank |
| `003d8345d` #69 | 04-08 | Generative UI from a character-level partial JSON parser with stable node ids and structural sharing | Stuck. Stable ids plus sharing is the pattern everything else later converged on |
| `af82a4729` #104 | 04-10 | Crash (NG0600): the classifier wrote state while the template rendered; wrapped in `untracked` | Workaround. Rendering must not write state |
| `99c746352` #107 | 04-10 | "Eliminate streaming jank": a hand-written append-only DOM Markdown renderer (485 lines, 38 tests), throttle default 0 to 16 ms, optimistic user message | Renderer **deleted after 22 days** (#186); the throttle on *messages* dropped the day after that (#191); the 16 ms default stayed for state values until #1685 |

### Era B. The jank week (1 to 12 May)

The most instructive stretch: one visible symptom (flicker and jumping while streaming), several stacked causes, about one release per cause.

| Commit | Date | Cause found | Outcome and lesson |
| --- | --- | --- | --- |
| `b3239a836` #172 | 05-01 | Profile: **37 `scrollTo` calls in 2.87 s, 33 of them smooth**. Each token restarted an animation still in flight. Replaced by one direct `scrollTop` write | Stuck, and still explained in a comment today. Never animate following |
| `35e0712fe` #174 | 05-01 | Rows tracked by index; a transient empty array tore down the DOM. Tracked by id; empty arrays not published mid-stream | Right direction, but regressed at once |
| `b2bface0f` #175 | 05-02 | The optimistic user message had no id, so a random one was generated at each recompute: **the DOM was rebuilt per token**. Ids stamped once; projections cached; only the last assistant is "streaming" | Stuck. Identity must exist from the moment a row is created |
| `6dba86724` #177 | 05-02 | Lagging state snapshots replaced newer text; now always merged. Row actions suppressed while streaming. Verified by MutationObserver: **exactly 2 message additions, 0 removals** | Stuck. A count of mounts is a decisive test |
| `7094a0a0f` #180 | 05-02 | Typing indicator was not in the message column, so the answer jumped sideways; caret flashed on ~140 ms replies, so it now waits 300 ms | Stuck in spirit. Placeholder and content share one box; do not show progress for things that finish at once |
| `10fa1fa09` #186 | 05-02 | Root cause in the append-only renderer: `delta = content.slice(last.length)` silently froze when content **shrank**. Replaced by a full reparse coalesced to one per frame; a localStorage trace harness added | Reparse itself superseded two days later. Findings for an 800-word (5,092 character) answer: 982 token events, 2 state syncs, 9 classifier updates, **1 Markdown flush** |
| `ed2825d8b` #189, `2a1c56319` #191 | 05-02/03 | Throttle needed a bypass when the message *array* grew (a new row; same-length token updates were still paced at 16 ms), then was removed for messages because it "collapsed visible token streaming". Two views of one message made duplicate bubbles; joined by **text-prefix comparison** | The prefix heuristic caused the worst data bug of the project, found two months later (#751) |
| `9c976aff0` #193 | 05-04 | innerHTML replaced by an incremental parser whose tree is walked by a component per node type | Stuck; the architecture to this day. A stable mutable root hid changes, so an immutable structurally shared copy (`materialize`) was needed |
| `5db3b7b2e` #195, `11cdf33c1` #197 | 05-04 on | Tables and task lists, knowingly regressed by #193, restored next day; then a row dispatch fix | Rewrites lose features unless covered by a list |
| `c67ac6045` #290 | 05-12 | Text without a trailing newline was never flushed: one-line answers were an empty bubble | Test the open last line, not only complete blocks |

### Era C. Generative UI flashes and layout polish (May to June)

- **Skeleton episode, all on 05-11:** `59dded0a5` #246 put a skeleton in the bubble to hide streaming JSON; `dae4589d7` #247 and `93f56a291` #248 fixed it the same day; `8ceae6aa0` #254 removed it. The lasting answer was `ddf14a76b` #252: a fallback per component with a **one-way latch**, so once the real view mounts it never goes back.
- **Progressive renderer dead end:** `70882c0f5` #297 (05-13) shipped empty columns in 0.0.32/0.0.33; `62b57360f` #371 (05-16) called it a "silent regression" and routed back. Its leftover store was removed on 11-22 (`08ae3f772`): nothing rendered it.
- `d6cfe9d00` #250 (05-11): an explicit pinned/unpinned model; a scroll-to-end control when unpinned, with dots while streaming and an arrow at rest; one last scroll a frame **after** completion, because the actions row appears then; the "programmatic scroll" flag became a counter because writes overlap; composer capped at `min(40vh, 320px)`.
- `e33df11cf` #375 (05-16): the styles were stripped from production builds only. Not reproducible in development.
- `94f864430` #284 (05-12): reduced motion support. Its list named classes that **no component renders**; found by `4812a9527` #1274 on 10-07, five months later. A test now scans the sources.
- `85e086394` #461 (05-19): one loading sign at a time (caret or dots, not both).
- `9a76f2733` #471, `3347ec54b` #286, `0a784751b` #291 (May): decoration removed; hover swaps with zero layout shift.
- `3fd150fc6` #663 (06-12): Markdown children tracked by object identity, so DOM was **recreated on each delta**. The fix tracks them by **position** (`track $index`), not by id: each delta re-parses into new objects, and position is the stable identity inside an append-only document. `a8b0d9198` #723 (06-19) added a guard with a negative control. The same class of bug as #174/#175, one level down.
- `9320e5606` #680 (06-17): readiness gate; unit tests green while live was still broken, because the schema was dropped upstream.
- `a8ee48fae` #724 (06-23): consecutive reasoning becomes one line, "Thought for {total} · N steps". `971d645ad` #721: no actions on empty messages.

### Era D. Streaming Markdown correctness (24 June to 13 July)

| Commit | Date | Problem | Outcome and lesson |
| --- | --- | --- | --- |
| `b80c9feee` #734 | 06-24 | The open line stayed invisible until its newline; now drawn optimistically | Stuck |
| `b5962e73e` #739, `9b93953e6` #744 | 06-27 on | Table header, then body rows, flashed as raw pipes | Correct but partial: the symptom persisted |
| `50c38138e` #743 | 06-30 | `finish()` ran whenever `streaming` flapped false. Fixed with a **600 ms quiet timer** | **Replaced after 12 days**. Silence is not completion |
| `9ec0cd852` #751 | 07-06 | The real cause: the text-prefix merge dropped any delta that happened to be a prefix of the message. In a message starting with `\|`, each lone `\|` was lost: **48 pipes on the wire, 35 accumulated**, 13 dropped chunks, replay byte-identical (466 characters) | Stuck. "Reconcile by identity and event kind, never by comparing text to text." Unit and replay tests were blind because fixtures delivered whole text |
| `d6f1726ce` | 07-06 | Table rows inside wrapper elements; native rows and cells used | Stuck |
| `b7baa45f7` #803 | 07-12 | Explicit delivery lifecycle: `generation`, `phase`, `outcome` (50 files, +6,273/-798) | Stuck. Its spec bans global loading state, message position, timers and wall clock from the renderer |
| `f30e4a495` #804, `03a8c787f` #768, `0c66d1cfe` #806 | July | Snapshot versions; adapter conformance tests | Stuck |

Also `5f9d8f224` #726: maths rendering loads on demand.

### Era E. Replay, a neutral core, React (August to early November)

- `11b7417e8` #946 (09-01): tests split code fences at chunk size 3.
- `0af696704` #1077 (09-08): the "content got shorter" reset rule was still insufficient; a same-id replacement can be **longer**. Rule became "not an extension of the previous text, so start over".
- `1b0cc5ede` #1078 (09-08): tool arguments were reparsed from the start on each update; seeking a recording was quadratic. The test counts **parsed characters equal to input length**, with duplicated updates.
- `fe2726b43` #1182, `226c5f2a4` #1183 (09-28): parsing owned by a framework-neutral library. `11ae9b11f` (09-30): React list; `198d98829` #1208 and `97a06e69a` #1209 a day later: follow height growth in unchanged rows (images, disclosures) and viewport resize while pinned. Text changes are not the only thing that changes height.
- `2335ba49e` #1203, `458e01995` #1215: development hook reporting which state each event wrote, and a render report coalesced to 50 ms.
- `2ab720051` #1351 (10-23): an idle typing indicator still took space.
- `a11b2225f` (10-31, 0.3.4): **scrolling up during streaming was erased by auto-follow.** Intent is now read from the wheel event itself, since the compositor may move before or after it; +634 lines with 17 added test cases (unit and browser).
- `db88560ba` #1435 (11-02): an arriving reply never moves a reader who scrolled up; the owner's own send, a new thread or a regenerate re-pins; Return while running keeps the draft; "Response stopped" is said in the transcript; the transcript is a named keyboard region.

### Era F. Long threads by counting work; tool rows; bundle size (November)

- `6643790a1` #1431 (11-01): indexed exact ids in place of repeated searches (triangular work). `1c22d08bc` #1437 (11-04): no redundant empty publications.
- `f34eca5f5` (11-05, 0.3.6): list and agent captured once per template. **15,007 message reads to 7** for a tail update in a 10,000-message transcript. The changelog calls it work-count evidence and disclaims latency, CPU or FPS.
- `cb9b45c19` #1480 (11-08): skip unchanged Markdown rows, then **same day** `7e0787edb` #1488: rows embedded in a parent template share the parent's reactive consumer, so per-row state enrolled **every row**. Per-row effects writing a plain object instead. The optimisation had made invalidation wider.
- `c4ac698a8` #1569 (11-12): the 10,000-row test took over 2 minutes in jsdom; bound to 2,000 rows with a limit of 100 reads (7 actual). A count that does not depend on size proves the same thing cheaply.
- `f9d35fdfc` #1478 (11-07): matched benchmark against assistant-ui, CopilotKit and shadcn (`tools/tool-rendering-benchmark`).
- Mobile keyboard and visual viewport: `b8023da76` #1460, `10972ab0a` #1465, `07d9b8905` #1468.
- Tool rows: collapsible `396f2b6dc` #1493; labels, progress and inline approvals `b21349fe3` #1515; inline approvals by default `93e675d69` #1540; one-line record after answering `b1e3ecdb0` #1536; hidden actions row 52 to 28 px but **still reserved** so hover moves nothing `3c31e31af` #1580; copy button only once a fence closes `e45233d4a` #1601; "Details" source removed `cbb1debbd` #1626. `344abcb89` #1538 was reverted and reapplied on its own branch (11-11).
- `a53c64194` #1506: six durations reduced to 150 and 250 ms; a style-contract test forbids literals.
- `8aa120ade` #1567 (11-12): restored **49 files** silently undone by a stacked squash landing.
- `655833e13` #1685 (11-21): the adapter was replaced by a neutral session; the old bridge (2,525 lines) and its spec (4,619 lines) were deleted. **[inference]** The November reducer optimisations lived there, and the December commits below redo equivalent work in the new runtime. Performance tests bound to an implementation went with it.
- `fac0830f2` #1690 (11-22): an initial-load gate, prompted by **872 kB to 2.03 MB** growth unnoticed. Then 1,526.5 to 1,071 kB (`08ae3f772` #1692), 998 kB (`e914b9220` #1696), 451 kB with an on-demand backend (`d9d541f19` #1694), and zod out of the first load (`0b8a2dccf` #1707, about 450 kB). Before the gate, budgets were simply raised when a deploy failed (`f6a9866e2` #776, `64f73c559` #821, `85efbd203` #1679).

### Era G. Row isolation, windowing, use-aware scrolling (December)

| Commit | Date | Change | Evidence and lesson |
| --- | --- | --- | --- |
| `37f7843d7` #1719 | 12-12 | One mutable draft per multi-message **snapshot frame** (LangGraph `values`), frozen at its end. A single text delta deliberately bypasses the index (`size > 1` in `createMessageBatch`) | `CHANGELOG.md:333`: "with 10,000 history messages and 200 text deltas, median completion fell from **5,124 ms to 98 ms**". The entry cites #1719, #1728, #1732 and #1735 together, but the sentence is about the session's batching, so I read it as mostly a data-layer gain **[inference]**. It is time to *completion*, not cost per token: the batch removes quadratic work (for each resent row, a linear search by id, and a copy of the whole array if the row changed) when a frame resends the whole transcript. It is not Markdown |
| `0303d7b9f` #1728 | 12-12 | The transcript owns its rows; the live answer in a separate container | Test: only the live row is checked |
| `8c1de6804` #1732 | 12-13 | History certificate | **0 history reads per delta**, with a full path when uncertified |
| `11110a8f5` #1735 | 12-13 | Row controls read run state directly, not through the row template | One global flag had invalidated every row |
| `b750a0436` #1766 | 12-15 | Experimental measured history and `scrollToMessage` | Fixed same day `f44df101b` #1785 (WebKit "ResizeObserver loop": extend the window in the next frame) and next day `5da85f71b` #1790 (late growth of the answer followed only while pinned) |
| #1808, #1811, #1817, `36c528828` #1827 | 12-18 to 12-19 | Certified prefixes through reasoning and publication | Test spies array methods and asserts **no scan of any array of 256 or more items** during a delta |
| `f5727c7f4` #1851, `2b3120d7f` #1907, `090201ff8` #1928 | 12-21 to 12-24 | React's spec renderer lazy (**-23%** initial JS); duplicate styles trimmed | Budget so tight that CSS selectors are grouped to fit |
| `b84750f17` #1930 | 12-24 | Faster large JSON answers | Known limit: each update still reads the full answer |
| `8f0375e2e` #1925, `6999854f1` #1940, `b41320652` #1943 | December | Crashes on CRLF and Unicode fences | Untrusted text finds parser edge cases; long runs of spaces froze the page (fixed in #1966) |
| `1347fa5d4` #1955 | 12-25 | React's scroll button occupied a row; showing it resized the transcript by **44 px** under the pointer. Now floats | Controls that come and go must not take part in layout |
| `f210dda96` #1966 | 12-26 | Never scroll away from a control in use or selected text; a reasoning-only row keeps its identity when the answer arrives under another id | |
| `09bfe6bc9` #2009 | 12-29 | Immutable shared rows read directly by windowed chat (+2,538/-468) | Public arrays stay plain and frozen, built only when read |
| `d1ddece25` #2050 | 12-31 | Pending animation frames released on teardown | |

### What was undone, at a glance

| Idea | Lived | Replaced by |
| --- | --- | --- |
| Smooth scroll per update | 25 days | One instant write |
| Hand-written append-only renderer | 22 days | Reparse per frame, then incremental parser |
| Default 16 ms throttle on messages | 23 days | None for messages; the 16 ms default for state values lived until #1685 (11-21), then opt-in for everything |
| Reparse per frame | 2 days | Incremental parser |
| Skeleton over the whole bubble | hours | Per-component fallback with latch |
| Text-prefix merging | about 2 months | Event kind and identity |
| 600 ms quiet timer | 12 days | Explicit phase |
| Second progressive renderer | 3 days | One renderer |
| Per-row signals in shared templates | hours | Per-row owners |

---

## 3. Performance techniques in use

| Technique | Problem it solved | Stated effect |
| --- | --- | --- |
| Instant following | Overlapping animations | 37 calls to 1 write |
| Stable identity at every level (message, block, inline node) | DOM rebuilt per token | 2 additions, 0 removals per turn |
| Append-only push into an incremental parser | Quadratic parsing | Characters parsed equals input length (tool arguments) |
| Structurally shared immutable tree | Unchanged blocks redrawn | No timing found |
| Batch draft for a whole-transcript frame, freeze at the end | A linear search per resent message, plus an array copy per changed one (quadratic) | Part of 5,124 to 98 ms (run completion, not per token) |
| Certified unchanged history (LangGraph sessions only) | O(n) comparison per token | 0 reads of history message fields; the default view still copies the array of references |
| Live answer in its own container | Finished rows re-checked | Only the live row checked |
| Row controls read run state themselves | One flag invalidated all rows | None stated |
| Capture once per template | Repeated reads | 15,007 to 7 |
| Prefix-plus-tail versions | New array per token | No large array scans |
| Measured windowing | Mount cost of long history | None stated in the repository text I read |
| Worker suspension off screen (Answer UI) | Memory and workers of off-screen interactive blocks | 21 workers to 2 for 20 answers; 361 to 245 MiB in React |
| On-demand features and a size gate | Slow first load | 1,556 kB to 451 kB (backend on demand) |
| Optional throttle on notification only | Fast producers | None stated |

---

## 4. UI and UX behaviours and rules

**Scrolling**
1. Follow only while pinned. Following is instant, never animated.
2. Any upward intent unpins at once, even while tokens arrive.
3. The owner's own send, a new thread and regenerate pin again; an arriving reply does not.
4. While pinned, follow all growth: text, images, disclosures, viewport changes, approval cards.
5. One more scroll in the frame after completion, since actions appear then.
6. Never move the transcript away from selected text or a control in use.
7. The scroll-to-end control floats, and says whether the answer is still running.

**Stability**
8. Reserve space for what appears on hover (28 px actions row). Nothing shifts on hover.
9. Placeholder and content share the same column and box.
10. One sign of activity at a time; wait about 300 ms before showing one.
11. Once real content has replaced a fallback, never go back.
12. Copy on a code block only when the fence has closed; no actions on a running or empty message.

**Tool work** (`docs/design/chat-ui-guide.md`)
13. Running work is one line in the call's own words with elapsed time and Stop; finished work collapses to "Used 3 tools".
14. A failure gets one panel in one fixed place, whether the group is open or closed, with Retry after the explanation.
15. Approvals are inline and become a one-line record.
16. "Never claim what has not happened."

**Motion**: opacity and transform only; 150 and 250 ms; one moving element per view; reduced motion shows a static, fully visible state.

**Accessibility**: polite live region for progress, alerts for failures only; focus moves predictably to the composer; state is always named in words.

---

## 5. How it is tested and measured

- **Work counts, not times.** `chat-shared-template-reads.spec.ts` (reads), `chat-render-work.spec.ts` (1,000-message history, 0 classifier updates, logs `chat-render-work-counts-v1`), `streaming-history.spec.ts` (array-method spies), `partial-args-bridge.performance.spec.ts` (characters parsed), projection counters for visits, nodes and arrays.
- **Identity checks**: MutationObserver counts and element identity across deltas, with a negative control (#723).
- **Chunk-boundary tests**: character by character and chunk size 3; the parser contract is that any partition yields the same tree.
- **Browser tests**: `examples/chat/angular/e2e/scroll-interruption.spec.ts`; `examples/chat/angular/measured-history/` on Chromium, Firefox and WebKit, whose README says it is a correctness suite and that timing belongs in the benchmark harness. CI lane `history` at `ci.yml:914-986`.
- **Benchmark**: `tools/tool-rendering-benchmark`, matched comparison against three other libraries, outside ordinary CI as far as I found.
- **Size gate**: `scripts/footprint/budgets.json`: Angular 471,712 bytes, React 384,872.
- **Field diagnosis**: replaying captured wire events (#751), the stream trace flag, and the development hook for state written per event.
- **Transcript profiler**: `libs/answer-ui/e2e/transcript.ts` reports main-thread and script milliseconds per stream event, long tasks, layout time, heap and process memory for the stock chats. **Conversation benchmark**: `libs/answer-ui/BENCHMARK.md`. See "Missed by the first pass".
- **Production telemetry**: opt-in `@threadplane/telemetry` events, including stream duration. **Not found** in it: frame rate, hitching, time to first drawn token or scroll jumps.

---

## 6. Lessons, platform-neutral

1. **Count the work before changing it.** The best fixes started with a count (37 scroll calls, 48 against 35 pipes, 15,007 reads); the discarded ones started from a theory (#107, #246, #743).
2. **Expect stacked causes.** Streaming jank took about seven fixes in two days because each revealed the next. Verify the symptom, not only the cause just fixed.
3. **Identity is the foundation.** Unstable ids broke rendering at three levels: messages (#174, #175), Markdown nodes (#663), reasoning to answer (#1966). Give a row its permanent identity on creation, optimistic rows included. The right key differs by level: message id for rows, position for Markdown children re-parsed on each delta. Never the object reference, never a value generated at read time.
4. **Merge by event kind and identity, never by comparing text.** A text heuristic lost characters silently and looked like a rendering bug for two months (#191 to #751).
5. **Completion is a fact, not an inference.** Carry generation, phase and outcome; do not derive it from silence, a global busy flag or position (#743 to #803).
6. **"Longer" does not mean "extends".** Check the prefix; otherwise start the document over (#186, #1077).
7. **Make the cost of a token independent of thread length.** Split finished history from the live tail in the data model, and carry a cheap proof that history is unchanged, with a full path if the proof is absent (#1728, #1732, #2009). Threadplane reaches this fully only for LangGraph with measured history; elsewhere it is much cheaper, not constant.
8. **Profile above the renderer.** The largest stated gain, 5,124 to 98 ms, is run completion time and is credited to batching whole-transcript snapshots in the session, with row isolation beside it, not to Markdown (#1719 and its companions). Look for work done when the turn *ends*, not only while it streams.
9. **Isolate at the framework's real unit of invalidation.** Fine-grained state inside a shared scope widened redraw (#1480 to #1488). Assert which rows were re-evaluated.
10. **Do not pass run-wide flags through rows.** Let the one control that needs the flag read it (#1735).
11. **Do not throttle as a first remedy.** It hid tokens and needed exceptions (#107, #189, #191). Make updates cheap, coalesce to a frame, never delay the first one or the truth itself.
12. **Never animate following.** (#172)
13. **Treat scroll intent as input, not geometry.** Position alone cannot tell a reader's movement from the program's own (`a11b2225f`).
14. **Height changes without text changes.** Observe content size and viewport, only while pinned (#1208, #1209, #1790).
15. **Anchor to a row and offset, not to pixels**, and drop a correction if the reader has moved since. Keep the live answer and the focused row outside the window (#1766).
16. **Do windowing last.** It arrived after identity, batching and isolation, needed fixes the same and next day, and is still experimental.
17. **Anything that appears later needs its space reserved or must float** (#180, #1351, #1580, #1955).
18. **One renderer per kind of content.** Parallel paths produced duplicates and empty output (#191, #297 to #371).
19. **Test with hostile chunking and real recordings.** Whole-text fixtures hid #751; green unit tests hid #680.
20. **Guard with counts at modest size**; 2,000 rows proved what 10,000 did, without 2 minutes of test time (#1569).
21. **Write performance guards against public behaviour**, so that they survive a rewrite (#1685 **[inference]**).
22. **Set budgets before growth.** Raising a limit on failure hid a doubling of the bundle (#776, #821, #1679, then #1690).
23. **Lists of exceptions rot.** Check them against the source (#284 to #1274).
24. **Test the shipping build** (#375), and check main after stacked merges (#1567).

---

## 7. Open problems and weak spots

- Measured history is opt-in, experimental and Angular only; I found no windowing in React.
- Pin tolerance differs: 150 px in Angular, 32 px in React. I found no recorded reason.
- With the throttle off, each delta publishes. Coalescing then depends on the framework scheduler.
- React's list still does several O(n) passes per render (stale retries, tool rows shown elsewhere, user ids) **[inference from code]**; the rows are memoised, the parent is not free.
- Large JSON answers are still read in full on each update (stated in #1930's notes).
- Production telemetry is coarse (stream duration, error class) and opt-in, with no frame or hitch metric. Claims about chat itself are work counts, one completion median and bundle sizes; measured timings exist only for Answer UI, on one desktop and advisory.
- Initial-load budgets have little slack, which leads to micro-trimming.
- Angular's Markdown component keeps its own lifecycle code beside the shared owner in `libs/content`, so the same rules live twice **[inference]**. It also advances the parser inside a `computed`, a relative of the "rendering must not write state" problem from #104 **[inference]**.
- Screen reader comprehension testing is recorded as untested in the design guide; physical iOS keyboard behaviour is not covered by automation that I found.
- Limits of this sweep: PR descriptions unread; website and docs commits skipped; intermediate commits inside squashes are visible only where the body kept them.

---

## Verification

A second reader tried to refute the twelve claims a plan would rest on, by reading the diffs and current code. Nothing was run. Wrong statements above were corrected in place.

| # | Claim | Result | Evidence |
| --- | --- | --- | --- |
| 1 | Following must be instant; smooth scrolling per token was the jank | **Confirmed** | `b3239a836` #172 body: 37 calls in 2.87 s, 33 smooth, then 0 calls and 1 write. The diff replaces `scrollTo({behavior})` in a frame callback with `el.scrollTop = el.scrollHeight`. No `behavior: 'smooth'` remains in the chat code. The measurement covers one repeated prompt. Detail: `520c27dc7` #34 had already made *new-message* scrolls instant on 6 April; the smooth path was the per-token one |
| 2 | Unstable identity rebuilt DOM at several levels; every level needs a permanent id | **Corrected** | True for rows (`35e0712fe`, `b2bface0f`, `6dba86724`). The Markdown fix (`3fd150fc6` #663) went the other way: from object identity to `track $index`. `markdown-children.component.ts` still tracks by index and documents why; only interactive blocks have a key, and table rows use `row.id` |
| 3 | Merging by text prefix lost characters for two months | **Confirmed** | Heuristic in `2a1c56319` (05-03), fixed in `9ec0cd852` (07-06): 48 pipes on the wire, 35 accumulated, corruption reproduced byte for byte by replay. An existing fixture had even modelled deltas as cumulative text and had to be corrected. Snapshots still use prefix reconciliation, correctly: only declared *deltas* append unconditionally |
| 4 | Completion must be explicit | **Confirmed** | `50c38138e` (600 ms) replaced by `b7baa45f7`. The design spec: "no timer, debounce, or quiet-period inference", and the renderer "never reads agent-global loading state, message position, timers, or wall-clock time". Outcomes: success, error, aborted, interrupted, paused |
| 5 | The 5,124 to 98 ms gain is a *streaming* speed-up from batching each event | **Corrected** | The figure is exact (`CHANGELOG.md:333`) but is median **completion**. `37f7843d7` batches one frame carrying many messages; its comment says "Single deltas avoid building a transcript-sized index". The removed cost was quadratic: each resent row did a linear `findIndex`, and copied the whole array if it had changed. It is evidence about reconciling a full snapshot, not about cost per token or smoothness. No benchmark script for the figure was found |
| 6 | Cost per token is independent of thread length | **Corrected** | Holds for LangGraph sessions with measured history. Certificates are created only in `libs/langgraph/src/runtime`; AG-UI has none and takes full reconciliation. The default Angular transcript calls `agent.messages()`, which copies all references for each publication (`asArray` / `copyRows`). The "0 reads" test counts reads of message `id`, so it does not see that copy. React's list also runs several O(n) memo passes when `rows` changes |
| 7 | Fine-grained state in a shared scope can widen invalidation | **Confirmed** | `7e0787edb` #1488: "Embedded row views share their ancestor's reactive consumer". Fix: a per-row effect writes a plain object and marks the view only if a value changed; host bindings are read untracked |
| 8 | Guards are deterministic work counts at modest size | **Confirmed** | `f34eca5f5` (15,007 to 7, and it disclaims latency, CPU and FPS); `c4ac698a8` (limit 100, 7 actual, 2,000 rows). Timings do exist, but `BENCHMARK.md` says they do not gate CI |
| 9 | Windowing came last, is opt-in, experimental, Angular only | **Confirmed** | Still exported as `ɵprovideMeasuredHistory`, and the fixture README calls it a local experiment that may change. #1785 and #1790 followed within a day. Its live answer and focused row stay mounted. No windowing in React |
| 10 | Position alone cannot express reader intent | **Confirmed** | `a11b2225f` (+634 lines, 17 test cases), `db88560ba`, `f210dda96`. In current code an unsettled wheel event *defers* following (`followDeferred`) until the event is known not to be cancelled |
| 11 | Late content needs reserved space or must float | **Confirmed** | `1347fa5d4` (44 px plus the row gap), `3c31e31af` (28 px reserved), `7094a0a0f`. #1351 is the opposite case: an *idle* indicator should take no space at all, so reserve only for what is likely to appear |
| 12 | There is no production telemetry precedent, nor frame-related metrics | **Corrected** | Both exist in part: `libs/telemetry`, and the Answer UI profiler and benchmark. Details below. Frame rate, hitch rate and scroll jumps are still not measured anywhere found |

Also corrected: the default throttle was not removed on 3 May. Only `messages$` lost it (`2a1c56319`); `agent.fn.ts` just before `655833e13` still defaults to 16 ms for `values$`. The bypass in #189 was for the array growing in length, not for growing text.

## Missed by the first pass

### 1. A telemetry design that is worth copying in shape (`libs/telemetry`, since 13 May)

- **Events**: `tplane:runtime_instance_created`, `runtime_request_created`, `stream_started`, `stream_ended`, `stream_errored`, `browser_provided`, `browser_chat_init` (`src/shared/events.ts`). `stream_ended` carries `durationMs`; errors are reduced to a class name, never the message.
- **Where they are raised**: the session, not the view (`create-session.ts`, `report(...)` at about 1021 and 1833-1837), to a host-supplied sink. The sink may fail or be slow without affecting the run (`safely` in `session-hooks.ts`). A stopped or replaced run reports no ending, so a missing end is not an error.
- **Bounds**: seven known names; nine allowed properties; labels at most 128 characters; durations 0 to 86,400,000 ms; unknown properties dropped, invalid ones reject the event. No conversation content.
- **Sampling**: `sampleRate` with a `sample_weight` of 1/rate on each event, so totals can be reconstructed.
- **Consent**: the browser service sends nothing until `enabled: true`; `DO_NOT_TRACK`, CI and a programmatic switch disable the Node client; `browser-silence.spec.ts` guards the silence. Separately, development builds use an **automatic** collector (milestones, a coarse duration bucket, a random browser id in localStorage; at most 50 pending events, 20 per request) with its own opt-out. That part is a growth tool and not a model for a personal app.
- **Gap**: nothing between start and end: no time to first token, first draw, stalls, frames or scrolling.

### 2. Milestones kept beside the snapshot (`36a1d0660` #1651, `bdabf422b` #1642, `e6d8ca546` #1628, 17 to 19 Nov)

- `session.lifecycle` (`libs/langgraph/src/runtime/lifecycle.ts`) holds first stream event, latest failure and kind, first interrupt, latest resume, thread created, first history read, and first tool start and finish. It is a separate observable: "kept apart from the snapshot, so they cause no transcript render".
- React Chat has the same shape for `componentReady`, `firstMessageSent`, `messageCount` and `inputSubmittedAt`, in a small store so Chat does not render when one changes. Angular's chat records `inputSubmittedAt` too.
- `createRenderLifecycle()` records first mount, mount count, latest mount, state change and action for generated UI.
- **Lesson**: measurements must not be stored in the observed state they measure. Subtracting `inputSubmittedAt` from `streamStartedAt` gives submit-to-first-event **[inference; I found no code that does it]**. Values are first-ever per session, so per-turn figures need their own records.

### 3. Answer UI: the only real timing work in the repository (26 to 31 December)

Interactive blocks inside chat answers, on by default from `f2a0064d9` #1967.

**Profiler** (`libs/answer-ui/e2e/transcript.ts`, target `answer-ui:profile-transcript`). It drives the *built* React and Angular chat examples in Chromium with recorded model answers, replayed 12 characters every 60 ms, with 1, 5 and 20 earlier answers, and has a `--control` run without blocks. For the streaming turn it reports: wall time, event count, `taskMsPerEvent`, `scriptMsPerEvent`, layout time, DOM mutation batches, long-task count and total (`PerformanceObserver` `longtask`, line 145), and worker messages. It then measures settled heap and process memory after forced collection, what still runs during a **10-second idle window**, and reload time to composer, first block and all blocks. `--first-frame` measures from the opening fence to the first usable frame. It is a manual tool; I found it in no CI workflow, and found no published table of its per-event results.

**Conversation benchmark** (`BENCHMARK.md`, `9b8ae38bf` #2004, `d1ddece25` #2050). Fresh browser per trial, rotated policy order, 1, 5 and 20 answers.

- Paint is approximated as the second animation frame after the expected DOM change; the document says it cannot observe physical presentation.
- Review targets: p95 input to paint under 100 ms, p95 restore under 250 ms, investigate rises over 10% in median startup or peak memory. Timings only warn; **resource counts fail CI** (`e2e-conversation`: workers, intervals and pending frames must be zero after teardown).
- One advisory run, M1 Max, 31 December, 20 answers: input p95 17.3 ms Angular and 17.1 ms React; restore p95 91.0 and 87.6 ms; cold first control 370.1 and 652.7 ms.

**Off-screen work**: each block has its own worker, released after about 400 ms off screen, state kept. For 20 answers "always" kept 21 workers and "managed" 2; memory 361 against 245 MiB in React, 492 against 359 to 377 MiB in Angular (`docs/superpowers/specs/2026-12-22-generative-ui-design.md:485`). Known weakness: on reopening a thread every block still starts a worker briefly (20 at once).

**Field hook**: an `onEvent` callback gives `start`, `first-frame`, `ready`, `suspended`, `restoring`, `error` with a bounded code, and `disposed`, each with `elapsedMs`. The reference recommends it for a first-frame histogram grouped by release and policy, and says to exclude ids, URLs, labels, values and raw errors (`REFERENCE.md`, about 237-265).

**Lessons for a native app**: profile the shipped build with a recorded, paced stream at several history lengths and with a control; normalise by event; measure the idle period after a turn, where leaked animation shows; gate on counts and only warn on timings; stop animation and timers off screen and at teardown.

### 4. Per-frame cost at the end of a turn

`streaming-history.spec.ts` (from #2009) runs the final whole-transcript frame against 256 and 10,000 saved rows and requires each history row to be read **exactly once**, no array copies, and no further history reads when the run finishes. With #1719 this makes the end of a turn a second place where long threads were slow. Prototypes that avoid resending history altogether (`5fe0f32fb`, `ece41fe5e` "checkpoint-bound incremental terminal frames") exist on branches such as `blove/incremental-transport`; `ece41fe5e` is **not on main**.

### 5. Smaller performance commits not in the timeline

- `12c669dc3` #1453 (11-06): messages without tool calls no longer prepare tool-call groups.
- `d38a564cf` #1475 (11-07): configuration shared by all rows is read once per template, with read-count tests at 20 and 1,000 rows.
- `826b91c32` #1880 and `3b1e8ddc9` #1890 (12-22): generated-UI renderer, catalogs and debug inspectors load on first use.
