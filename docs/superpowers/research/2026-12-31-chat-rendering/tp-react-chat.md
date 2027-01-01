# Threadplane: React chat rendering and its parity with Angular

Source: `/Users/blove/repos/angular-agent-framework`, main at `ae616351a` (2026-12-31, 0.5.0-rc.9). Read-only research: git history, PR bodies and source. Nothing was built, run or measured here. Numbers come from commits, PR bodies, budget files and benchmark notes, and are labelled where they are my inference.

Path shorthand: `react/` = `libs/react/src/`, `content/` = `libs/content/src/`, `ng/` = `libs/angular/chat/src/lib/`.

**The three things that matter most**

1. The speed comes from the data layer, not from React. One parser per message is *fed* only the added text, and a projection returns the same objects for everything unchanged; one `memo` on the row then skips most other messages. The parser and the projection still walk the whole message on most updates (see "Missed", 1), and the memo has at least one hole ("Missed", 2).
2. Inside the streaming message that benefit stops: React re-renders the whole Markdown tree of that message on each notification. No recorded result says what that costs, but a profiler that can measure it exists (`libs/answer-ui/e2e/transcript.ts --control`; see "Missed", 3).
3. Most of the later fixes are about the reader's place (scrolling, focus, a control in use), not frame time.

## 1. How it works today

### Data flow

```
backend session (immutable snapshot, optional notification throttle)
  -> useAgent (useSyncExternalStore)
  -> Chat (re-renders on every snapshot)
  -> useMessageContent -> createMessageContent().project(snapshot)   [libs/content, framework-neutral]
  -> MessageList -> memo(Row) per message
  -> Markdown -> NodeView (recursive, not memoized)
```

