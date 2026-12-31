# Threadplane: design docs, specs and plans about chat UI and rendering

Repository: `/Users/blove/repos/angular-agent-framework`, read at `ae616351a` (2026-12-31, "chore(release): 0.5.0-rc.9", #2052). All paths below are relative to it. Read-only research: nothing was built, run or tested, so every number is quoted from a commit message, PR body, changelog or spec, not re-measured.

How to read the claims: **[code]** was read in current source; **[doc]** is stated by a spec, guide or PR; **[inferred]** is my conclusion.

Coverage: there are 319 entries in `docs/superpowers/specs` and 360 in `docs/superpowers/plans`; I read the ones about chat UI, streaming, markdown, scroll, tools, reasoning, errors and motion. The stream-interruption spec (2026-09-17), the generative UI spec (2026-12-22) and the answer-UI plan (2026-12-30) were read only in part.

Paths: `CHAT` = `libs/angular/chat/src/lib/compositions/chat`.

---

## 1. How it works today

### 1.1 Which document is authoritative

| Document | Role | State |
| --- | --- | --- |
| `docs/design/chat-ui-guide.md` (361 lines; #1502, 2026-11-09, amended by about 12 PRs) | Principles, tokens, patterns, accessibility, gap list; also the spec for the React chat. Marks sections "Today" or "Target" | Principles and patterns current; **token values and the shimmer are stale** (1.4) |
| `docs/superpowers/specs/*` | One design per feature, with non-goals and rejected alternatives | Historical; many superseded (section 2.4) |
| PR bodies | The only written rationale for the Nov-Dec performance series and measured history | No spec or plan found |
| `AGENTS.md` | Working rules (verify smallest surface first, no claim without fresh evidence) | No performance rules |
| `docs/limitations.md` item 1 | Angular has no concurrent-mode batching; workaround `throttle: 50` | Current |

I found no document of performance rules or budgets for the chat as a whole. The one exception is a feature inside it: `libs/answer-ui/ROADMAP.md:107` and `libs/answer-ui/BENCHMARK.md` propose latency targets for interactive blocks (see "Missed by the first pass", item 1).

### 1.2 Data flow [code]

1. **Session** (`libs/langgraph/src/runtime/create-session.ts`) turns wire events into immutable messages. Deltas append; snapshots reconcile. Each message carries a delivery `{generation, phase, outcome}`. Notification throttle is **off by default** (about lines 995-999 and 4851-4890); it used to be 16 ms (#107). With a throttle set, the last change is always delivered and the run-ending change is immediate.
2. **`<chat>`** (`CHAT/chat.component.ts`, 2148 lines) owns pin state, following, announcements, classifiers, loading cues.
3. **Transcript** (`CHAT/chat-transcript.component.ts`, 428 lines) creates embedded views by hand, keyed by id. The active response is in its **own container**. `#reconcile` (line 343) has a `tailOnly` path (354) certified by `ɵsameMessageHistory`; then the loop starts at the last message (385) instead of 0.
4. **Classifier** (`libs/angular/chat/src/lib/streaming/content-classifier.ts`), one per message: `pending | markdown | json-render | a2ui`. Undecided prefixes stay pending while streaming, append-only content reuses the parser, replacement resets it, and an unchanged content+phase returns at once.
5. **Markdown** (`libs/angular/chat/src/lib/streaming/streaming-markdown.component.ts:192`, `#process`): input is one atomic `{generation, phase, content}`. New generation: new parser. Same generation: push only the suffix. `complete`: `finish()` once, synchronously. Anything else is a named contract violation (type at lines 63-67, decided at 92-104: `complete-to-streaming`, `post-completion-content-mutation`, `content-shrink`, `content-divergence`), which throws or rebuilds by policy.
6. **AST to views**: `materialize()` shares unchanged nodes structurally. `markdown-children.component.ts:35` tracks children by index (position is stable for append-only documents), except interactive blocks, which are tracked by a key of their own.

### 1.3 Other key pieces [code]

- **Following**: `isPinned` at `chat.component.ts:187` (150 px tolerance); wheel intent 1270-1309; follow effect about 1316-1348; ResizeObservers 1365 and 1371; `onScroll` 1441; `#syncPin` 1461; public `scrollToBottom` 1499; `#followIfPinned` 1510.
- **`CHAT/transcript-use.ts`**: knows whether the reader is pressing, has focused or has selected something in the transcript.
- **`CHAT/measured-history.ts`** (704 lines): opt-in windowed history. All rows mounted at 32 or fewer, else the last 16 first (line 329); the viewport plus one viewport each side (`historyRange`, lines 56-60).
- **Reasoning**: `primitives/chat-reasoning/chat-reasoning.component.ts:92`: `expanded = override ?? ((isStreaming && steps < 2) || defaultExpanded)`.
- **Tool activity**: `chat-tool-activity.component.ts` (507 lines) and `activity-summary.ts`.
- **Tokens**: `libs/angular/chat/shared/src/chat-tokens.ts`, `--tplane-chat-*` in `@layer tplane-chat`.
- **Trace**: `streaming/trace.ts`, enabled by `window.__threadplaneChatTrace` or `localStorage.THREADPLANE_CHAT_STREAM_TRACE='1'`; its only remaining production caller in the Angular chat is the classifier.

### 1.4 Where the guide has drifted from code

| Topic | Guide says | `chat-tokens.ts` / components have |
| --- | --- | --- |
| Radii | sm 4, card 8, menu 12, sheet 16, bubble 15, input 20 | sm 6, card 12, menu 12, sheet/bubble/input 16 |
| Font | System fonts, no web fonts | "Hanken Grotesk", "JetBrains Mono" |
| Primary | Neutral ink | Navy `#15253e` light, amber `#ffaf00` dark |
| A2UI primary (gap list, line 356) | `#2f6fed` light, `#8ab4ff` dark | The same navy and amber as the chat |
| Progress motion | Text shimmer (lines 255-268) | A 14 px breathing dot, `tplane-chat-breathe 1.6s` (`chat-disclosure.styles.ts:68`). Shimmer remains only in the generative UI skeleton (`chat-genui-skeleton.component.ts:41`) |

Causes: `68ad1b692` (2026-12-29, #1995) for radii, font and primary, and `0f23f06a4` (2026-12-25, #1960) for the shimmer. Neither touched the guide at all; its last change is `8014d4593` (2026-12-19, #1820).

---

## 2. History

### 2.1 Foundations and the first rewrites (April to May)

| Date | Commit / PR | What happened | Lesson |
| --- | --- | --- | --- |
| 04-04 | `d2a8bd631` spec | Headless primitives plus compositions, OnPush, signals, Tailwind/shadcn ownership model | Layering survived; Tailwind did not |
| 04-05 | `499ef6458` spec | "Apple-clean" look: avatars, 720 px, 15 px text, 20 px bubble | Replaced within a month |
| 04-06 | #27 `e3ac24a58` | 19 audit issues; "all tests pass" (37 + 112) while the browser had runtime errors | Unit tests without a template compiler were blind |
| 04-06 | #30, #32, #34 | Encapsulation emptied 40+ tokens; smooth scroll added; force scroll for new messages | Smooth scroll became the next bug |
| 04-08 | #69 `003d8345d` | Incremental JSON parser, structural sharing, per-message classifier | Right design; classifiers keyed by **index** were wrong and rekeyed by id in #186 |
| 04-10 | #107 `0bf10de77` | Append-only DOM renderer, 16 ms throttle, optimistic human message | Append-only output assumed input never shrinks |
| 05-01 | #157 `9dba7895c`, #163 `996008c7a` | Whole look rebuilt without Tailwind; first npm release had **empty bubbles** (content projection inside a switch) and an uncleared composer | Found by a fresh-install smoke test, not by the suite |
| 05-01 | #172 `a0b028609` | 37 `scrollTo` calls in 2.87 s, 33 of them smooth, replaced by one direct write | Animated scrolling and streaming do not mix |
| 05-02 | #175 `4dde81f74` | An optimistic message without an id got `randomId()` per recompute, so its DOM was torn down on every token | Identity must be assigned once |
| 05-02 | #177 `b9981f3ee` | Values events replaced the message list mid-stream; now merged. Checked by MutationObserver: 2 additions, 0 removals per turn | Assert on DOM mutations |
| 05-02 | #186 `10fa1fa09` | About 200 lines of append-only renderer replaced by about 30 lines of frame-batched full reparse with `marked` and `innerHTML`. Cause: `content.slice(lastLength)` froze silently when a lagging snapshot was shorter | The simplest correct thing first |
| 05-04 | #193 `2e427767d` | Full reparse replaced after two days by an incremental AST and native components; #195, #197 repaired tables and task lists | The loss was known, not accidental: the PR body has a "Documented regressions" section saying both return when the parser supports them. They were gone for about a day |

### 2.2 Correctness of the stream (May to September)

| Date | Commit / PR | What happened | Lesson |
| --- | --- | --- | --- |
| 05-03 | #192 | Reasoning pill, per-tool templates, grouping | Explicit user toggle always wins |
| 05-08 | #218 `daa4664db` | Visible answer duplicated 1.83x (1520 chars for 830) | Two different faults in one function: here a final message was *appended* because prefix checks failed; in #751 a delta was *dropped* because a prefix check passed. #218 added a content-shape test and kept the prefix checks |
| 05-11 | #250 `d6cfe9d00` | `pinned` signal, 150 px, return button | Declared "no new e2e suite"; needed six more PRs later |
| 05-11 | #246-#248, #254 | Four iterations of the generative UI skeleton; the bubble-level one was removed | Placeholder must sit where the content will be |
| 05-12 | #284 | 77 motion declarations put under reduced motion, static fallback for 6 loops | Do it centrally |
| 05-16 | #375 `72de16113` | Styles vanished in production: side-effect token injection was tree-shaken (after #313 made it the only source) | Development builds hide it; test the production package |
| 05-19 | #461, #471 | Two simultaneous loading cues removed; per-message checkpoint marker removed as undiscoverable | One cue at a time |
| 06-19 | #711 | Duplicate subagent cards. A live check **refuted the reported cause**: an agent-wide list was mounted per message | Reproduce before fixing |
| 06-22, 06-23 | #721, #724 | No action bar on empty messages; consecutive reasoning pills merged | Remove chrome with nothing to act on |
| 06-25, 07-05 | #739, #744 | Streaming tables flickered text, blank, raw pipes, table; partial rows became paragraphs or a second table | Optimistic projection without changing the committed parse |
| 06-30 | #743 `50c38138e` | 600 ms quiet timer to decide a message had finished | A timer guessing at lifecycle; replaced in 12 days |
| 07-06 | #751 `9ec0cd852` | `startsWith` dedupe dropped bare `\|` tokens: 48 on the wire, 35 kept, 13 dropped | Never compare text for a *delta*. Snapshots keep a prefix comparison to this day (lesson 1) |
| 07-12 (spec 07-11) | #803 `b7baa45f7` | Explicit generation, phase and outcome; timer deleted | Finality is a fact from the transport |
| 09-06 | #1045 | Public `scrollToBottom()` so a host need not query private DOM | |
| 09-17 | #1103 | Unexpected close surfaced; retry only when known not dispatched; one read-only check | Never replay an uncertain action |

### 2.3 Scale, then polish (November to December)

| Date | Commit / PR | Measured effect as stated |
| --- | --- | --- |
| 11-01 | #1415 `a11b2225f` | Tokens pulled a reader back after an upward wheel, because the guard for our own scroll ignored theirs; wheel intent is now tracked. No timing claim |
| 11-01 | #1431 `6643790a1` | 50,015,001 predicate visits for a 10,001-message snapshot became one scan; 500 redundant classifier pushes to 0; longest renderer task 219-244 to 169-192 ms following, 232-262 to 158-203 ms reading (one machine, whole-capture intervals; 74-86 tasks of 50 ms or more remained) |
| 11-02 | #1435 `db88560ba` | Arriving reply no longer moves a reader who scrolled up |
| 11-06 | #1453 `12c669dc3` | 501 empty tool-call groups skip 4 reads each per tail update |
| 11-07 | #1475 `d38a564cf` | 501 reads of *each* of six configuration getters per tail update over 1,000 messages became 1. It says it does not remove the history walk or establish a time gain |
| 11-08 | #1480 `cb9b45c19` | 500 unchanged markdown bodies skip their template; the reconciler still scanned all content, O(N) |
| 11-08 | #1488 `7e0787edb` | Reactive dependencies 173/333/653 at 20/40/80 assistants became a constant 5 |
| 11-07 to 11-11 | #1478, #1485, #1493, #1501-#1545 | Compact tool activity, status panels, approvals, receipts, the guide itself |
| 11-22 | #1696 | Initial JS 524 to 451 kB by loading list, picker and citations on demand |
| 12-12 | #1719 `37f7843d7` | Median completion with 10,000 history messages and 200 deltas fell from **5,124 ms to 98 ms**, median longest renderer task from 5,145 to 165 ms (3 runs per build); long-task counts did not move (118 against 119). **The whole gain is #1719's own**: its PR body reports both numbers before the others existed. The changelog lists #1728, #1732 and #1735 beside it, which misleads |
| 12-12 | #1728 `0303d7b9f` | 10,000 to 0 history template checks per tick over 105 ticks; time in tasks of 50 ms or more only 8.99 to 8.14 s, and their *count* rose from 98.5 to 110.5 (tasks of 100 ms or more fell from 14.5 to 10.5) |
| 12-13 | #1732 `8c1de6804` | Median long tasks 100.5 to 63.5; wall 6.05 to 3.74 s; zero history visits over 156 updates |
| 12-13 | #1735 `11110a8f5` | Instrumented completion tick 40.6 to 13.7 ms; 10,000 to 0 checks at completion. **End-to-end completion stayed near 95 ms** |
| 12-15 | #1766 `b750a0436` | Measured history, opt-in; 90 browser checks; 10,000-message timing comparison deferred |
| 12-16 | #1785, #1790 | WebKit ResizeObserver loop fixed; follow gap 117 to 1 px (full) and 78 to 1 px (measured) |
| 12-18 to 12-19 | #1808, #1811, #1817, #1827 | Session side: 20,000 historical merge calls to 0 at completion (#1808); 16,001,200 to 2,000,200 element visits over 200 deltas (#1827). Counts only, no timing claimed. Detail in "Missed by the first pass", item 2 |
| 12-24 | #1930 `b84750f17` | Streaming a 1,000-row JSON dashboard in 40-character chunks: parsing about 23 s to 6.5 s (busy laptop, "rough"); still slows as the answer grows |
| 12-25 | #1960 | One disclosure design for reasoning and tools |
| 12-26 | #1966 `f210dda96` | Following holds while a control is used or text selected; reasoning closes when the answer starts; pathological whitespace no longer freezes the page |
| 12-29 | #2009 `09bfe6bc9` | Shared immutable rows; 10,000-row completion in 10,003 visits; follow gap at most 1 px, drift 0 px; makes no elapsed-time claim |

### 2.4 Plans against reality

| Outcome | Items |
| --- | --- |
| Implemented and current | Headless layering; pin and return button (much hardened); reasoning and tool templates; reduced motion; citations; delivery lifecycle; table projection; event-kind merge; error kinds; edit and versions; interruption recovery; lazy KaTeX; own overlay primitive |
| Implemented, then replaced | Apple-clean look and avatars; Tailwind; append-only renderer; full reparse; 600 ms debounce; 16 ms default throttle; `chat.css`; progress shimmer; modal approvals (now opt-in); checkpoint marker; bubble-level skeleton |
| Declared non-goal, later built | Virtualised list and replacing `marked` (both non-goals at `2026-05-02-chat-pipeline-redesign-design.md:28`) |
| Specified, not found in code | `chat-debug` time-to-first-token markers and latency waterfall (04-04 spec; the component became a timeline and state inspector) |
| Still non-goals | Worker-side parsing; favicon fetching; smooth scrolling while streaming |

---

## 3. Performance techniques in use

| Technique | Problem | Stated effect |
| --- | --- | --- |
| Active response in its own container; history views untouched | Every token re-checked every row | 10,000 to 0 checks per tick (#1728) |
| Certified tail-only path: the runtime vouches that only the tail changed | Reconciler walked history to prove nothing changed | Long tasks 100.5 to 63.5 (#1732) |
| Run state read by controls, not passed through rows | Finishing a run invalidated all rows | That tick 40.6 to 13.7 ms; end-to-end unchanged near 95 ms (#1735) |
| Read shared configuration once per render | Per-row getters | 501 to 1 (#1475) |
| Index by exact id; batch a snapshot as one change | Quadratic matching | 50 million visits to one scan (#1431); 5,124 to 98 ms (#1719) |
| Skip push when object, content and phase are unchanged | 500 classifier pushes per tail token | 0 (#1431) |
| Incremental parsers with structural sharing | Reparse cost grows with length; new nodes rebuild views | Each JSON character of streamed tool arguments parsed once, asserted in `partial-args-bridge.performance.spec.ts` |
| Instant scroll, one write | Smooth scrolls queue | 37 calls to 1 write (#172) |
| Measured windowing, opt-in | Mounted DOM cost | Correctness proven, timing not established |
| Defer rare parts (picker, citations, KaTeX, renderers) | Start-up size | 524 to 451 kB (#1696); 1.46 MB to 486.73 kB with generative UI (#1880) |
| Input limits: JSON nesting 128, whitespace-run workaround | A hostile or odd reply froze the page | #1966 |

**Measured-history rules worth copying** [code]: estimate per role from sampled heights scaled by character count; cache by wrapping width (last 3) and immutable message; binary-search the prefix sums; correct against an anchor row with the platform's own anchoring off; at most 3 passes, then wait a frame; keep the focused row mounted; keep disclosure state outside the row; keep the live answer outside the window; give rows position and set size for assistive technology.

**Numbers from the parsing research** (`docs/research/partial-json-parsing-research.md:112-120`, third-party): full reparse under 0.5 ms below 10 KB, 5.4 ms at about 5 KB over 688 chunks, 19-20 ms above 50 KB; a stateful parser took 43 ms total where reparsing took 16.7 s.

---

## 4. UI/UX behaviours and the rules behind them

### 4.1 The six principles (guide, section 1)

1. The conversation is the interface: status, approvals, failures and receipts live in it, not in a modal.
2. Words carry meaning; colour supports.
3. Quiet by default, loud when it matters.
4. One moving element per view; reduced motion stops it.
5. Never claim what has not happened.
6. Everything is a token.

### 4.2 Visual system

- **Type**: 1rem messages, 0.875rem activity and buttons, 0.75rem metadata, nothing else. Weights 400/500/600. Line height 1.6 (tight 1.5). No uppercase labels. Tabular figures for counts and timers. Mono only for code and identifiers.
- **Measure**: 48rem at most.
- **Spacing** [code]: list padding 16/24 px; 1.5rem before a new turn, 0.5rem within one; 32 px scroll fade above the composer.
- **Message chrome**: the user has a bubble (at most 80%, fits its content); the assistant has none and no avatar. Actions appear on hover or focus, and always on the current message, on touch and at 768 px or less. None on a message with nothing to copy.
- **Status** uses text/background/border triples at 4.5:1. The accent is never a status colour.
- **Elevation**: content never has a shadow; floating UI has a hairline and one elevation.
- **Motion**: 150 ms, 250 ms slow, `cubic-bezier(0.22,1,0.36,1)`; opacity and transform only.
- **Targets**: 44 px coarse, 32 px fine. Labels name action and object ("Retry toSorted read").

### 4.3 Reasoning, tools and progress

- Reasoning opens itself only for a first, still-running step, and closes when the answer starts. With two or more steps it stays shut, because content above would move. "Thought for 6s · 3 steps"; no duration is shown unless one was reported.
- Settled tool work is one line, "Used 3 tools · 1 failed". Row labels come from call arguments.
- A failure is one panel **below** the group, so expanding the group never moves it. The explanation precedes Retry; a retry belongs to one call.
- While running: the current step's words, elapsed time and Stop. Upcoming steps appear only if the agent declared a plan.
- Only one loading cue: the typing dots end when the first token arrives (`currentAssistantStreaming`, line 1082), and are hidden when the reader is scrolled away (373).
- Approvals are inline; the composer says "Answer the approval to continue"; afterwards one line, "Approved: save note". Destructive ones state the exact effect and "This can't be undone."

### 4.4 Following the stream

- Pinned within 150 px of the end. Follow with a direct write.
- The reader's intent wins: a wheel-up counts even if a token lands first.
- Going to the end is forced only by the reader's own message, a replaced transcript, or a run on their prompt. An arriving reply never forces it.
- Following pauses for a pressed or focused control or selected text (while it does, "at the end" means less than 33 px left, not 150); the return button appears instead. The composer never counts as such a control.
- Growth after the last token (action row, images, late layout) is followed too.
- Content that shrinks must not be read as the reader scrolling.

### 4.5 Streaming rules stated in specs

- Identity and event kind decide a merge, never text comparison (07-06 spec).
- Within a generation, content only appends; finality is explicit; no timers, no "last message is streaming" inference (07-11 spec).
- One canonical visible tree; the result must not depend on chunk boundaries.
- Open constructs may be shown optimistically in the projection, flipping once at the first unambiguous evidence. Rejected: commit early and undo later.
- Type of content may be upgraded, never downgraded; an ambiguous prefix shows nothing rather than flashing raw syntax.
- Generated UI shows a fallback until its arguments validate, then latches on.

### 4.6 Welcome, empty and error states

- Welcome: title, beacon dot, 200 ms fade (#187; the mount now uses the 250 ms slow duration). Its vertical suggestion rows were replaced a day later by centred pills (#191). Subtitle removed (#189). Later one featured suggestion plus "More prompts" (#409). The composer remounting on the swap was knowingly accepted.
- Errors have a kind (connection, auth, server, interrupted, aborted). Retry appears only when safe; the user's own Stop is never an error ("Response stopped").
- An unknown outcome is said to be unknown, and one read-only status check is offered.

---

## 5. How it is tested and measured

- **Work counts, not time**: `CHAT/chat-render-work.spec.ts` uses 1,000 messages and asserts 0 historical classifier pushes and 0 history reads per tail delta (tests at lines 50, 87, 119), and that a middle edit falls back to the full path. `measured-history.spec.ts:18` renders 200 deltas over 10,000 rows without materialising the public array.
- **DOM identity**: `streaming-markdown.identity.spec.ts` checks that earlier paragraphs keep their nodes; `ng0956.spec.ts` guards collection churn and has a negative control.
- **Streaming shape**: `table-stream.spec.ts` and `torture.spec.ts` feed small chunks and check there is one table, no raw pipes, no leaked delimiters. The live gate for #744 sampled the DOM every 16 ms or so.
- **Contract violations** throw in development and rebuild in production.
- **Following**: `chat-following.spec.ts`, about 20 named reader scenarios with stubbed frames and observers.
- **Style contract**: `styles/chat-style-contract.spec.ts` scans source for literal colours, radii, durations, z-layers and focus outlines that bypass tokens.
- **Browser**: replayed model streams under `examples/chat/angular/e2e`; measured history runs 480 messages on three engines and its README says "This is a correctness suite. Timing comparisons belong in the benchmark harness."
- **Presentation benchmark**: `tools/tool-rendering-benchmark` compares products by how many visible sentences repeat each fact, geometry and accessibility.
- **Bundle budgets**: 471,595 of 471,712 bytes at #2009.
- **Reporting discipline**: PR bodies separate deterministic counts from production A/B timing and decline to claim FPS. The changelog says so to users: "native latency and FPS improvements have not yet been established" (line 616). That sentence is about one 0.3.6 item, where transcript reads per tail update fell from 15,007 to 7; the later 0.4.0-rc.3 entry does publish a timing (5,124 to 98 ms).

I found no design for shipped frame-rate, first-token or render-cost telemetry for the chat transcript. What does exist: Answer UI's host-facing lifecycle events and its benchmark ("Missed by the first pass", item 1), and one coarse product event, `runtime.first_stream_completed`, with a duration bucket of under 1 s, 1-5 s, 5-30 s or more (`docs/superpowers/plans/2026-08-31-threadplane-runtime-analytics-v1.md:49`). The generative UI spec says outright "No telemetry is added" (10.5) and exposes timings to the host instead.

---

## 6. Lessons

1. **Merge by identity and declared event kind; append a delta without looking at its text.** 48 pipes became 35 (#751). An earlier fault in the same function had shown an answer 1.83 times over (#218). Two limits: a *snapshot* is still reconciled by prefix, so a lagging one cannot rewind what is shown (`libs/langgraph/src/runtime/message-reducer.ts:807-817`), and AG-UI compares streamed with saved reasoning ignoring white space (`libs/ag-ui/src/runtime/message-projection.ts:433-445`). And text matching came in for a reason: OpenAI's Responses API gave ids per event, not per message (#191), so an adapter must first establish a stable message id.
2. **Make finality an explicit fact.** A 600 ms quiet timer (#743) lasted 12 days before generation/phase/outcome replaced it (#803).
3. **Assign identity once.** One id generated during a recompute tore down the DOM on each token (#175). Classifiers keyed by index and wholesale list replacement (#177) are the same mistake.
4. **Per-token cost must not depend on history length, and invalidation is the thing to count.** It took a series (#1431, #1475, #1480, #1488, #1728, #1732, #1735), since each fix exposed the next hidden read.
5. **Look at the end of the run too.** Snapshot reconciliation at completion was the largest single win of the series, 5.1 s to 0.1 s (#1719). Completion also invalidated all rows long after tokens were cheap (#1735), but removing that did not change end-to-end completion.
6. **Removing checks may not remove the time.** #1728 took 10,000 checks to 0, yet long-task time fell only from 8.99 to 8.14 s; the bigger gains came from reconciliation (#1719, #1732). The three PRs were measured in separate sessions with different baselines (#1728 ends at 8.14 s, #1732 starts at 6.05 s), so the numbers cannot be chained. Measure count and time, always against the immediate parent.
7. **Isolate before windowing.** Virtualisation came last, optional, and still has no published timing win at 10,000 rows (#1766). It brought its own bugs: observer loops, focus, anchoring (#1785, #1790).
8. **Follow-the-tail is a state machine about reader intent.** The first version was scoped as small (#250) and then needed #1415, #1435, #1790 and #1966 (and #1955 in React). Specify who may move the viewport.
9. **Never animate scrolling while streaming** (#32 added it, #172 removed it).
10. **Parse incrementally, show open constructs optimistically, keep the committed parse honest** (#193, #739, #744).
11. **Never let an unexpected input freeze silently.** `slice(lastLength)` just stopped updating (#186). Today each violation is named: loud in development, rebuild in production.
12. **Fixtures that deliver text whole cannot catch streaming bugs.** Use tiny chunks, chunk-boundary invariance, and per-frame DOM sampling (#744, #751, #723).
13. **Test the shipped artefact.** Empty bubbles (#163) and missing styles (#375) both passed all tests.
14. **Verify the reported cause first.** #711's was wrong.
15. **Quiet by default needs structural rules**, not only styling: one line for settled work, one moving element, one loading cue, a fixed place for failures (#461, #724, #1493, guide 6.2).
16. **Do not auto-open what sits above moving content.** Hence the `steps < 2` rule (#1966).
17. **Throttling is a tuning knob, not a fix.** The 16 ms default was removed as rendering improved; the streaming guide advises starting with it off and trying 16 ms if profiling shows a need, though its own table lists 16 or 50 ms for a "standard chat bubble", and `docs/limitations.md:21` still suggests 50. The causal link is [inferred].
18. **Enforce design rules by test, and tie the guide to the source.** Token use is scanned and held; the guide's values, which nothing checks, were stale within two months.
19. **Accept a temporary simple design, and write down what its replacement gives up.** Full reparse stopped a live bug cheaply (#186); its replacement knowingly dropped tables and task lists, said so in the PR, and had them back within a day (#193, #195, #197).
20. **Write performance rationale down.** The most valuable work here is documented only in PR bodies.

---

## 7. Open problems and weak spots

- **Guide drift**: shimmer, radii, fonts, primary colour (1.4).
- **Guide's own open gaps**: layout-property transitions (`margin-right`, `right`, `bottom`); grouped failure alert has no styles in `chat-tool-calls`; no testing with people who use assistive technology.
- **Measured history** is experimental and opt-in; the 10,000-message timing comparison was deferred.
- **Non-virtualised first render** of a long transcript still mounts every row [inferred from the default path].
- **Prefix comparison remains** in the LangGraph reducer for snapshots, in AG-UI reasoning (both in lesson 1), in the classifier (`content.startsWith(previousContent)`) and in markdown's divergence check. In the classifier and markdown it only chooses between append and rebuild, so it cannot lose text, but it rescans the message on each delta [inferred: linear per token, cheap in practice, not measured].
- **Trace harness has shrunk** to one call site, so the end-to-end counting that produced #186's findings (982 message events, 2 snapshots, 9 classifier updates, 1 flush for an 800-word reply; so 5,092 characters reached the screen in at most a handful of jumps, see "Missed by the first pass", item 4) would need rebuilding.
- **No stated latency or frame budget for the transcript**, only bundle bytes and work counts. Answer UI has proposed targets (p95 input under 100 ms, p95 restore under 250 ms), advisory and not gating CI.
- **`chat.component.ts` is 2,148 lines** and combines following, announcements, versions, classification and composition.
- **Bundle budget has 117 bytes of slack** at #2009.

---

## Verification

Second pass, 2026-12-31, by an independent checker reading the cited code, commits and PR bodies (`gh pr view`, read-only). Nothing was run. "Corrected" means the text above has been changed where it stood.

| # | Claim | Result | Evidence |
| --- | --- | --- | --- |
| 1 | Merge by identity and event kind, never by text (#751, #218) | **Corrected** | The #751 numbers are right (48, 35, 13 chunks, each a single pipe). But "never" is too strong: #751 itself kept prefix reconciliation for snapshots, and it is still at `message-reducer.ts:807-817` (`previous.content.startsWith(incoming.content)` keeps the longer text). #218 was the opposite failure: prefix checks *failed*, so the final text was appended. The 1.83 is from a live pass; the commit's own figures are about 690 streamed plus 830 final characters |
| 2 | Finality is an explicit fact (#743, #803) | **Confirmed**, date corrected | `#process` at `streaming-markdown.component.ts:192` has no timer. #803 merged 2026-07-12, 12 days after #743. There are four violations, not three; `complete-to-streaming` was missing. #803 is a breaking change across both adapters, so finality had to be produced at the transport, not only consumed by the view |
| 3 | Per-token cost independent of history, by a series of fixes | **Corrected** | All counts match the PR bodies. The 5,124 to 98 ms belongs to #1719 alone: its PR reports both figures, before #1728, #1732 and #1735 merged. It is a completion figure, not a per-token one. The end state is also not strictly independent of length: #1827 leaves 2,000,200 element visits over 200 deltas (about 10,000 per delta, the immutable array copy), and markdown's `startsWith` rescans the message |
| 4 | Count and time must both be measured; completion was its own hot spot | **Corrected** | #1728: count of 50 ms tasks *rose* 98.5 to 110.5 while total time fell 8.99 to 8.14 s. #1732: six alternating runs per build, 100.5 to 63.5 tasks, 6.05 to 3.74 s, against #1728. #1735: the tick fell 40.6 to 13.7 ms but "end-to-end completion stayed near 95 ms", which the first pass omitted. The claim holds even more strongly |
| 5 | Assign identity once (#175, #177) | **Confirmed** | Commit bodies say exactly this: `randomId()` per recompute; "two CHAT-MESSAGE additions and zero removals". #186 rekeyed classifiers by message id. Two mitigations, not one, in #175: an id stamped at injection and a WeakMap cache of projected messages |
| 6 | Markdown renderer: three designs in a month | **Corrected** | Four: `marked` output (#27, 04-06), append-only DOM (#107, 04-10), `marked` full reparse per frame (#186, 05-02), incremental AST with components (#193, 05-04). The table and task-list loss in #193 was announced in its PR, not discovered. The projection-only rule is confirmed in the 07-05 spec ("Committed parse unchanged"), and #803 then required one canonical tree instead of two representations |
| 7 | Following is a state machine; 150 px, instant writes, intent wins | **Confirmed**, extended | `isPinned` 187, wheel 1270-1309, `#followIfPinned` 1510. Comparison is strictly less than 150. While a control is in use the tolerance is 33 px instead. #172's 37 calls in 2.87 s, 33 smooth, one write after: confirmed. The wheel logic comes from #1415, which the first pass did not list |
| 8 | Windowing last, experimental, timing unpublished | **Confirmed** | #1766: "performance comparison remains deferred to an idle host"; the provider is `ɵprovideMeasuredHistory()`, a private-prefixed name. Line 329 mounts all at 32 or fewer, else 16 around the tail or the restored position. #1785's WebKit failure reproduced 4 of 4 before the fix; the fix defers mounting to the next frame when inside a ResizeObserver delivery |
| 9 | Quiet UI is enforced structurally | **Confirmed**, one caveat | Guide 1, 6.2 and 6.3; #461, #724 and #1493 bodies; `chat-reasoning.component.ts:92`, where `steps < 2` came with #1966. "One moving element" is a rule of the guide, not something a test enforces: I found no such assertion in `chat-style-contract.spec.ts`. The failure panel below the group still has an open gap in the guide (no styles in `chat-tool-calls`) |
| 10 | Atomic fixtures and dev builds hid the worst bugs | **Confirmed** | #163 "found via fresh-install smoke test"; #375 "doesn't reproduce locally (dev mode skips tree-shaking...)". #751 adds a sharper case: an existing fixture sent `hel` then `hello` as if deltas were cumulative, so the test *encoded* the bug |
| 11 | The guide's values have drifted and nothing ties it to the tokens | **Confirmed** | `git log` on the guide ends at #1820 (12-19), before #1960 and #1995. The only reference to the guide in library source is a comment at `libs/react/src/chat/theme-tokens.spec.ts:38`; that spec ties React's tokens to Angular's *source*, not to the guide. The guide's A2UI primary is stale too |
| 12 | No performance budget beyond bundle bytes, no telemetry design | **Corrected (partly refuted)** | True for the transcript. Untrue for the chat area as a whole: see item 1 below. The changelog quotation was also used too widely; it qualifies one 0.3.6 entry. The 04-04 spec's TTFT marker (line 226) is indeed not in the code, and `trace.ts` has one production importer, `content-classifier.ts:6` |

## Missed by the first pass

### 1. A working latency benchmark, with targets and an event design, in `libs/answer-ui`

Interactive blocks inside a reply (Answer UI, on by default since #1967, 2026-12-26) have the only performance design in this repo that covers time, and it is the closest model for what b4app needs.

**Targets** (`libs/answer-ui/ROADMAP.md:100-111`, "Proposed scorecard", marked as targets for review):
- p95 input to paint below 100 ms; p95 restore below 250 ms.
- Investigate a rise of more than 10% in median startup or peak memory.
- Zero workers and clocks left after teardown.
- Desktop timings are advisory; streaming and touch are to be measured on a reference device.

**Conversation benchmark** (`libs/answer-ui/BENCHMARK.md`, `e2e/conversation/`, #2004 and #2031). It runs 1, 5 and 20 answers in both frameworks. Good practice to copy:
- CI runs the same workload for *correctness* (`e2e-conversation`): lifecycle counts, worker counts, totals. Percentiles only warn, because "hardware-dependent timings and memory do not gate CI".
- "Paint opportunity" ends on the second animation frame after the expected change, and the document says the benchmark cannot observe physical presentation.
- 40 warm inputs and 20 returns per row; repeated trials rotate policy order and alternate which framework goes first; revision, CPU, OS and browser are recorded.
- A prose-only page must load none of the feature.
- One advisory run (2026-12-31, M1 Max): input p95 17.0 to 17.3 ms at every size, restore and edit p95 87.6 to 95.0 ms, cold first control 214.9 to 652.7 ms, warm 69.0 to 246.6 ms.

**Transcript profiler** (`libs/answer-ui/e2e/transcript.ts`, target `answer-ui:profile-transcript`, #1967). It drives the two *built* example chats against the real Python graph with recorded model answers, so no model is called. It records:
- time from the token that opens a block's fence to the block's first usable frame, by teeing the response stream inside the page (`--first-frame`, with an optional simulated network, `--network 4000x150`);
- long tasks (count and total) through a `PerformanceObserver`, DOM mutation counts, and Chromium's task, script, layout and style time;
- worker heap after a collection, idle CPU, renderer memory;
- a `--control` run: the same prompts and the same text without the feature, "the cost of the transcript alone".

**Host-facing events** (`libs/answer-ui/REFERENCE.md:252-254`): each attempt reports `start`, `first-frame`, `ready`, `suspended`, `restoring`, `error` with a bounded code, and `disposed`, with `elapsedMs`. The document tells the host to build a first-frame histogram, to aggregate by release and policy, and to exclude message ids, URLs, labels, values and raw errors. The library sends nothing itself. That is a ready privacy rule for b4app: names, durations and bounded codes, never content.

**A measured decision that used it** (`docs/superpowers/specs/2026-12-22-generative-ui-design.md`, 7.2): compiling stays on the main thread, because on 18 recorded answers at a 6x CPU slowdown the first block's longest step is 21 ms and later ones stay under 7 ms. The hostile case (55,000 characters, 0.7 to 1 s at 6x) was measured, bounded by a read-ahead limit, and written down with the condition for measuring again. The same spec moved work from N full-message markdown parses per token, for N blocks, to none while streaming.

### 2. The session-side series after #1735

The first pass ended the history work at the view and jumped to #2009. Four PRs between them found the same class of cost in the runtime:

| PR | Merged (UTC) | What was hidden | Count |
| --- | --- | --- | --- |
| #1808 | 12-18 | A terminal snapshot rebuilt every historical message, during projection and again at stream end | 20,000 merge calls and 10,000 replacement candidates to 0 of each |
| #1811 | 12-18 | The same publication captured repeatedly; indexes built for ordered history | Snapshot ownership calls 4 to 2 |
| #1817 | 12-18 | Maps built at completion even when the history was already unique and ordered | 20,002 position writes, 10,001 generation writes, 10,001 candidate writes and 10,001 event wrappers removed |
| #1827 | 12-19 | Every delta walked the transcript several times; tool calls were matched to results on each delta | 200 deltas: 16,001,200 to 2,000,200 element visits; with 2,500 settled tools, 3,126,250 id comparisons per delta skipped |

Shared method, worth copying: a fast path taken only when the fact that makes it safe is *verified* (unique ids, aligned prefix, no aliases), with the general reducer kept for everything else, and the two compared over about 2,000 generated state combinations. None claims elapsed time, because the host was busy. For b4app: cheap rows are not enough, since the store or mirror that feeds them can still walk the whole thread on each token.

### 3. Controls that appear must not take layout space (#1955)

React's "Scroll to latest" had its own row between the messages and the composer. Showing or hiding it resized the message area by 44 px, so content moved under the pointer and a click in progress could miss; a merge-queue run failed because a click missed "Confirm booking". It now floats over the messages as Angular's does, with a browser test comparing the message area's and composer's positions before, during and after (the old code went from 275 px to 231 px). Rule: anything that comes and goes with scroll or run state overlays the transcript, never joins its layout.

### 4. Fewer updates can mean visible jumps

The appendix of the 05-02 pipeline spec records that an 800-word reply (5,092 characters, 982 token events) caused only 9 content updates in the view and 1 rendered flush. The authors called this "a feature, not a bug", yet left a follow-up: if readers report a "jumpy" feel, weaken identity preservation or give the text its own signal. So strict identity preservation starved the live row of updates. History must be isolated from the stream, and the live row must still get every step; test both directions. The commonly quoted counts are evidence of coalescing, not of smooth streaming. b4app's paced reveal addresses this directly; I found no paced reveal in the documents read here.

### 5. A lifecycle bug class with streamed components

`docs/superpowers/audits/2026-06-17-published-stack-audit.md` lists "time-to-first-token, streaming smoothness" and "memory growth" as audit dimensions, but its findings record no first-token or smoothness figures (only a dev page load: TTFB 15 ms, interactive 37 ms). What it did find: a tool's component mounted before its required arguments had streamed in and threw 6 times (`NG0950`), and another emitted after it was destroyed (`NG0953`). It also found that a dead backend took about 20 s to show, as a bare "HTTP 500:" with no retry. This is the origin of "generated UI shows a fallback until its arguments validate" (4.5).