| Stage | File | What it does |
| --- | --- | --- |
| Subscribe | `react/use-agent.ts:36` | `useSyncExternalStore` on the session; same `getSnapshot` on the server. |
| Narrow subscribe | `react/use-agent-state.ts` | Selector hook: re-renders when the selected value changes, not on every token. |
| Side facts | `react/chat/lifecycle.ts` | Small external store beside React state, so `Chat` does not render again when a count or timestamp changes (#1642). |
| Project | `react/chat/internal/use-message-content.ts` | Owns one projection per session, projects during render, disposes in effect cleanup. |
| Rows | `content/messages/create-message-content.ts` | One Markdown owner per message (172-177); update only if generation, phase or content differ (224-243); returns the old row when nothing in it changed (352-369) and the old array when no row changed (409-413); disposes owners of removed messages (270-279). |
| Document owner | `content/document/create-owner.ts`, `transition.ts` | Classifies each update as noop, append, replace or violation. Append pushes only the suffix into the parser, which then re-reads the open line and usually reconciles its whole tree. Chat uses `violationPolicy: 'rebuild'`. A parser failure keeps the last accepted snapshot in the owner but is **rethrown** (create-owner.ts:92-97), and nothing around `project()` catches it. |
| Tree identity | `content/markdown/projection.ts:114-267` | WeakMap cache; unchanged nodes and arrays keep identity and are frozen. |
| Transcript | `react/chat/message-list.tsx` (1,409 lines; `MessageList` at 919) | Rows, grouping, following, focus. |
| Row skip | `react/chat/message-list.tsx:916` | `const Row = memo(RowView)`. I found no other component `memo` in `libs/react`. |
| Markdown | `react/markdown/markdown.tsx:115, 218` | `Markdown` and `NodeView`, plain functions. |

The maintainers state the limit of this themselves: "Projection traverses the current graph on accepted updates; sharing does not imply constant-time processing" (`libs/content/README.md:50-51`, about JSON). The Markdown section says the same: "Projection inspects the canonical graph on accepted updates; sharing does not imply constant-time append processing" (320-321).

### Keeping the row memo effective

Everything passed to a row must be equal between tokens (`react/chat/message-list.tsx:958-989, 1346-1360`):

- `onStop` and plan go only to the last shown row.
- `running` goes only to a row holding a running call; `busy` only where Regenerate exists; `locked` only to rows carrying A2UI, and to user rows when editing or versions are on (1385), so those re-render when a run starts and ends, not per token.
- `subagents` is the exception: `subagentsByRow` builds a new array for each row that has a child whenever `rows` changes, so such a row re-renders on every token ("Missed", 2).
- Sets of ids become joined strings; default contexts are frozen shared constants.
- App render props must be stable. The docs say so: "A fresh callback on every token asks React to render the whole list again" (`apps/website/content/docs/react/chat/components/chat-message-list.mdx:66`).

### Following the end

`PIN_THRESHOLD = 32` px (`message-list.tsx:272`).

- `pin()` (1007): the person asked for the latest, so follow whatever they were using.
- `follow()` (1015-1028): scroll to the end if pinned; if a control is in use, do not scroll, only update the pin.
- `onScroll` (1225-1239): moving up by more than 1 px unpins, except when the end is suddenly more than 32 px away, which means content changed size and nobody scrolled.
- One `ResizeObserver` watches **both** the content and the viewport (1246-1260).
- A layout effect (1272-1305) pins for the person's own new turn, Retry, Regenerate, or a newly loaded thread. Older history, another version, or a new id for the same prompt do not pin.
- `react/chat/internal/transcript-use.ts` tracks a press, a focused control or selected text. Angular's `ng/compositions/chat/transcript-use.ts` is the same file but for one word in a comment (I diffed them).

### Loading rarely used renderers late

- `libs/react/package.json` maps `#chat-renderer`: `browser` to `chat/lazy-render-spec.js`, `default` to `chat/chat-renderers.js`. Browsers get `lazy()`; server rendering stays synchronous.
- `lazy-answer-ui-block.tsx` shows a placeholder while loading and falls back to source as code if the chunk fails.
- `content/messages/load-message-parts.ts` loads the block tracker on first use; a fence is withheld until then, so it never flashes as code.

### Where React and Angular differ, and why

| Topic | React | Angular | Reason |
| --- | --- | --- | --- |
| Skipping unchanged work | One `memo` on rows; caller must keep props stable | `OnPush` components with signal inputs at every Markdown level (`ng/markdown/markdown-children.component.ts`) | React re-renders children by default. Read in code: Angular's parser output goes through `materialize()`, which returns the same object for an unchanged subtree (`streaming-markdown.component.ts:216`, `streaming-markdown.identity.spec.ts`), and each view is `OnPush` with a signal input. **Inference (Angular semantics, not measured):** the unchanged subtree is therefore skipped. React's `NodeView` has the same stable nodes and does not use them. |
| Markdown child keys | `type:id` (`markdown.tsx:239`) | Child index; block key only for interactive blocks | Index tracking dates from re-parses producing new objects. |
| Late loading | Conditional package import plus `lazy` | `@defer` | `renderToString` must stay synchronous. |
| Owner lifetime | Recreated after a StrictMode remount via a `released` WeakSet | Normal destroy hook | React runs effects twice in development. |
| Late growth while pinned | ResizeObserver from 2026-10-01 | Fixed for both modes 2026-12-16 (#1790) | Angular learned it later. |
| Very long history | Renders every row | Experimental measured history (#1766) | Not ported. |
| Progressive generated UI | Opt-in | Default | #1604 gave no safety reason (#1647). |
| Notification throttle | No React example sets one | Example apps set `throttle: 16` | Lives in the LangGraph session only, off by default. The AG-UI session has no throttle option at all (grep of `libs/ag-ui` finds none). |

## 2. History

| Date | Commit | What happened | Lesson |
| --- | --- | --- | --- |
| 09-24 | 6b7b9841c #1173 | Plain text transcript | Start with literal text. |
| 09-28 | fe2726b43 #1182, 226c5f2a4 #1183 | Incremental Markdown owners, then the React view | Data layer before view. |
| 09-30 | 11ae9b11f | `Chat`, `MessageList`, memo rows, pinning | Stable rows were in the first version. |
| 10-01 | 198d98829 #1208 | Observe content size | Growth without a token (images, late layout) must also follow. |
| 10-01 | 97a06e69a #1209 | Observe the viewport too | Same-day second fix: a smaller window also moves the end. |
| 11-06 | bf10f3d6f / b8023da76 #1460, 10972ab0a #1465 | Mobile viewport, reading position, approvals inside the scroll area | Approvals belong in the transcript's scroll. |
| 11-07 | f9d35fdfc #1478 | Tool activity aligned; live benchmark against assistant-ui, CopilotKit and shadcn | Compared correctness and presentation, not latency. |
| 11-08 | fb930b41b #1484 | Scroll-to-latest control | The view owns the pin; apps get actions that go inert on unmount. |
| 11-09 | 396f2b6dc #1493 | Activity collapsed by default | Tool detail was too loud. |
| 11-13 | 699634034 #1586 | One reasoning block per multi-step turn | Repeated per-step reasoning read as noise. |
| 11-14 | 0b79cfa97 #1593 | Hide tool rows already shown | One fact, one place. |
| 11-19 | 6e6bd5f27 #1647 | Opt-in progressive elements | Elements had "popped in one at a time". |
| 11-21 | 655833e13 #1685 | Shared session contract; throttle arrives in the LangGraph session | Coalesce before the view. |
| 11-22 | fac0830f2 #1690 | Size gate, after 872 kB to 2.03 MB went unnoticed | Unmeasured things regress silently. |
| 11-22 | 2bed13de6 #1695 | React first load 803 to 465 kB (the units fit KiB) | Biggest single React size win: an async session. In the gate's own test app the backend moved out of the first load; it is still downloaded, later. |
| 12-15/16 | b750a0436 #1766, f44df101b #1785, 5da85f71b #1790 (Angular) | Measured history; WebKit ResizeObserver loop error; follow gap 117 to 1 px | Windowing brought its own scroll bugs. |
| 12-19 | 8014d4593 #1820 | Quick jump, overlays, shared action controls aligned | Alignment starts. |
| 12-21 | f5727c7f4 #1851 | Spec renderer lazy: to 377,325 B. 490,887 B was the old *budget*, not a measurement; budgets are measured + 2%, so the old size was about 481,262 B and the saving about 22% | Load rare renderers late. |
| 12-23 | 5981cb9c9 #1920 | One shared presentation contract | "What is this message" moved out of both views. |
| 12-24 | 8f0375e2e #1925 | A CRLF in a fence opener threw and unmounted React Chat | One bad character must not take down the transcript. |
| 12-24 | b84750f17 #1930 | 1,000-row JSON answer about 23 s to 6.5 s total parse; 200 rows 0.8 to 0.5 s | "Each update still reads the whole answer". |
| 12-25 | edfb67d52 #1945 | A **test** was changed to settle the transcript first, because the disappearing scroll button moved content under the click | The flake was a real bug, worked around at first. |
| 12-25 | 1347fa5d4 #1955 | Scroll button floated; its row had taken 44 px plus a gap (275 to 231 px in the test) | The product fix: controls that come and go take no layout space. |
| 12-25 | 575fc5021 #1956, 0f23f06a4 #1960, 1c90b537f #1961, d4c3d234e #1968 | 113 paired examples; 308 activity states, height mismatches 44 to 0; 624 screenshots unchanged | Compare measured heights, not impressions. |
| 12-26 | f210dda96 #1966 | "Keep the reader's place, focus and saved replies" in both | Pinned and "in use" are separate states. |
| 12-29 | cbf4cd3e1 #2003, 09bfe6bc9 #2009 | 27 examples aligned side by side; Angular/LangGraph share immutable rows, 202 updates over 10,000 messages with no transcript copies | Parity needs repeated passes; copying history per token was still a cost. |

All dates are 2026. I found no outright revert in this area; mistakes were replaced by later fixes.

**What the alignment commits really changed.** #1961 is mostly small constants: icon stroke 1.5 to 2, a 20 px glyph to 16, line heights, menu radius, popup clearance. It also carried two behaviour fixes: a menu aligns to its other edge when it would leave the viewport, and a secondary action may be a text button. #1968 introduced paired-height tests at 1280 and 320 px. The drift came from two hand-kept stylesheets (`react/chat/styles.css` alone is 4,395 lines); #1920 removed the logic half of that duplication by moving it to `libs/content`.

## 3. Performance techniques

| Technique | Problem | Where | Measured effect |
| --- | --- | --- | --- |
| Suffix-only parse, one owner per message | Re-parsing the reply on each token | `content/document/` | None recorded for Markdown. |
| Identity-preserving tree and rows | View cannot tell what changed | `content/markdown/projection.ts` | Test: second projection allocates 0 nodes and arrays, though visits stay above 0 (`projection.spec.ts:36-49`). |
| Row memo with narrowed props | Every row rendering per token | `message-list.tsx:916, 1346-1360` | Test: only the tail row renders, but with a custom `renderMessage`. I found no such test for the built-in row with its full props. |
| LangGraph session throttle with leading, trailing and urgent delivery | A render per token | `libs/langgraph/src/runtime/session-hooks.ts:270-295` | No timing recorded. The snapshot is never delayed; the last change arrives unless the listener unsubscribes; any status but `running` is immediate. Off by default. |
| Memoized formula HTML | Typesetting again per token | `markdown.tsx:152-166` | Test: a formula is typeset once (`markdown-math.spec.tsx:71`). |
| Memoized table row *order* | Re-running the grid model | `markdown.tsx:291` | Not a render skip: line 292 still creates a fresh `NodeView` for every row and cell on every render. |
| Incremental JSON per streaming row | Re-reading a growing spec | `react/chat/generative-ui.tsx` | See #1930 above; still reads the whole answer. |
| One reverse pass for retry state | Nested scan with repeated stringify | #1966 | Not timed. |
| Timers only while active | Idle ticking | `tool-activity.tsx:369-380` (1 s) | Not timed. |
| Collapsed sources unmounted | Hidden DOM | `react/chat/citations.tsx` | Not timed. |
| Lazy renderers and async session | First load | Section 1 | 803 to 465 kB (#1695), then about 481,262 to 377,325 B (#1851). |
| Input guards | Freezes and crashes | `content/markdown/parser-text.ts` | CRLF normalised across chunks; runs over 128 spaces dropped on risky lines (cubic regex in the parser); JSON depth capped at 128. |

Not used in `libs/react` (by grep): `startTransition`, `useDeferredValue`, virtualization, `content-visibility`, `overflow-anchor`, or frame batching of transcript updates. `requestAnimationFrame` appears only in the composer.

## 4. UI/UX behaviours and their rules

**Reading position**
- Follow within 32 px of the end; any upward scroll over 1 px stops following.
- Using a slider, field or selection holds the page still, even when pinned.
- Your own send, Retry or Regenerate brings you to the end. Loading older history does not.
- The scroll button floats. It shows dots while streaming and an arrow when idle.

**Thinking and tools**
- Reasoning is open for the first step only. From the second step it stays closed, since opening it would push down what is being read. It closes when the answer starts, unless the reader chose. "Thinking" ends when text or a tool call begins, not when the answer ends (`create-message-content.ts:149-152`).
- Labels: "Thinking…", "Thought for 4s · 3 steps", "Working · 1 of 3 done", "Used N tools · k failed".
- Tool groups are collapsed by default. Results and approvals sit outside the collapsed part.
- Typing dots appear only while running and before any assistant text (#1583 moved them inside the scroll area so following keeps them in view).

**Content**
- Copy on a code block appears only when the block is complete (`markdown.tsx:525`).
- An undecided start of a generated-UI marker shows nothing, instead of flashing raw text.
- `{name} said` is decided as prose at once: the character after the brace must be `"` or `}` to stay a JSON candidate.

**Motion**
- 150 ms and 250 ms, `cubic-bezier(0.22, 1, 0.36, 1)`.
- Caret: 300 ms delay, then a 200 ms fade, then a 2 s pulse. **Inference:** the delay stops it flashing on fast replies.
- Text does not animate. Motion is removed under Reduce Motion.

**Composer**
- Grows to the lesser of 40% of the viewport or 320 px (`chat-input.tsx`).
- Sending while busy keeps the draft and says why nothing was sent.
- Focus returns only if the composer still owned it.

## 5. How it is tested and measured

- **Render counts.** `message-list.spec.tsx:1890`: only the tail renders when it streams.
- **DOM identity.** `markdown.spec.tsx:455`: the same `p`, `ul` and `table` elements survive appends and finish; a new generation replaces them.
- **Work counters.** The projection takes a counter object (visits, nodes, arrays, definitions).
- **Following.** About 30 cases in `chat-following.spec.tsx`.
- **Size gate.** `scripts/footprint/initial-load.mjs` builds a minimal app from packed packages and counts JavaScript before first paint. Budgets: Angular 471,712 B, React 384,872 B. This gates CI.
- **Paired gallery.** Same examples in both frameworks with measured heights (`apps/website/e2e/docs.spec.ts`).
- **Timing, advisory only.** `libs/answer-ui/BENCHMARK.md`: input p95 about 17 ms, restore p95 87-95 ms, targets under 100 and 250 ms. Cold start with 1 and 20 interactive answers: React 416.6 / 652.7 ms, Angular 218.5 / 370.1 ms. Misses warn; they do not fail CI.
- **Heap.** Ten cycles, 20 MB limit after collection (#1946).
- **`tools/tool-rendering-benchmark`** judges correctness and presentation, not latency.

No *recorded result* for the cost of streaming prose was found, and no production telemetry of render cost. The tool exists: `nx run answer-ui:profile-transcript` records main-thread task, script, layout and style time per stream event, long tasks and DOM mutation batches in both stock chats, and its `--control` flag measures "the cost of the transcript alone" (`libs/answer-ui/e2e/transcript.ts:408-412`). It does not measure dropped frames or token-to-paint, and CI does not run it.

## 6. Lessons (platform-neutral)

1. **Fix identity in the data before touching the view.** One row `memo` was enough because rows and nodes keep identity (#1182, 11ae9b11f).
2. **Carry the skip down to the block.** React has block identity and ignores it: `NodeView` is not memoized. In SwiftUI, give each block an equatable view keyed on its node.
3. **Parse only what was added, and count the work.** "Appends" can still traverse everything (README:50, #1930). A visit counter exposes that; a stopwatch may not.
4. **Give turn-wide facts only to the rows they change.** Passing `running` to every row defeats the skip (`message-list.tsx:1346-1360`).
5. **Keep a row's identity when its id changes.** A reasoning-only row keeps its key when its answer arrives under another id (1261-1271), or its open state and focus are lost.
6. **Follow by observing both content and viewport size.** Two fixes on one day (#1208, #1209). Angular observed only the activity and approval regions until #1790, so late growth of an answer was missed (117 px gap per the PR body).
7. **Separate "at the end" from "using something".** #1966 needed both states.
8. **Do not infer intent from offset alone.** A content shrink looks like an upward scroll (1231).
9. **Controls that come and go take no layout space.** #1955. A flaky click test was first patched (#1945) when it was reporting a real defect.
10. **Do not open or grow anything above the reading point by yourself.** Hence the reasoning rules.
11. **Coalesce notifications, with a guaranteed last one and an immediate end.** Good design in `throttleListener`, weakened by being off by default.
12. **Normalise input, and contain failure per block.** One CRLF unmounted the whole chat (#1925). The fix was normalisation only. React contains failures for generated surfaces (`SurfaceBoundary`, the only error boundary in `libs/react/src`), not for prose: another parser throw would still unmount Chat. Containing prose is a lesson to apply, not something they did.
13. **Gate what is deterministic; report what is noisy.** Bytes, node identity and one render-count case fail CI; timings warn. The size gate exists because more than a doubling went unnoticed (#1690).
14. **Share decisions, not just looks.** Sharing presentation rules (#1920) removed a class of drift; two stylesheets still needed about six alignment PRs. For a Mac and iPhone app: one pure rule plus per-platform numbers.
15. **Load rare renderers late, but hold their place and have a fallback** (#1851).

## 7. Open problems and weak spots

1. The streaming message re-renders its whole Markdown tree per notification; `sources` is a new `Map` each time (`markdown.tsx:124`), so a `memo` on `NodeView` alone would not help. By reading, cost grows with reply length; no result is recorded. The completed reasoning panel in the same row re-renders too, even when closed.
2. No windowing in React: all rows stay in the DOM. Angular's is experimental, and its 10,000-message timing comparison was deferred (#1766).
3. The throttle is off by default, no React example sets it, the React docs do not mention it, and AG-UI sessions have none.
4. Projection is O(messages) per update, and tool matching filters all calls for each message (`create-message-content.ts:352-356`), so O(messages x calls). With Answer UI on, each assistant message's text is also scanned each time.
5. Closed reasoning stays mounted, and closed tool details still hold their full JSON.
6. `react/render/render-spec.tsx` resolves and copies the whole generated tree on each change.
7. The space-run guard is called a workaround in its own comment; the real fix belongs in the parser.
8. `Chat` re-renders on every snapshot; only its rows are protected.
9. Parity is kept by hand and by tests, in two codebases.
10. No syntax highlighting is built in, so there is nothing here to learn about its cost.
11. #1966 was not tested on a phone, and #1956 excludes physical screen-reader testing.
12. React's cold start is about 1.8 to 1.9 times Angular's in the Answer UI benchmark. I found no explanation.

## Verification

Second reader, 2026-12-31, by reading code and `git show` at `ae616351a`; nothing was run. Numbers that exist only in pull request bodies could not be checked from git and are marked **PR body only**. Corrections were also made in place above.

1. **Stable identity in the data makes streaming cheap; one memo is enough. Corrected (half true).** Confirmed: `create-message-content.ts:360-369` and `409-413` return the old row and array; `projection.ts` returns the prior node; the only `memo(` in `libs/react/src` outside specs is `message-list.tsx:916`. But identity only prevents *view* work. The parser and projection still walk the message, and the memo fails for rows with sub-agent cards ("Missed", 1 and 2). The test at `message-list.spec.tsx:1890` uses a custom `renderMessage`, not the built-in row.
2. **The streaming reply re-renders its whole Markdown tree, and nobody measured it. Corrected.** The re-render is confirmed: `Markdown` (115) and `NodeView` (218) are plain functions and line 237 maps every child each time. "Table rows are memoized" is wrong: `useMemo` at 291 keeps the grid's row order, and line 292 still creates every row and cell. "Nobody can say" is too strong: a profiler with a control mode exists ("Missed", 3), though no result is written down.
3. **Angular isolates inside the message. Confirmed, with better evidence.** `streaming-markdown.component.ts:216` uses `materialize()`, whose cache returns the previous value for an unchanged subtree; all views checked are `OnPush`; `streaming-markdown.identity.spec.ts` checks that the first paragraph's DOM survives. That test proves DOM identity, not skipped work.
4. **Turn-wide facts go only to the rows they change. Corrected in detail.** `onStop`, `plan` (1346-1347) and `running` (1348-1351) are as described. `locked` also goes to user rows (1385) when editing or version selection exists; `busy` goes to every row when Regenerate exists (1352-1356). These flip at run start and end, not per token. The docs quote (`chat-message-list.mdx:66`) is exact.
5. **Following watches content and viewport. Confirmed.** `message-list.tsx:1246-1260`; 198d98829 added the content observer and 97a06e69a one line for the viewport, both 2026-10-01. In 5da85f71b Angular began observing the transcript as well as the activity and approval regions. 117 px to 1 px is **PR body only**; the committed test asserts a gap of at most 1 px after a 180 px growth.
6. **"At the end" and "in use" are separate states. Confirmed.** f210dda96 is the only commit on `transcript-use.ts`; `follow()` 1015-1028, `onScroll` 1225-1239, threshold 32 at line 272. The two frameworks' files differ in one comment word.
7. **A control that comes and goes takes no layout space; the flaky test reported a real defect. Confirmed.** edfb67d52's own message says that removing the button moved content, and 1347fa5d4 deletes that test workaround and adds one asserting unchanged layout. 44 px plus the gap is in the commit body; 275 to 231 px is **PR body only**. Only `Chat` floats the button; a standalone `MessageList` still renders it as a sibling (line 1406).
8. **Append-only input is not constant-time. Confirmed, citation corrected.** README 50-51 is about JSON; the Markdown sentence is at 320-321. b84750f17 is confirmed as a parser upgrade (`json-stream` 0.1.2, `partial-json` 0.3.2); 23 s to 6.5 s, and 0.8 to 0.5 s, are **PR body only**. Tool matching at 352-356 filters all calls for each message: confirmed.
9. **Notification coalescing is off by default and unused in React. Confirmed and narrowed.** `create-session.ts:995-998` gives 0 unless set and 4880-4895 applies it per subscriber; "urgent" means any status other than `running`. It exists only in `libs/langgraph`. Thirteen Angular example files set 16; no React file does.
10. **Size gate and numbers. Corrected.** fac0830f2, 872 kB to 2.03 MB, and the present budgets are confirmed. The 872 kB regression was in an *example build's budget*, so it was caught, late, not entirely unseen. For #1851, 490,887 B was the previous budget (`git show f5727c7f4 -- scripts/footprint/budgets.json`). The gate suggests budgets as `ceil(bytes * 1.02)`: 377,325 x 1.02 = 384,872 and 481,262 x 1.02 = 490,887. The real saving is about 104 kB or 21.6%, not 23%. The old size is inferred from that rule.
11. **Parity came from shared decisions plus paired heights. Confirmed in kind.** 5981cb9c9 adds the shared presentation contract; d4c3d234e adds a test comparing paired heights at 1280 and 320 px; `styles.css` is 4,395 lines. "44 mismatches to 0 across 308 states", "113 paired examples" and "624 screenshots" are **PR body only**. The committed test covers five components in a few states, not 308.
12. **One malformed input took down the transcript, so contain failures per block. Corrected.** The crash and the normalisation are confirmed (8f0375e2e, `parser-text.ts`, 128-level depth). `SurfaceBoundary` is the only error boundary and wraps generated surfaces only. `createOwner.update` rethrows, `projectMarkdown` does not catch, and `useMessageContent` calls `project()` during `Chat`'s render, so an unforeseen Markdown parser throw still unmounts the chat unless the app has its own boundary.
13. **Nothing above the reading point opens by itself; a row keeps state when its id changes. Confirmed.** `reasoning.tsx`: `expanded = choice ?? ((streaming && !several) || defaultExpanded)`. "First step only" means the first step of each *run*: text ends a run (`create-message-content.ts:281-293`), so reasoning after interim text opens again. Row keys: `message-list.tsx:1261-1271`.

## Missed by the first pass

1. **"Parses only the suffix" hides three whole-message passes.** The parser is `@cacheplane/partial-markdown` 0.6.2 (`node_modules/@cacheplane/partial-markdown/dist/index.mjs`, functions below). On each `push(chunk)`:
   - `buildVisibleTree` parses the **whole open line** again optimistically. A paragraph is often one source line, so its inline syntax is read again on each token until the newline.
   - `reconcile` then rebuilds a visible tree for the **whole document**, flattens the old and new trees (`preOrder`, `postOrder`), matches every node through a new Map and compares its fields.
   - The caller's projection (`content/markdown/projection.ts`, or `materialize()` in Angular) walks the whole tree once more to restore immutable identity.
   - There are only two fast paths, and they skip the first two passes: plain text appended to a top-level paragraph that is still a single text node (`incrementalPlainTextEntry`), and letters or digits appended to a one-text table cell (`incrementalTableTextEntry`). A chunk with any of ``\ * _ ~ ` [ ] ! ( ) < > $`` or a newline, a paragraph that already has bold, code or a link, and all text in lists, quotes and code fences take the slow path. The changelog shows these paths were added for speed (0.5.8, 0.5.9, 0.5.12).
   - Also per update: `classify` runs `startsWith` over the accepted text (`transition.ts:43`).

   Consequence: by reading, a long reply costs O(message) per notification and O(n^2) over the reply, before React renders anything. Coalescing reduces it in proportion. For b4app, compare this with `MarkdownParser.push`, whose linearity is already tested, and check that the layer turning the document into views does not add a whole-tree walk back.

2. **The row memo has a hole: rows with sub-agent cards re-render on every token.** `rowSubagents` is a `useMemo` on `[rows, subagents, ...]` (`message-list.tsx:970-976`), and `rows` is a new array on every streamed token. `subagentsByRow` calls `subagents.filter(...)` for each row and returns that fresh array when it is not empty; only rows *without* children share the constant `NO_SUBAGENTS`. A fresh array fails `memo`'s shallow comparison, so every historical row with a card renders its Markdown, cards and tools again while any later reply streams. The code took care for the empty case ("Rows without one share a constant so their memo stays stable") and for retry ids (joined strings), and missed this one. No test covers it. Lesson: test the skip with the *real* row and every optional input populated. For b4app, compare list-valued row inputs by content, or cache them per row.

3. **A transcript profiler already exists for React and Angular.** `libs/answer-ui/e2e/transcript.ts` (f2a0064d9 #1967; `nx run answer-ui:profile-transcript`, documented in `libs/answer-ui/ROADMAP.md`, "Reproduce the baseline") drives both *built* stock chats in Chromium against the real graph with recorded model answers, one replayed 12 characters every 60 ms. It is the closest model for b4app's own measurement:
   - For one slow streamed answer after 0, 4 or 19 idle ones, it takes the difference in Chrome's `TaskDuration`, `ScriptDuration`, `LayoutDuration` and `RecalcStyleDuration` and divides task and script time by the number of `messages` events received (`taskMsPerEvent`, `scriptMsPerEvent`). It also counts long tasks and their total time (`PerformanceObserver`, `longtask`) and DOM mutation batches.
   - `--control` sends the same text with interactive blocks off: "the cost of the transcript alone". Subtracting a control isolates a feature's cost.
   - It then measures a 10 s **idle window** (main-thread and worker work, DOM changes, network), heap and process memory after collection, and thread reload time to first and to all blocks.
   - `--first-frame` measures from the token that opens a fence to the block's first usable frame, optionally on a slowed network.

   Limits: advisory only and absent from CI; built around Answer UI; averages per event, so no p95, dropped frames or token-to-paint. I found no recorded output of it in the repository. "Work per stream event", "idle work" and "control run" transfer directly to a native benchmark.

4. **Closed or literal content is still parsed or rendered.**
   - `Reasoning` always renders `<Markdown snapshot>` inside a `hidden` div. The finished reasoning lives in the same row as the streaming answer, so its whole tree is rendered again on each answer token while closed. `Citations` unmounts its closed list instead, so the better pattern is in the same package.
   - `project()` creates a Markdown owner for **every** message, whatever its role (`create-message-content.ts:305`). Tool rows are shown literally in a `<pre>` (`message-list.tsx:805-806`) or hidden, yet their results are parsed as Markdown. A JSON Render reply is parsed as Markdown and again as JSON (`generative-ui.tsx`, `useRowPresentation`).
   - The same path runs for a loaded thread: every message is parsed synchronously inside `Chat`'s first render, with nothing deferred for messages off screen. Combined with no windowing, opening a long thread is one uninterrupted task. I found no measurement of it.

5. **Every token forces a layout read and usually a scroll write.** The layout effect at `message-list.tsx:1272-1305` depends on `rows`, so each token calls `follow()`, which reads `scrollHeight`, `clientHeight` and `scrollTop` just after the DOM changed and writes `scrollTop` while pinned; `ResizeObserver` then calls it again when the height really changed. With every row in the DOM this work can grow with the transcript (inference; not measured). There is no batching to a frame, so without the throttle it happens once per network event.

6. **Per-render scans in `MessageList` are O(transcript).** When `rows` changes, `approvalRecordsByRow`, `toolRowsShownElsewhere`, `userIds`, `subagentsByRow` and, when configured, `staleRetriesByRow` and `retryingByRow` each walk all rows; `retryingByRow` serialises every call's arguments (`callKey` -> `literal(call.args)`) on each token when the app passes `toolOutcome`, and `staleRetriesByRow` does so once nothing is running. The rows themselves are skipped but their inputs are recomputed. Caching each result per row would fix this; no such cache exists.

7. **A clock-free work counter for transcripts exists.** `libs/langgraph/src/runtime/testing/transcript-work.ts` (09bfe6bc9 #2009) wraps array methods during a test and counts how many transcript entries an operation reads and how many identity records it freezes. "No clock or profiler is involved." With `ProjectionWork` (visits, nodes, arrays, definitions), this is the repository's method for making performance regressions fail CI without timing noise. For b4app the equivalent is counting blocks parsed, row bodies evaluated and text layouts made for a scripted stream.

8. **There is a small render-lifecycle recorder, but not for prose.** e6d8ca546 #1628 added `createRenderLifecycle()` (`react/render/lifecycle.ts`): first mount, mount count and latest mount, state change and action for *generated UI* trees, fed by `RenderSpec` events and readable as an external store. `react/chat/lifecycle.ts` separately records `inputSubmittedAt`. Together they give the start and end of "submit to first surface" for an application that joins them; nothing in the library does, and neither has an equivalent for the first token of prose.
