# Transferable lessons from Threadplane's chat UI, for a native Swift app

Distilled 2026-12-31 from ten verified reports in this directory (`tp-*.md`), with disputed points re-checked against `/Users/blove/repos/angular-agent-framework` at `ae616351a` (0.5.0-rc.9) and PR bodies. The Swift translations were grounded in the five `b4-*.md` reports (b4app at `8c32e60e`). Nothing was built, run or measured for this document.

**Reading the entries.** Each lesson has: the rule; **Evidence** (Threadplane); **Prevents**; **Confidence**; **Swift** (a first translation, not a design).

- *High*: read in code and backed by a reproduced failure, a count or a paired measurement.
- *Medium*: read in code, but the benefit is argued, single-run, or measured with caveats.
- *Low*: one incident, an inference, or a rule Threadplane states but does not follow.
- **[b4]** = a fact taken from a `b4-*.md` report, not re-read by me. **[inferred]** = reasoning about SwiftUI/AppKit/UIKit that needs a measurement.
- Paths: `CH` = `libs/angular/chat/src/lib/compositions/chat`, `LG` = `libs/langgraph/src/runtime`, `RX` = `libs/react/src/chat`, `CT` = `libs/content/src`, `PM` = `@cacheplane/partial-markdown` 0.6.2, `BENCH` = `/Users/blove/repos/chat-ui-bench`, `$R` = the owner's local benchmark reports in `/Users/blove/.codex/visualizations/2026/11/21/01a1fba7-0541-7190-bcb6-37315673b9bf/`.
- All dates are 2026. Several reports quote pre-squash branch hashes; those on main are listed in section 14.

## 0. The dozen that matter most

1. **Semantics, then identity, then complexity, then isolation, then windowing.** That is the order in which fixes stuck. Every attempt to skip ahead was undone (A1, A2, C1, B1, G1).
2. **Give the live reply its own update boundary**, and prove that settled rows are not visited (B1, B2).
3. **Check who subscribes, not how small the state is** (B3, B5).
4. **Test tool deltas, not only text deltas.** In both products text is isolated and tool activity is not (B5, C6).
5. **The end of a turn is its own hot path.** Worst freeze found: 5.1 s, at completion, with a green unit suite (C2).
6. **Incremental input does not mean incremental work.** Count nodes touched per update (D2).
7. **Following is a state about the reader's intent**, never an animation and not only a distance (F1, F3, F4, F5).
8. **Nothing that comes and goes may take layout space** (F8, F9, F11).
9. **If you window, own the anchor, measure on demand, keep state outside views, and leave the live row out** (G3 to G7).
10. **Gate on counted work at two sizes; report time beside it.** Neither alone is enough (J1, J5).
11. **Write budgets against public behaviour.** The guard for a quadratic bug was deleted in a rewrite and users got the bug back (J4).
12. **No field data exists on how the chat renders.** Threadplane is a model for lab measurement and for content-free telemetry *shape*, not for rendering telemetry (section 11).

---

## 1. State, semantics and identity

### A1. Declare what each event is: delta, interim snapshot, or authoritative final. Never infer it by comparing text.
A delta always appends. An interim snapshot is cumulative and may lag, so it must not rewind what is shown. A final replaces exactly, even with shorter text, and locks out late deltas.
- **Evidence:** the modes are in `LG/message-reducer.ts:48-74`. #751 (`9ec0cd852`): a prefix heuristic dropped each lone `|` delta, **48 pipes on the wire, 35 accumulated, 13 chunks lost**, reproduced byte for byte by replay. The heuristic came from #191 (`2a1c56319`, 05-03) and survived two months, looking like a rendering bug. #218 is a related but unproven case (1,520 characters shown for 830): its fixture never failed on the old code. Prefix comparison is still used, deliberately, for *declared snapshots* (`message-reducer.ts:807-817`).
- **Prevents:** silent text loss or duplication that is misdiagnosed as a parser bug.
- **Confidence:** High for "never for deltas". "Never compare text at all" is too strong.
- **Swift:** keep the kind as an enum case on the wire type. b4app's `message.delta` is a true increment and D-252 chose not to derive deltas from text [b4]. **B4 (Agent Protocol) threads have no deltas at all**: each change is a whole-thread reread, so a reply grows in steps of 200 ms or more and is reparsed whole [b4]. If growth is derived for them, treat the reread as a *declared snapshot*: append only when the old text is a verified prefix, otherwise start a new generation.

### A2. Assign identity once, when the thing is created. The right key differs by level.
- **Evidence:** rows tracked by index (#174, `35e0712fe`); a random id made at each recompute rebuilt the user's row on every token (#175, `b2bface0f`); list replacement by a snapshot (#177, `6dba86724`), after which a MutationObserver showed **2 additions, 0 removals** per turn. Markdown children tracked by object identity were recreated on each delta (#663, `3fd150fc6`; guard in #723).
- **Which key:** message id for rows; **position** for blocks of an append-only document, or **kind + id** where a node can be reinterpreted (React and neutral Angular use `type:id`; Angular chat uses index with a component per kind, the same effect). Never object identity, never a value generated at read time.
- **Prevents:** views torn down per token: lost focus, selection, disclosure, restarted animation, and full layout cost.
- **Confidence:** High.
- **Swift:** `ForEach` ids must be stored, never `UUID()` in a computed property or initialiser that reruns. b4app's block ids are position paths and never change [b4]. A block that changes *kind* at one id swaps the `switch` branch and so its subtree: expected, but keep it to one flip (D1). Watch derived containers: a `Run`'s id is its *first entry's* id, so cutting the window inside an opened turn can rename the run on each arrival [b4, inferred]. `AnyView` and conditional modifiers also break structural identity.

### A3. When a runtime legitimately changes an id, move the view with it.
- **Evidence:** a reasoning-only row is rekeyed to the answer's new id (`CH/chat-transcript.component.ts:368-373`, `RX/message-list.tsx:1261-1271`, #1966 `f210dda96`).
- **Prevents:** a flash, lost open state and lost focus when "thinking" becomes "answer".
- **Confidence:** High in code; no measurement needed.
- **Swift:** keep a stable `rowId` separate from the native id and map aliases in the store (optimistic send to stored row, streamed item to final item). Do the same for plan steps: b4app's step ids are the step's text, so a reworded step becomes a new row and closes if it was open [b4]; see H5.

### A4. Completion is data from the producer, with a generation, a phase and an outcome.
- **Evidence:** #743 (`50c38138e`) finished a message after 600 ms of silence because an `isStreaming` flag flapped; it lasted 12 days. #803 (`b7baa45f7`) replaced it with `{generation, phase, content}` as *one atomic value*; the spec bans timers, global loading state, position and wall clock from the renderer. #804: an authoritative rewrite of a finished message gets a new generation.
- **Prevents:** early `finish()` (raw pipes), new phase seen with old content, retries appended to old text.
- **Confidence:** High.
- **Swift:** a value struct `(generation, phase, text)` handed to the stream, or one method per transition. Do not derive "streaming" in a view from "last message and thread is running". b4app's stream has a phase and `finish()` from the event [b4]; a generation is the missing part if a runtime can restart a message.

### A5. Classify every update as no-op, append, replace or violation, and decide in advance what a violation does.
"Longer" does not mean "extends"; check the prefix.
- **Evidence:** `CT/document/transition.ts:25-49`; `slice(lastLength)` froze silently when text shrank (#186, `10fa1fa09`); a same-id replacement could also be *longer* (#1077). Violations throw in development and rebuild in production.
- **Prevents:** a view that just stops updating, or splices two texts.
- **Confidence:** High.
- **Swift:** `assertionFailure` in debug, parser reset in release, plus one counter so it is visible. The prefix check is O(n) per update; with real increments you do not need it on the hot path, only on reconcile.

### A6. Unchanged output must be the same value and must not notify. This includes empty collections.
- **Evidence:** #1437 (`1c22d08bc`): fresh empty tool and sub-agent arrays invalidated all history on each token; **3 empty publications per 3 deltas became 0**. Identical input returns the same rows array (`CT/messages/create-message-content.ts:345-413`).
- **Prevents:** a full redraw caused by "equal but new".
- **Confidence:** High.
- **Swift:** the installed Swift toolchain's `@Observable` setter skips equal writes for `Equatable` values [b4], but it does so by a deep `==`, which on a whole `ThreadDetail` with fresh string storage is itself O(thread) on the main actor [inferred]. So: compare cheaply before assigning (revision numbers), and do not write in-place mutations that change nothing. Reference fields and closures are never equal.

### A7. A proof or cache of "unchanged" must survive every stage between store and view.
One decorating or filtering step that rebuilds the list returns the system to O(n) and still renders correctly.
- **Evidence:** `LG/reasoning-timing.ts` stamps durations onto rows, so it had to keep its own certified prefix; the same care is in the classifier cleanup, prompt list and new-reply tracker (`chat.component.ts:1331, 1409, 1638`). React's `renderable()` (`RX/generative-ui.tsx:373-422`) throws away the parser's sharing.
- **Prevents:** optimisations silently cancelled downstream.
- **Confidence:** High (code), effect not timed.
- **Swift:** list every projection between `ThreadDetail` and the row and ask of each "does an unchanged turn come out as the same value without work?". In b4app `DenseTranscript.entries` and `WorkCard.of` rebuild everything [b4]; cache ended turns by a revision of their inputs.

### A8. Take ownership of external data once, at the boundary, and do not chain versions.
- **Evidence:** `LG/ownership.ts`; #1811 cut ownership passes 4 to 2; each streaming version points straight at one base, never at the previous version (`LG/shared-transcript.ts`, #2009 `09bfe6bc9`).
- **Prevents:** repeated defensive copies; memory kept per token.
- **Confidence:** Medium. #2009 cost +2,538/-468 lines and claims no elapsed-time gain.
- **Swift:** value types give ownership free, but copy-on-write has its own trap: mutating a copy while the original is still held copies the array, and `upsert` on `detail` does this [b4, inferred]. Decode wire data once, off the main actor, into typed values. b4app re-encodes `JSONValue` to `Data` and decodes it again on the main actor for each item event [b4].

### A9. Missing scope means "none", not "all".
- **Evidence:** #446 (`73df2baf1`): a message with no linked calls fell back to the thread's list, so every bubble drew every tool.
- **Prevents:** duplicated content and accidental O(rows x calls).
- **Confidence:** High, one incident.
- **Swift:** return an empty array for an unknown parent, and log once in debug.

### A10. Commit a cache's "already done" mark only after the work succeeded.
- **Evidence:** `chat.component.ts:1616-1719`; #1431 tests that a failed push is retried.
- **Prevents:** a row stuck on old content after one error.
- **Confidence:** Medium.
- **Swift:** write the revision key after the parse returns, in the same critical section.

---

## 2. Isolating the streaming tail from settled history

### B1. Give the live reply its own invalidation boundary.
- **Evidence:** #1728 (`0303d7b9f`): the live answer sits in its own container; history template checks per tick **10,000 to 0** over 105 ticks. Time in tasks of 50 ms or more fell only 8.99 to 8.14 s and their *count* rose 98.5 to 110.5.
- **Prevents:** cost per token that grows with the thread.
- **Confidence:** High for the mechanism; the time gain of this step alone is within noise (J7).
- **Swift:** b4app already does this for text: tokens go to a `MessageStream` outside `ThreadDetail`, one row and a zero-size follower re-evaluate, and a test proves the projection does not rerun [b4]. Keep it, and extend the same boundary to everything else that changes while a turn runs (B5, C6). The enclosing eager stack still re-places its children on each tick [inferred]: count that too.

### B2. Let the owner of the data say "only the tail changed". Do not make each consumer rediscover it.
Two independent layers: *identity* avoids re-rendering, a *certificate* avoids comparing. Identity is essential; the certificate is the second step. It must be proven, never guessed from ids or counts, and fall back to a full pass.
- **Evidence:** #1732 (`8c1de6804`): `libs/core/src/contracts/message-history.ts`; **0 history visits over 156 updates; long tasks 100.5 to 63.5, long-task time 6.05 to 3.74 s** (six alternating runs per build, 10,000 messages). Only LangGraph issues certificates (`LG/ownership.ts:391`, `LG/shared-transcript.ts:67`), so AG-UI and React keep O(n) walks.
- **Prevents:** an O(n) "nothing changed" scan on each token, and stale rows from a wrong guess.
- **Confidence:** High.
- **Swift:** a per-turn (or per-item) revision integer maintained by the store is the native form: `settledRevision` unchanged means skip. A cheap `Equatable` on `(id, revision)` replaces deep comparison. Every adapter must feed it, or the slowest runtime keeps the old cost.
- **Limit:** the certificate covers a changed last row. A new user message, tool row or edit takes the full path, so tool-heavy turns have many full passes. Make the full pass cheap as well.

### B3. Isolate at the framework's real unit of invalidation.
Fine-grained state read by a shared parent is not fine-grained.
- **Evidence:** #1480 (`cb9b45c19`) gave each row its own signals; fourteen and a half hours later #1488 (`7e0787edb`) fixed it, since "embedded row views share their ancestor's reactive consumer". Dependencies had grown 173/333/653 at 20/40/80 rows; then a constant 5.
- **Prevents:** an optimisation that widens redraw.
- **Confidence:** High.
- **Swift:** the unit is a `View.body`. With `@Observable`, whichever body reads a property subscribes, including reads inside helper functions, computed properties and possibly inline `ForEach` row builders [inferred]. So: read per-row observables only in a real child `View` struct; never in the parent, not even to decide on a modifier. Known b4app cases [b4]: `TranscriptContent.body` reads `folds.holds`, so the reader's first scroll tick reprojects the thread; the `streams` *dictionary* is one observed property, so opening one stream re-evaluates every assistant row. Verify with Instruments' SwiftUI template or `Self._printChanges()`.

### B4. Run-wide flags must not be inputs to rows. Let the one control that needs the flag read it.
- **Evidence:** #1735 (`11110a8f5`): template checks at completion 10,000 to 0, instrumented tick **40.6 to 13.7 ms**; end-to-end completion stayed near 95 ms. React narrows `running`, `onStop`, `plan` to the rows they concern (`RX/message-list.tsx:1346-1360`).
- **Prevents:** a run starting or ending redrawing all rows.
- **Confidence:** High for the mechanism; no end-to-end gain was seen.
- **Swift:** do not pass `isRunning`, connection state or usage down through every row's initialiser; a leaf `Button` view reads the model. `ThreadDetailView.body` reads usage, connections and errors today [b4]. Beware environment values that change often: every reader re-evaluates.

### B5. Many rows reading one volatile collection is the same mistake, reversed. File work by message once, at the producer.
- **Evidence:** `PRIM/chat-tool-calls/resolve-message-tool-calls.ts` reads `agentToolCalls(agent)` *before* checking whether the message has any call, so every assistant row depends on the thread-wide list, which changes on each argument delta; plus an `all.find` per call id. No work-count test varies tool deltas.
- **Prevents:** O(rows) per tool delta, O(calls^2) per thread, hidden behind a passing text-streaming test.
- **Confidence:** High that the code does this (I re-read it); cost never measured.
- **Swift:** give each row only its own steps, keyed by turn, with value equality. In b4app any tool event replaces `detail` and re-projects the whole thread, twice on the Mac while the card shows something [b4]. This is the largest structural gap between b4app's text path and its tool path.

### B6. A skip is only as good as the least stable input. Compare list-valued inputs by content; keep closures out.
- **Evidence:** React's one row `memo` (`RX/message-list.tsx:916`) is defeated for rows with sub-agent cards: `subagentsByRow` (369-392) returns a fresh filtered array whenever `rows` changes, that is on every token. Its authors had guarded the empty case with a shared constant. No test covers it. The docs warn that "a fresh callback on every token asks React to render the whole list again".
- **Prevents:** a skip that works in the test and fails in the shipped row.
- **Confidence:** High (code read again).
- **Swift:** closures and references are not comparable, so a view holding one may be treated as changed. Pass values plus an action type or a stable model reference; or make the row `Equatable` on data only and apply `.equatable()`, excluding closures *knowingly* (they must then not capture changing state). b4app's never-equal inputs: `lineOpened`, `folds: TranscriptFolds()` as a default argument, an environment closure, `toggle` closures [b4]. D-377 is the extreme case: a never-equal navigation value froze the iPhone.

### B7. The promotion from "live" to "settled" is itself disruptive.
- **Evidence:** moving a row between containers ends a drag and drops focus, so while the transcript is in use rows stay where they are (`chat-transcript.component.ts:376-384`, #1966).
- **Prevents:** lost focus and selection, and a flicker, at the moment the answer completes.
- **Confidence:** High.
- **Swift:** best avoided: the same view with the same identity before and after, changing only its data source. b4app guards this (`anAnswerKeepsItsRowWhenItsTurnEnds`) [b4]. Two cases to check: a closing code fence is replaced by one whole `Text`, which probably drops a selection; and on compact pages the store swap reparses drawn replies once per open [b4].

### B8. Isolate history from the stream, but do not starve the live row.
- **Evidence:** the #186 trace: 982 token events became 9 classifier updates and **1 visible flush** for a 5,092-character reply. The spec called it "a feature", with a follow-up for a "jumpy" feel. The 982-to-9 drop came from identity gating, not from frame batching.
- **Prevents:** a "fast" chat that shows its answer in one lump.
- **Confidence:** Medium: one trace, possibly a throttled tab; that renderer is gone.
- **Swift:** count *visible steps* per reply as well as work. b4app's paced reveal is the direct answer; Threadplane has none. Its constants (one twelfth of the backlog per tick, nine ticks to drain) were never tuned [b4].

### B9. Empty parts and closed parts must cost nothing.
- **Evidence:** #1453 (`12c669dc3`): 501 empty tool groups each did four reads per update; now 0 at 20 and at 1,000 rows. A branch commit, `a95fff73c` (not itself on main), builds per-call sources only while the group is open. Counter-examples still there: React renders the whole reasoning Markdown inside a hidden element on each answer token, and closed tool rows keep formatted JSON in the page.
- **Prevents:** paying per row for features most rows do not use.
- **Confidence:** High.
- **Swift:** `if isOpen { Detail() }`, not `.opacity(0)`, `.hidden()` or zero height. `DisclosureGroup` content should be checked, not assumed. See H4.

### B10. Read shared configuration once per pass, not once per row.
- **Evidence:** #1475 (`d38a564cf`): 501 reads to 1 for each of six getters. The PR says this does not establish a time gain.
- **Confidence:** Medium: a count without a felt effect.
- **Swift:** hoist into the projection or a small `Equatable` style value. `@Environment` reads are cheap, but each one is a dependency.

### B11. Carry the skip down to the block.
- **Evidence:** Angular chat skips unchanged subtrees *inside* the live message by reference. React's `NodeView` does not, and a `memo` alone would not help because `sources` is a new `Map` each render (`libs/react/src/markdown/markdown.tsx:124`).
- **Prevents:** cost per token proportional to the current reply.
- **Confidence:** High for code; cost not recorded.
- **Swift:** b4app's block views use `.equatable()` with stable ids [b4]. Two leaks: the `streaming` flag is part of *every* block's equality though only an open fence uses it, so all blocks re-evaluate at completion; and one top-level block (table, list, long paragraph) is redrawn whole while open.

---

## 3. Algorithmic cost outside the renderer

### C1. Look first for a linear search inside a loop.
- **Evidence:** #1431 (`6643790a1`): 50,015,001 predicate visits for a 10,001-row snapshot, replaced by an id index; longest task 219-244 to 169-192 ms, repeated in reverse order.
- **Confidence:** High.
- **Swift:** `firstIndex(where:)` in `upsert`, per-child ancestor walks, a full sort of already sorted items. b4app does the first per event and sorts and builds a tree per projection [b4]; harmless at 100 items, worth a dictionary at thousands.

### C2. The end of a turn is its own hot path. Budget start, stream, completion and reopen separately.
- **Evidence:** #1719 (`37f7843d7`): with 10,000 messages and 200 deltas, median completion **5,124 to 98 ms**, longest task 5,145 to 165 ms, three runs per build. The long-task *count* did not move (118 against 119). A single delta deliberately bypasses the index. Even in the best renderer completion remained the main stall: one 93-106 ms task in every run (`$R/threadplane-perf-dec16/report.md`).
- **Prevents:** a chat that streams smoothly and then freezes.
- **Confidence:** High. The strongest timing in this history.
- **Swift:** b4app has a burst here: drain, `finish()`, turn row, read marker, thread row, a full `thread.read` 200 ms later, the card's 0.5 s settle and a 0.35 s spring [b4]. Coalesce these writes into one `detail` assignment where semantics allow, and give completion its own count test and signpost.

### C3. Do not resend, recopy or reread what did not change.
- **Evidence:** LangGraph resends the whole thread in `values` frames, so each ending is O(n) at best. Exact echoes skip the merge: 20,000 merge calls to 0 (#1808). Element visits over 200 deltas 16,001,200 to 2,000,200 (#1827), the remainder being an array copy. Incremental transport exists only on unmerged branches (`ece41fe5e`).
- **Confidence:** High for counts; no timing was claimed because the host was busy.
- **Swift:** the local equivalent is the full `thread.read` after each turn or request event, and every B4 step [b4]. A read that carries its event sequence, and pages or deltas, helps more than any view change for very long threads, and closes a correctness hole (an old read overwriting newer items) [b4].

### C4. Fix a pattern in every layer, and in every copy.
- **Evidence:** suffix-only JSON parsing was fixed in one bridge (#1078) and whole-text re-reading of tool arguments then arrived in both runtimes (`LG/streaming-tool-calls.ts:212-240`; AG-UI parses all root calls' arguments three times per projection). The reducer case is C2 and J4.
- **Prevents:** paying for the same bug twice.
- **Confidence:** High.
- **Swift:** when text streaming was moved out of `ThreadDetail` (D-252), command output and B4 replies were left behind. Audit by *kind of growing thing* (reply, reasoning, command output, tool arguments, diff), not by file.

### C5. Bound work that is per message times per call.
- **Evidence:** `CT/messages/create-message-content.ts:352` filters all calls for each message on every update.
- **Confidence:** Medium: code only.
- **Swift:** one `Dictionary(grouping:)` per revision. b4app's tree avoids this shape [b4].

### C6. Large, growing evidence gets its own channel, and closed rows do not receive it.
- **Evidence:** in Threadplane by omission: arguments and results live in the row and are formatted for every call (`chat-tool-calls.component.ts:539-558`). The positive example is reply text, which has its own document per message.
- **Prevents:** a chatty command invalidating the thread several times a second.
- **Confidence:** High as a principle; the figures are b4app's.
- **Swift:** a running Codex command republishes up to 64,000 characters every 250 ms, twice in one event, decoded on the main actor, triggering two whole-thread projections, a full database write and a hub upload, while the Mac thread cannot show that output at all [b4]. Send an append with an offset into a store like `MessageStreamStore`; let only an opened row read it; persist rarely.

---

## 4. Incremental parsing and rendering of text

### D1. Commit conservatively, present optimistically.
Keep the committed parse strict. Draw the unfinished line from a throwaway copy, so a wrong guess costs nothing and the shape flips at most once.
- **Evidence:** PM 0.5.0 to 0.5.3; `buildVisibleTree` reruns the block handler on a copy. #739 and #744: table header, then rows, no longer flash as pipes. Rejected in the spec: commit early and undo.
- **Prevents:** raw syntax flashes; text to pipes to table.
- **Confidence:** High.
- **Swift:** b4app's parser has the same split (`committed` and an open-line projection) [b4]. Useful checks from Threadplane's remaining bad frames: `**bold*` (half a closer), a partial fence opener, `-` before its space, `| Name ` before its closing pipe.

### D2. Incremental input does not mean incremental work.
- **Evidence:** the append-only JSON parser took 3-5 s for 1,000 elements because it copied its node table per character (#1930, `b84750f17`; a 73 kB document then took about 10 ms). PM still walks the whole document in `reconcile` and again in the projection on most pushes, so a long reply is roughly O(n^2) over its life. The README says so: "sharing does not imply constant-time append processing".
- **Prevents:** believing a benchmark that counts only bytes parsed.
- **Confidence:** High for JSON (measured), Medium for Markdown (code only).
- **Swift:** b4app's parser is near linear and tested at n and 16n in CPU time [b4]. The gap is *after* it: Foundation's `AttributedString(markdown:)`, the link filter and text layout run over the whole open paragraph at each tick, and a streaming table rebuilds its `Grid` for every row [b4]. Extend the n/16n method to hosted paragraphs, lists and tables, arriving mid-line.

### D3. Hand the view immutable values that share unchanged parts, and make "finished" mean frozen.
- **Evidence:** `materialize` and `CT/markdown/projection.ts:114-267`: 0 nodes, arrays or definitions allocated for an unchanged graph; in the JSON projection a completed subtree is returned without a visit. #193 hit the opposite fault: a stable mutable root hid every update.
- **Prevents:** redraw of finished blocks, and missed updates from mutable references.
- **Confidence:** High.
- **Swift:** structs with copy-on-write storage give this cheaply; `==` on arrays with shared storage is fast, on separately built equal arrays it is not. Freeze blocks when they close, as D-292 does for eight-line code chunks (160 lines: 529 s to 3.3 s in debug [b4]). Apply the idea to table rows and to paragraphs split at line breaks.

### D4. Make "append plain text" the cheapest path, and check that it survives ordinary prose.
- **Evidence:** PM's fast paths cover only a top-level, single-text paragraph on its first line, and a letters-or-digits-only table cell; a space ends the latter. Lists, quotes, fences and any formatted paragraph miss them.
- **Prevents:** a fast path that real text rarely takes.
- **Confidence:** Medium: read, not measured.
- **Swift:** if you add a TextKit append path (`NSTextStorage` in an `NSTextView`/`UITextView` for the open paragraph), test it on a formatted list item, not on lorem ipsum. TextKit 2 lays out by viewport and may *estimate* heights, which reintroduces G3's problem [inferred].

### D5. Bound every scanner against hostile lines.
- **Evidence:** 20,000 `[` took about 2.9 s (20,491 ms on CI with coverage); one line of 2,000 spaces "froze the page for seconds" (#1966). Fixes: skip if no closer follows, shorten runs over 128, cap JSON depth at 128. One guard is still weak: `[` repeated and then a single `]`.
- **Prevents:** a freeze from one odd model reply or log line.
- **Confidence:** High.
- **Swift:** the parser's timing tests cover long lines and backticks [b4]. Add runs of spaces, `[`, `<`, `$`, and one closer at the very end; and test the *view* on a single 100 KB line, since `Text` layout is outside the parser's guarantee.

### D6. One door for input text.
- **Evidence:** a CR in a fence opener threw and unmounted React chat (#1925); the same bug was then fixed at more sites (#1940), and U+2028 followed (#1943). One reader is still outside the shared normaliser (`libs/angular/chat/answer-ui/src/row.ts:128`).
- **Prevents:** fixing one parse site at a time.
- **Confidence:** High.
- **Swift:** normalise line endings in the parser's `push`, including a CR/LF pair split over two pushes. Note that in Swift `"\r\n"` is *one* `Character`: test it explicitly. Copy should return the author's original text.

### D7. A parser or renderer failure must degrade to text, per block.
- **Evidence:** the lesson, not the practice: `CT/document/create-owner.ts:92-97` keeps the last snapshot and *rethrows*, and only generated surfaces have an error boundary. A new parser throw would still unmount React chat.
- **Prevents:** one message taking down the transcript.
- **Confidence:** High for the failure; the containment is untested advice.
- **Swift:** there is no error boundary: a trap in a parser or a layout loop kills or freezes the app. Prefer total functions (no force unwraps, no unchecked indexing), fuzz with random splits and bytes, and draw plain text for a block that a limit refuses.

### D8. An unknown node still shows its text.
- **Evidence:** a parser bump added HTML nodes with no view and text vanished (#726). Angular chat still draws nothing for a type missing from a registry.
- **Confidence:** High.
- **Swift:** exhaustive `switch` over an enum with no `default`, so a new case is a compile error; for wire kinds, an `unknown(raw)` case that draws text.

### D9. Do not make an unfinished address live.
- **Evidence:** all three renderers draw `https://exam` on the open line as a working link whose target changes on each token.
- **Prevents:** a click on a truncated, wrong address.
- **Confidence:** High from code.
- **Swift:** b4app shows a half link's text only [b4]; check bare URLs on the open line and withhold the `.link` attribute until a delimiter or the end.

### D10. One parse and one renderer per text, live and settled.
- **Evidence:** a hand-written streaming renderer beside `marked` lived 22 days (#107 to #186); a second progressive UI renderer shipped empty columns in 0.0.32 and 0.0.33 (#297, bypassed in #371); an Answer UI message is still parsed twice in Angular.
- **Prevents:** divergence that appears at completion, and double cost.
- **Confidence:** High.
- **Swift:** the settled document should be the stream's final document, handed over rather than reparsed. Check the paths that reparse: thread switch drops the cache; compact pages reparse at the first token after an open [b4].

### D11. Defer decoration, cache it by content, and avoid a second layout.
- **Evidence:** maths loads on demand and falls back to its source; the highlighting guide shows plain code until the block is complete, so Threadplane has *no* answer for colouring streaming code.
- **Confidence:** Medium.
- **Swift:** b4app is ahead: each line is coloured once, as it ends [b4]. Keep fonts identical between plain and coloured text so that colouring never changes metrics; changing only the foreground colour should not move glyphs.

### D12. Inventory features before replacing a renderer.
- **Evidence:** #193 knowingly dropped tables and task lists; #195 and #197 restored them within about a day. The row fix was found only in a live browser.
- **Confidence:** High.
- **Swift:** if `Text` blocks are ever replaced by a TextKit view, list first: selection, links and policy, Dynamic Type, VoiceOver, sideways scroll, copy, right-to-left, dark mode.

---

## 5. Scheduling and coalescing

### E1. Keep state immediate; pace in exactly one place, with three guarantees.
First change at once, last change always delivered, end of turn never waits.
- **Evidence:** `throttleListener` (`LG/session-hooks.ts:264-295`). Stacked throttles were removed because they "collapsed visible token streaming" (#191).
- **Prevents:** lumps, a lost last token, a late "done".
- **Confidence:** High as design; no timing recorded, off by default, absent from AG-UI and React examples.
- **Swift:** b4app's reveal is that one place. Check the guarantees elsewhere: the 250 ms output flush is trailing only, so the first line waits [b4]; and `turnFinished()` can cut the 150 ms drain so the tail pops in [b4].

### E2. Put the pace before the expensive work.
- **Evidence:** the throttle wraps only the subscriber; each event still projects and rereads all argument text in `publish` (`create-session.ts:1637-1641, 2855-2881`).
- **Prevents:** saving renders and still burning the CPU.
- **Confidence:** High from code.
- **Swift:** append to a buffer per delta (O(delta)); parse and project per frame. Watch `String.count`: O(n) per call, used on the backlog and on live output [b4]; count UTF-8 bytes incrementally. With pacing off (Reduce Motion, no transcript on screen), b4app parses per delta [b4]: coalesce per run-loop turn or frame there too.

### E3. Do not throttle as the first remedy.
- **Evidence:** 16 ms added in #107, removed for messages in #191, kept for state until #1685, then opt-in. The docs now say off or 16 ms first, at most 50 ms for a chat.
- **Prevents:** hiding tokens in place of making updates cheap.
- **Confidence:** High.
- **Swift:** cheap ticks first, then choose the rate. One open question decides the strategy: whether a SwiftUI tick has a *floor cost* set by the window (D-419 found that per-frame SwiftUI changes redraw the whole window [b4]). If so, fewer ticks (say 30 a second, or per word) beat cheaper ones. Measure an almost empty tick in 1 and 150 rows.

### E4. Drive visible motion from the display, and by elapsed time.
- **Evidence:** weak in Threadplane: the browser gives it a frame clock and it relies on the framework's scheduler; there is no `requestAnimationFrame` on the text path today.
- **Confidence:** Low from Threadplane; sound native practice.
- **Swift:** the reveal sleeps 1/60 s and then works, so its period is always longer than a frame and drifts [b4]. Use `CADisplayLink` (iOS; on macOS from `NSView`/`NSWindow`/`NSScreen`) and characters per elapsed time. 120 Hz on an iPhone also needs `CADisableMinimumFrameDurationOnPhone`, which is absent [b4].

### E5. Rendering must not write observed state.
- **Evidence:** the classifier wrote a signal during rendering and crashed streaming (#104, `af82a4729`).
- **Confidence:** High.
- **Swift:** "Modifying state during view update". Caches filled in `body` must be unobserved (b4app does this knowingly [b4]) and must not decide what other views show.

### E6. Reject a worker until numbers ask for it, and write down what would reopen the question.
- **Evidence:** compiling interactive blocks stayed on the main thread: longest first step 21 ms at 6x CPU slowdown, 62 ms (442 ms at 6x) for a 60,000-character worst case. These figures are for *compilation*, not JSON or Markdown parsing.
- **Confidence:** High for the method.
- **Swift:** an actor hop costs ordering and a possible extra frame. Per-tick parsing is microseconds [b4]; leave it. Good candidates for off-main work are bulk jobs: decoding a thread, parsing 150 settled replies on open (0.115 s in `-O` [b4]), projecting a long thread.

### E7. An idle chat does nothing.
- **Evidence:** clocks run only while a group is active; the profiler has a 10 s idle window (J10); interactive blocks suspend off screen (20 answers: 21 workers to 2, 361 to 245 MiB).
- **Prevents:** battery drain and permanent redraw.
- **Confidence:** High.
- **Swift:** D-419 found the same fault: 42.2% of a core for working marks and 24.0% for one waiting card, then 0.2% and 0.0% with Core Animation [b4]. Still open [b4]: one clock phase per running item, and pacing in occluded windows. Align `TimelineView(.periodic)` to whole seconds; stop on `NSWindow.occlusionState` and `scenePhase`.

### E8. Cancel pending frame work on teardown, and assert zero.
- **Evidence:** #2050 (`d1ddece25`); CI asserts `{intervals: 0, frames: 0}` and zero workers.
- **Confidence:** High.
- **Swift:** cancel `Task`s in `onDisappear`/`deinit`; invalidate display links (they retain their target). Test that a closed thread's model deallocates (`weak` reference is nil).

---

## 6. Following, reading position and focus

### F1. Never animate a follow. Animate at most a jump the reader asked for.
- **Evidence:** #172 (`b3239a836`): **37 `scrollTo` calls in 2.87 s, 33 of them smooth**; then one direct write.
- **Confidence:** High.
- **Swift:** no `withAnimation` around the streaming `scrollTo`, and check that no ambient transaction carries one in. b4app follows without animation [b4].

### F2. Follow layout, not data. Observe content size *and* viewport size.
- **Evidence:** a replay's last scroll landed before tool views rendered, about 700 px short (#1030). Late growth: largest sampled gap **117 to 1 px** (#1790). React needed both observers on one day (#1208, #1209).
- **Prevents:** images, late layout, disclosures, end-of-run buttons and the composer hiding the end.
- **Confidence:** High.
- **Swift:** `.defaultScrollAnchor(.bottom, for: .sizeChanges)` and `onScrollGeometryChange` are the declarative form; b4app uses both, and D-397 made the dock a `safeAreaInset` so insets and content move in one pass [b4]. AppKit: `NSView.frameDidChangeNotification` on the document view and clip view. UIKit: `contentSize` with `adjustedContentInset`.

### F3. Judge the reader by input and direction, not by distance, and not by a timed "that was us" guard.
- **Evidence:** a frame-long guard swallowed real wheel input (#1415, `a11b2225f`, +634 lines). React's rule needs no guard: any movement up of more than 1 px unpins (`RX/message-list.tsx:1225-1239`). **Angular still gets this wrong today:** an upward wheel only passes the guard; `#syncPin` then unpins only at 150 px, so a reader who scrolls up 100 px is pulled back.
- **Prevents:** the most hated chat bug: fighting the reader.
- **Confidence:** High (both code paths re-read).
- **Swift:** the platforms expose real phases, so do better than either. SwiftUI: `onScrollPhaseChange` (`tracking`, `interacting`, `decelerating` are the reader, `animating` is the program) and `ScrollPosition.isPositionedByUser`. UIKit: `isTracking/isDragging/isDecelerating`. AppKit: `willStartLiveScroll`/`didEndLiveScroll`, plus the event's phase. Check mouse wheels without phases, scroll bar drags, Page Up/Home and VoiceOver scrolling. b4app's `repinning` boolean cleared in a later task has the shape that raced in #250 [b4, inferred].

### F4. Whose action was it? Mine goes to the end; anybody else's stays.
- **Evidence:** #34 scrolled on any new message; reversed seven months later by #1435 (`db88560ba`). Re-pin on own send, retry, regenerate, opening a thread; not on a reply, older history, a version switch or an id change.
- **Confidence:** High.
- **Swift:** already b4app's rule (D-254, own sends from this app) [b4]. Bugs hide in the rare cases: prepended history, rekeying, a refetch that shrinks the list.

### F5. "At the end" does not mean "free to be moved". Hold while something is in use.
A press, a focused control, a drag or a text selection in the transcript stops following.
- **Evidence:** `CH/transcript-use.ts` (#1966), with 532- and 684-line suites. Details: a pressed button may not take focus, a cancelled touch became a scroll, reaching the end counts only if the *person* scrolled.
- **Prevents:** text sliding away while being selected; a button moving under the pointer.
- **Confidence:** High for behaviour; not tested on a physical phone.
- **Swift:** SwiftUI does not report `Text` selection, so holding on selection needs an AppKit/UIKit text view or a press gesture on the transcript. b4app holds on opened lines and scroll-back, not on selection as far as was read [b4].

### F6. A viewport change uses a stricter test than content growth.
- **Evidence:** Angular follows a shrinking viewport only for a reader within 2 px of the end (`chat.component.ts:1350-1381`); its content tolerance is 150 px.
- **Prevents:** a growing composer pulling a reader who is a few lines up.
- **Confidence:** Medium; much of the need comes from the wide 150 px pin.
- **Swift:** keep one narrow tolerance (b4app: 8 pt [b4]) and the second rule is mostly unnecessary.

### F7. Content that shrinks and then grows is not a scroll.
- **Evidence:** both frameworks special-case it (`chat.component.ts:1449-1456`; `RX/message-list.tsx:1231`).
- **Confidence:** High.
- **Swift:** a clamp after a fold changes `contentOffset` with no gesture; ignore offset changes whose content height changed in the same pass. b4app compares only over content of the same height [b4]. It matters most at a turn's end, when work folds.

### F8. A control that depends on scroll or run state must not change layout.
- **Evidence:** React's "Scroll to latest" had its own row: showing it shrank the transcript by **44 px** plus the gap (275 to 231 px), so clicks missed (#1955, `1347fa5d4`).
- **Confidence:** High.
- **Swift:** `.overlay`, never a sibling in the stack. b4app's pill is an overlay [b4]; apply the same test to notices, banners and the card. The control should say whether a reply is still running; b4app's does not [b4].

### F9. Reserve space for what will appear; take no space for what is idle.
- **Evidence:** hover actions keep a 28 px row at zero opacity (#1580: 52 to 28 px); an idle typing indicator that kept its space was a bug (#1351); placeholder and content share one column (#180).
- **Confidence:** High. The two halves only look contradictory: reserve what is *likely to appear in place*.
- **Swift:** `.opacity(0)` plus `.allowsHitTesting(false)` and `.accessibilityHidden` for reserved hover actions; `if` for idle indicators.

### F10. Do not change layout inside a layout callback.
- **Evidence:** mounting rows inside a ResizeObserver delivery broke WebKit (#1785, reproduced 4 of 4); extend the window on the next frame. The same lesson in the composer six weeks earlier (#1442).
- **Confidence:** High.
- **Swift:** writing `@State` from `onGeometryChange`, `onScrollGeometryChange` or a preference that feeds the same layout can loop. D-377 is b4app's own case, and its detector (layout requests between two served main-queue blocks, limit 20) already runs in CI [b4]. Quantise the observed value and act on thresholds.

### F11. Nothing above the reading point opens or grows by itself.
- **Evidence:** reasoning opens itself only for the first step (`chat-reasoning.component.ts:92`, `steps() < 2`, #1966) and closes when the answer starts.
- **Confidence:** High as a rule.
- **Swift:** auto-open only at the live end. When something above must change height while the reader is held, anchor to the reading row (G5).

### F12. Make following idempotent, then judge by layout passes, not by write count.
- **Evidence:** of 274 follow writes over 199 deltas, 69 moved anything (`$R/threadplane-perf-dec16/geometry/report.md`). A prototype cut writes to 75 with the same 69 moves but **no** layout-pass gain (209 against 210), and reading history measured +3.90 ms to paint in the paired medians. It stayed a prototype. (One report first claimed an "exit under 1 px"; neither framework has one.)
- **Confidence:** Medium-high that redundancy exists; high that removing it proved nothing.
- **Swift:** b4app has a size anchor *and* a `scrollTo` per tick [b4]. Measure before removing either; the scroll tests are the safety net.

### F13. Follow once more after the end.
- **Evidence:** actions render when a run ends and would land below the fold (#250); median cost 1.26 ms; disabling it only moved the layout.
- **Confidence:** Medium-high.
- **Swift:** comes free with a size anchor; test that the ended turn's line and buttons are in view.

### F14. Focus never falls to nothing.
- **Evidence:** when a control removes itself, focus continues in the composer, and only if it was really lost (#1435; `chat.component.ts:152-167, 1560-1575`). Pointer and keyboard differ: do not raise a touch keyboard after a tap.
- **Confidence:** High.
- **Swift:** `@FocusState` plus `AccessibilityFocusState`. After an approval is answered or a card closes, say where keyboard and VoiceOver focus go. Announce "Response complete", not tokens.

### F15. Jumping to a message returns an outcome, and the newest request wins.
- **Evidence:** `scrollToMessage(id)`: `scrolled`, `not-found`, `superseded`, `unavailable`; an oversized row shows its beginning.
- **Confidence:** Medium.
- **Swift:** `ScrollPosition.scrollTo(id:anchor:)` is silent when the id is not mounted, so extend the window first and then scroll.

### F16. The composer and keyboard are part of the scroll problem.
- **Evidence:** #1460; field height capped at the lesser of 40% of the visible height and 320 px; the caret at the end stays visible as the keyboard opens.
- **Confidence:** Medium: physical keyboards were not verified.
- **Swift:** system keyboard avoidance and safe-area insets do most of it; keep the cap and the caret rule.

### F17. One sign of activity at a time, and none for things that finish at once.
- **Evidence:** two cues at once were removed (#461); a caret waits 300 ms because it flashed on 140 ms replies (#180); a loading word waits 150 ms.
- **Confidence:** High.
- **Swift:** delay with a cancellable `Task`, and remove it before the first token is drawn, not after.

---

## 7. Long transcripts and measured virtualization

### G1. Window last.
- **Evidence:** it came after identity, batching and isolation (#1766, `b750a0436`, 12-15), needed fixes the same day and the next (#1785, #1790), and is still private, opt-in and Angular only. The on-demand prototype first failed 12 of 27 interaction checks.
- **Prevents:** hiding per-token faults behind fewer rows, and paying for windowing's bugs early.
- **Confidence:** High on the order. "Windowing has no measured benefit" is *not* right: see G2.
- **Swift:** b4app has a bounded window (150 entries, 12 on tab pages) of eager rows [b4]: a sound middle position, because it gives exact heights. Fix its projection cost (B5, A7) before changing the container.

### G2. What windowing buys: opening, layout, and response to the reader's hand. Not completion.
- **Evidence (default against measured, 10,000 messages, `$R/threadplane-perf-dec16/report.md`; three runs per cell and 0 of 6 pairs met the report's own idle criteria, so treat as large leads):** startup 2,617 to 115 ms; layout 2,485 to 83 ms; submit to first text 269 to 71 ms; **wheel to movement 246 to 34 ms**; last receipt to settlement unchanged (96 against 94 ms).
- **Prevents:** judging scroll by position only: gap was 0-1 px in both, while the wheel took a quarter of a second.
- **Confidence:** Medium-high for direction and size; not for exact ratios, nor for ordinary thread lengths.
- **Swift:** measure input-to-movement separately from position. The eager stack's recorded debug cost is 160 ms at 100 rows, 510 at 300, 6.1 s at 2,400 (D-237 [b4]). "Show earlier" walks up that curve.

### G3. Never measure the whole transcript, not even in the background. Measure what is visited and estimate the rest.
- **Evidence:** four prototypes on 12-13, each paired against its predecessor:

| Prototype | Better | Worse |
|---|---|---|
| CSS `content-visibility` with measured sizes (`11ec3853f`) | longest task 160 to 112 ms, paint 2.13 to 0.86 s | long tasks 36 to 65.5, their time 2.24 to 3.84 s; all rows still created |
| Window after measuring everything (`31288bfdf`) | long-task time 5.139 to 0.173 s | 2.6 s startup task, again at each width change |
| Tail first, then background probes (`a5b414198`) | longest startup task 2.56 s to none | busy time while streaming 2.01 to 4.27 s |
| On demand (`732279e48`, shipped) | busy time 4.07 to 1.78 s; 16 rows measured on open | estimates: total height 1% off; a jump to 80% landed on row 7,034, not 7,207 |

- **Confidence:** High on the sequence and direction.
- **Swift:** `LazyVStack` and `List` do on-demand measuring with *their* estimates, which you cannot correct. In b4app a lazy stack kept a stale estimate with the end pinned: a thread opened partway up and later messages were never laid out (D-237), and an estimated-height lazy history over an eager tail stalled (D-334) [b4]. If a real window is needed, `NSTableView` or `UICollectionView`, with heights you own, is the closer match to what worked here. Reuse then brings G6.

### G4. Key a height by everything that changes it, and bound the cache.
- **Evidence:** content identity, previous role, wrapping width (three widths kept), fonts (`CH/measured-history.ts:87-102, 507-517`). Estimates are per role, scaled by characters only where the sample wraps (73-80). A fixed 200 px guess changed the scroll range by 72,130 px.
- **Confidence:** High.
- **Swift:** `(row revision, width, Dynamic Type size, platform metrics, neighbour)`. Dragging a column divider changes the width on each event: quantise, and keep a few widths. `AttributedString` bounding or a TextKit layout can be computed off the main thread for prose; tables and code cannot be estimated from character counts.

### G5. Anchor to a row and an offset, record the scroll position it was taken at, and drop the correction if the reader has moved since.
- **Evidence:** `measured-history.ts:591-616`: corrects only above 0.5 px and only if `scrollTop` is unchanged. Three engines: at most 0.844 px of movement when 40 messages are inserted above. If the anchor row is deleted: next row, then previous. (Two other corrections there lack the guard.)
- **Prevents:** content jumping under the reader; an old correction undoing a newer scroll.
- **Confidence:** High.
- **Swift:** `ScrollPosition(id:anchor:)` or `scrollPosition(id:anchor:)` can hold a row, but the *window* must be anchored as well. b4app's window is "the last N entries", so arrivals can remove rows above a held reader, and on a 12-row iPhone page opening a line can push that very line out [b4]. That is this lesson, today, and a correctness bug. Anchor the window's start by first drawn id while held.

### G6. Preserve state, not views. Pin only the focused row or open editor.
- **Evidence:** disclosures are kept by message, not by view (`dcfe7d942` on the branch; `measured-history.ts:454-500`): 240 opened, 240 restored, fewer than 40 rows mounted. Tool groups do not follow this yet and close when recycled.
- **Confidence:** High.
- **Swift:** `@State` in a lazily built or recycled row is lost. Keep folds, drafts and playback in an observable keyed by id. b4app does (`TranscriptFolds`, `CardFolds`) [b4].

### G7. Keep the live row out of the window and always mounted.
- **Evidence:** `measured-history.ts:149-174, 366-389`: "Its token updates never remeasure history".
- **Confidence:** High.
- **Swift:** history in the reusable container, live turn in its own hosted view below, or a height update only for the last item. `NSTableView.noteHeightOfRows` and self-sizing collection invalidation per tick are the costs to watch [inferred].

### G8. Open at the tail with a small first window, then grow by frames.
- **Evidence:** 16 rows first, everything if 32 or fewer.
- **Confidence:** High.
- **Swift:** the iPhone pager already does this (2, 6, 10, 12 rows, one step per display-link frame; largest gap 460 ms to about 81-84 ms from window size alone [b4]). The Mac opens up to 150 rows in one pass; reuse the pager's stepping there. Growth above the end needs G5.

### G9. Windowing takes away things a full list gives for free.
Tab order, find, selection across rows, late growth, editors, absolute accessibility positions, prepend and delete.
- **Evidence:** 90 browser checks at first merge (102 in the later serial suite); rows expose position and set size. Not covered: find in page and selection across the window's edge.
- **Confidence:** High.
- **Swift:** `NSTableView`/`UICollectionView` give VoiceOver counts and keyboard movement; a custom window must supply them. In-thread search must search the model.

### G10. Prefix sums are enough at first.
- **Evidence:** a cumulative array with binary search shipped; a Fenwick tree (`08316fb4c`) and paged trie (`6cb1a85eb`) were prototyped and not merged.
- **Confidence:** Medium. A changed height rebuilds an O(n) suffix; nobody showed that it matters.
- **Swift:** the same; use a plain array.

### G11. After a thread switch, check that the old thread is gone.
- **Evidence:** an early build kept 121 of 241 old messages alive through a closure that captured the message, not its id.
- **Confidence:** High, one incident.
- **Swift:** capture ids in row closures; check `phys_footprint` and weak references after A to B to A.

---

## 8. Structured content, tools and disclosure

### H1. Readiness is a gate to enter, not a condition to stay.
- **Evidence:** a fallback until arguments validate, then a one-way latch (#252, `ddf14a76b`); per row for repeats (#1062). A component mounted before its arguments threw six times.
- **Prevents:** flicker between placeholder and content.
- **Confidence:** High.
- **Swift:** keep the last valid value while a runtime rewrites an item; a tool row must not change kind or vanish for one event.

### H2. Act only on closed data.
- **Evidence:** a surface dispatched when it "looked complete" had no id yet and never mounted (#269); dispatch now waits for the node to be complete (#1853; `partial-args-bridge.ts:262-281`).
- **Prevents:** approving a half-read command.
- **Confidence:** High.
- **Swift:** enable Allow only for a completed request whose text is shown whole. b4app holds answers for a second after changes and requires a whole command line; keep both.

### H3. Withhold ambiguity briefly; never flash the raw form.
- **Evidence:** a strict prefix of a marker draws nothing; `{` not followed by `"` or `}` is prose at once (`CT/messages/classify-message-content.ts:95-125`). The bubble-wide skeleton was removed within hours (#246 to #254).
- **Confidence:** High.
- **Swift:** decide per block, with a bound: withheld text needs a rule that ends the wait.

### H4. Never build display text to answer yes or no.
- **Evidence:** Threadplane pretty-prints arguments and results for every call, open or not (`chat-tool-calls.component.ts:539-558`; `RX/message-list.tsx:570-571`). Its API forces this: the outcome callback takes the formatted text.
- **Confidence:** High from code, unmeasured.
- **Swift:** the same smell exists: `opens` calls `ToolEvidence.detail`, which can run a sorted, pretty-printing `JSONEncoder`, and `isOwnMessage` copies whole trimmed texts to test emptiness [b4]. Use key presence and `contains { !$0.isWhitespace }`. Small, safe wins.

### H5. Key groups by membership, not by position or first element.
- **Evidence:** groups are matched to old ones by shared calls (`chat-tool-calls.component.ts:409-421`).
- **Confidence:** High.
- **Swift:** for reworded plan steps, match by text first, then by index among the unmatched, and keep the row id and fold key.

### H6. Settle to one quiet line; keep results, failures and requests outside the fold, in a place that does not move when it opens.
- **Evidence:** #1493, #1515, #1540 and `docs/design/chat-ui-guide.md` 6.2-6.3 (partly marked Target; the grouped failure alert's styles are still an open gap).
- **Confidence:** Medium: a design judgement, supported by a presentation benchmark that deliberately does not rank.
- **Swift:** matches b4app's line and card. The transferable part is the fixed place for failures.

### H7. Unknown is not success, and running is not unknown.
- **Evidence:** a call with no result is stopped, waiting or "Status unavailable"; a *running* client tool once read "Status unavailable" (#1551). No duration is shown unless observed.
- **Confidence:** High.
- **Swift:** an enum with an explicit unknown; optional durations, never zero.

### H8. Anything loaded late has four states: loading, loaded, failed, retry.
- **Evidence:** #1851, #1880, #1890.
- **Confidence:** High.
- **Swift:** applies to images, large diffs, older history and remote threads rather than code size.

### H9. Bound depth and size once, at the edge, with resumable checks, and say what was cut.
- **Evidence:** JSON depth 128, scanned only in the new piece (`CT/json/depth.ts`); the deepest real document had 10 levels.
- **Confidence:** High.
- **Swift:** b4app cuts output to 20 lines and raw payloads to 2,000 characters when drawn [b4]; its pretty-printer has no depth guard [b4].

### H10. Label rows from their arguments.
- **Evidence:** "Reading X" instead of four times "Read file" (#1515, #1539).
- **Confidence:** Medium, a design rule.
- **Swift:** a pure function per step kind, with a test table.

### H11. The reader's disclosure wins, and is kept.
- **Evidence:** `disclosure-state.ts` for reasoning and trace. One exception: a manual *close* is forgotten when streaming resumes, a manual open is kept.
- **Confidence:** High.
- **Swift:** `Bool?` override over an automatic default, stored outside the row (G6).

---

## 9. Motion

### I1. Animate opacity and transform only, at two durations, one moving thing per view.
- **Evidence:** 150 and 250 ms, `cubic-bezier(0.22, 1, 0.36, 1)`; six durations cut to two and literals forbidden by a test (#1506). "One moving element" is a rule in the guide, not a test.
- **Confidence:** Medium for taste, high for cost.
- **Swift:** an animated *height* in SwiftUI lays out and draws every frame, and D-419 implies the whole window [b4]. b4app's 0.35 s spring is a deliberate exception: keep it away from the reveal's busiest moment, and measure it.

### I2. Endless motion belongs to the compositor, and stops when unseen.
- **Evidence:** Threadplane has CSS animations (breathing dot, 1.6 s), which can run off the main thread; the measured proof is b4app's D-419 (E7).
- **Confidence:** High, from b4app.
- **Swift:** `CABasicAnimation` through `LayerMotion`; a source-scanning test that forbids `repeatForever` and an unpaused `TimelineView(.animation)` would hold the rule [b4 suggests this].

### I3. Reduced motion replaces a cue; it does not remove it.
- **Evidence:** a static ring stands in (#1968). A hand-kept list named classes that did not exist, so real loops froze mid-frame, unnoticed for five months (#284 to #1274).
- **Confidence:** High.
- **Swift:** test the static form. Note that GitHub's Macs have Reduce Motion on, so motion tests can pass while testing nothing [b4].

### I4. Do not animate streaming text. Open and close instantly unless the change explains something.
- **Evidence:** text does not animate; disclosures open at once, only the chevron turns.
- **Confidence:** Medium.
- **Swift:** a fade per word multiplies per-frame work on the busiest view. If wanted, prove it on the tick budget first.

---

## 10. Testing, budgets and measurement method

### J1. Gate on counted work at two sizes. It is immune to a busy machine.
- **Evidence:** `chat-shared-template-reads.spec.ts` (15,007 reads to 7), `terminal-work.spec.ts` (six endings at 100, 1,000 and 10,000), `streaming-history.spec.ts`. 10,000 jsdom rows took over two minutes and proved no more than 2,000 (#1569).
- **Confidence:** High.
- **Swift:** `DenseTranscript.projections`, `settledParses` and `madeChunks` exist [b4]. Add rows re-evaluated, items sorted, blocks parsed, evidence formatted, texts laid out, per *text* delta, *tool* event and *turn end*, at 20 and 1,000 items. Counting bodies needs a probe view or an injected closure; both patterns are already in the test suite [b4].

### J2. Pair every "not touched" test with "an edit still shows".
- **Evidence:** the zero-read test also edits the middle row (`chat-render-work.spec.ts:87-124`); same-object mutation, shortened text, phase-only change and a failed push are covered.
- **Prevents:** stale UI, the usual price of skipping work.
- **Confidence:** High.
- **Swift:** essential for any `.equatable()` or cached turn. Property test: cached projection equals fresh projection over random event sequences (their #1817 compared 2,016 combinations and 1,000 streams).

### J3. Set the limit at the real number, or assert the exact set.
- **Evidence:** the 7-read test allows 100, so a rise to 90 passes. Better: React asserts that the rendered rows are exactly `['b']` (`message-list.spec.tsx:1890`); #1453 asserts exactly 0.
- **Confidence:** High.
- **Swift:** assert `[rowID]`, not `count < n`.

### J4. Write budgets against public behaviour, so that they survive a rewrite. A change that deletes a budget names its replacement.
- **Evidence:** #1431 fixed and guarded a quadratic merge in the old bridge. #1685 (`655833e13`) moved Angular to a new runtime and deleted `batch-snapshot-work.spec.ts`, `derived-publication-work.spec.ts` and `agent-empty-derived-work.spec.ts`. The new reducer had the same linear search since #1116 (09-21). It shipped in 0.4.0-rc.1 and was found by a production run (C2).
- **Confidence:** High (commits checked; see section 14).
- **Swift:** test "apply this event sequence to the model; at most this much work", not a private type. Make it a checklist item for any transcript or store rewrite.

### J5. A count is not a speed-up. Report one end-to-end number beside it, even an unflattering one.
- **Evidence:** 15,007 to 7 reads left long tasks at 10,000 messages at about 83 to 90 per run; #1735 cut a tick by two thirds and completion stayed near 95 ms; #1728 removed 10,000 checks and the task count rose.
- **Confidence:** High. The 0.3.x cohorts were separate, so weak evidence in either direction.
- **Swift:** counts in CI; a Release harness by hand for time.

### J6. Report long work as a set: total time beyond the frame budget, counts at two thresholds, maximum, and the phase it fell in.
- **Evidence:** #1719: count unchanged, maximum 31 times lower. #1728: count up, 100 ms tasks down 14.5 to 10.5. The docs site uses the best single figure, *time beyond 50 ms summed* (#1860: 44 to 12 ms).
- **Confidence:** High.
- **Swift:** hitch time (ms beyond the frame duration) per second, plus the longest main-thread interval, split into streaming-following, streaming-held, scrolling, opening and turn end.

### J7. Compare only within one interleaved session. Treat single-digit percentages as unproven.
- **Evidence:** the *same commit* (`11110a8f5`), same journey and size, gave a median of **36** long tasks as the baseline of one local report and **86.5** in the next (`$R/threadplane-rc2-viewport`, `-windowed`). #1728 ended at 8.14 s and #1732 started from 6.05 s for nominally the same build. So PR numbers cannot be chained.
- **Confidence:** High.
- **Swift:** alternate A and B, at least six pairs, publish each pair, record load, thermal state, low-power mode and display rate. This Mac is shared and has reached load averages in the hundreds [b4].

### J8. The workload matrix is journey x size x content x phase.
- **Evidence:** at 1,000 messages following showed no long tasks; at 10,000 about 90 (0.3.7, `BENCH/docs/stock037-native-findings-20261106.md`). Two journeys: following, and *reading history while a reply streams*, usually the worse. Threadplane's timed history is uniform 512-byte prose: no code, tables or tools, and it says so.
- **Confidence:** High.
- **Swift:** seeded fixture with prose, code, tables, tool-heavy turns and one huge reply, at 20, 200, 2,000 and an extreme. 10,000 is a stress case; nobody established real lengths. Get b4app's from the local database, as counts only.

### J9. Test the frames between, with small chunks.
- **Evidence:** whole-text fixtures hid #751 (one fixture even encoded the bug), #663, #730 and #1062. Chunk invariance compares only *finished* trees. Even their table sweep asserts merely "never more than one table"; do not copy it as the model.
- **Confidence:** High.
- **Swift:** feed 1 to 8 characters and assert the whole visible shape at each step (kinds, ids, no raw delimiter), with a negative control that proves the assertion can fail.

### J10. A control run and an idle window.
- **Evidence:** `libs/answer-ui/e2e/transcript.ts` (841 lines): built apps, recorded replies at 12 characters per 60 ms, main-thread ms *per event*, `--control` ("the cost of the transcript alone"), 10 s idle, reload time, teardown. Not in CI; no results were committed.
- **Confidence:** High as a method. The best single thing to port.
- **Swift:** extend `TabFrameProbe` (Release harness, real model, fake relay [b4]) with a streaming scenario and an idle window; add a Mac host. b4app's tick test times the wrong form (no card), in debug, and leaves the run-loop turn out [b4].

### J11. The probe must be cheaper than what it probes. Validate it with injected faults, then stop building it.
- **Evidence:** a progress poll read the whole message array and defeated the lazy rows it observed (BENCH `cd93934`). `BENCH` injected a stall, a dropped delta and a leak: its best idea. Then about a month of trace and provenance tooling ended with `FPS: null` in every report.
- **Confidence:** High.
- **Swift:** signposts and a display link are supported, cheap signals, so do not infer frame rates from traces. Fixed buffers, no per-tick logging.

### J12. Test the artefact you ship.
- **Evidence:** styles vanished only in production builds (#375); empty bubbles in the first npm release (#163).
- **Confidence:** High.
- **Swift:** Release configuration, the Mac's card form, a real device for ProMotion and thermal behaviour. A release `swift test` cannot run in b4app [b4], so a harness app is needed.

### J13. A flaky test may be a product bug, or two. Sort failures by signature before patching.
- **Evidence:** a test helper that scrolled first (`showLatest`; #1945) hid the 44 px shift fixed later the same day in #1955. Of seven queue failures behind #1785, six were a test sequence and one a real library bug.
- **Confidence:** High.
- **Swift:** treat added waits, "tap again" and "scroll first" steps in the iPhone and card tests as leads to look at, not as conclusions.

### J14. Create the budget before the reduction, on a minimal consumer, lower it in the same change, and leave headroom.
- **Evidence:** 872 kB to 2.03 MB went by before the gate (#1690); then 1,625,226 to 471,287 bytes in a day. Budgets without an owner were simply raised (#776, #821, #1679). With 67 bytes spare, features had to golf CSS for changes gzip hid (#1930).
- **Confidence:** High for the method; bundle bytes themselves do not transfer.
- **Swift:** budgets worth having: projections per event, tick cost, open time, idle CPU, footprint.

### J15. A captured recording proves nothing until it fails on the old code.
- **Evidence:** #218's 1,213-event fixture never reproduced its bug; #751's replay did, byte for byte.
- **Confidence:** High.
- **Swift:** run new regression fixtures against the parent commit once, and say so in the gate record.

### J16. Put an optional counter in the code, instead of patching the platform.
- **Evidence:** `ProjectionWork {visits, nodes, arrays, definitions}` passed to `createProjection(work?)` separates "looked at" from "allocated". Patching 19 array methods misses plain loops.
- **Confidence:** High.
- **Swift:** `inout Work?` or an injected counter in parser, projection and card; available in a Release harness, unlike `#if DEBUG` counters.

### J17. Test the skip with the real row and every optional input filled in.
- **Evidence:** React's skip test uses a custom row renderer; the shipped row has the hole in B6.
- **Confidence:** High.
- **Swift:** fixture rows with agents, tasks, plan, failure, code, and a selected and opened state.

### J18. Measure scroll in pixels and milliseconds, sampled *during* the stream.
- **Evidence:** before #1790 every run still *finished* at 0 px, so a final-position test passed with the bug present. Useful definitions: follow gap (fail above 2 px), reading drift (1 px in the suite, 2 px in the harness), wheel response.
- **Confidence:** High.
- **Swift:** sample `ScrollGeometry` or a marker row's frame per display-link tick; in window coordinates, not only the offset, since the offset can stand still while content moves [b4].

---

## 11. Telemetry and instrumentation

**State of the art there:** none of Threadplane's channels collects render time, first drawn token, hitches or scroll jumps from users. Only the *shape* of what follows transfers. b4app's README says "There is no telemetry"; local measurement is compatible with that, upload is not without an owner decision [b4].

### K1. Keep channels apart: local diagnostics, developer profiling, consented aggregates, offline benchmarks.
- **Evidence:** the content-free SDK events are clean because they have one contract; the install collector beside them, which sends git name and email by default, is the caution. **Confidence:** High.
- **Swift:** signposts and counters (always on, local); a small in-app summary in Diagnostics and `doctor --json`; benchmarks by hand; nothing uploaded by default.

### K2. Make content impossible, not discouraged: a closed list of names, enums and bounded numbers.
- **Evidence:** `parseTelemetryEvent` (nine properties, labels up to 128 characters, no error text), applied in the Node client and at ingest. A gap not to copy: the *browser* path never calls it. **Confidence:** High.
- **Swift:** a struct of numbers and enums with no `String` field, so the compiler enforces it.

### K3. Turn the promise into a test, with a positive control.
- **Evidence:** the silence test; bundle checks that a marker is absent in production *and present* in development. **Confidence:** High.

### K4. Instrumentation must not hurt what it measures, and must live outside the state it observes.
- **Evidence:** lifecycle stamps "are kept apart from the snapshot, so they cause no transcript render" (#1651); sinks may fail or be slow. Instrumentation also had a start-up cost: 15 kB in the eager chunk of some apps. **Confidence:** High.
- **Swift:** `OSSignposter` intervals plus an unobserved ring buffer; never an `@Observable` property read by a transcript view.

### K5. Stamp the moments you already pass through, per turn, on a monotonic clock.
- **Evidence:** `streamStartedAt` and `inputSubmittedAt` exist, but once per session, on the wall clock, in two objects nobody subtracts; so no time to first token exists. **Confidence:** High.
- **Swift:** per turn: send pressed, accepted, first delta received, first character shown, last delta, last shown, settled. `ContinuousClock`. Keep *received* and *shown* apart, since the reveal is late on purpose. Part of the runtime's wait is already derivable from stored turn and item times [b4].

### K6. Measure from the user's moment.
- **Evidence:** the best metric there: from the token that opens a block to its first usable frame. **Confidence:** Medium.
- **Swift:** send to first visible word; click on a thread to rows committed; wheel to movement; last token to settled layout.

### K7. Record duration as well as start, and cause as well as effect.
- **Evidence:** the DevTools report says which event changed which fields, names only, but has no duration. **Confidence:** Medium.
- **Swift:** signpost names per event kind, with item count as metadata.

### K8. Unknown is not zero, and zero samples is not health. Show the sample count beside every percentile.
- **Evidence:** `LG/reasoning-timing.ts`; the site's p75 vitals are paired with a samples chart; every row of a weekly report was once "Unavailable" (#1109). **Confidence:** High.
- **Swift:** one owner means small samples: show count, median, worst and date, not p95 alone.

### K9. Include stops, failures and hangs. Label them.
- **Evidence:** LangGraph sends no ending for a stopped run, AG-UI calls it a normal end (`session-instruments.ts:313-324`; `create-session.ts:1830`). **Confidence:** High (re-read).
- **Swift:** an outcome enum on the per-turn record, written also on cancel and on app termination where possible.

### K10. Sample whole turns, never single events; exclude tests, fakes and automation.
- **Evidence:** a per-event dice roll keeps a start and drops its end; scripted runs do reach the main channel unlabelled. **Confidence:** High.
- **Swift:** no sampling is needed locally; tag flavour, Release or Debug, Reduce Motion and platform.

### K11. Give every inspector limits, and say what was left out.
- **Evidence:** React's debug panel: 32 KiB, depth 6, 200 entries. Angular's prints the whole state unbounded, so the tool can become the slow thing. **Confidence:** High.

### K12. Gate leaks and lifecycle; only warn on time.
- **Evidence:** `libs/answer-ui/BENCHMARK.md`: targets of 100 ms input p95 and 250 ms restore p95 only warn; timers, frames, workers and correctness fail CI. **Confidence:** High.
- **Swift:** the platform adds what the web lacked: MetricKit hang and hitch reports on iOS (check what macOS delivers), Instruments' Animation Hitches and SwiftUI templates, XCTest hitch metrics.

---

## 12. Process

- **L1. Expect stacked causes; verify the symptom, not only the cause you fixed.** Streaming jank took about seven fixes in early May, each revealing the next. *High.*
- **L2. Start from a count or a trace.** The fixes that lasted began with one (37 scrolls, 48 against 35 pipes, 50 million visits); the discarded ones began from a theory (#107, #246, #743). *High.* **Swift:** b4app's hot-spot lists are mostly inferred. Confirm each before fixing it.
- **L3. Keep the results beside the code.** The reasons for the four windowing prototypes were called "not recorded" by two of the ten reports, because they sit in a folder outside the repository. *High.* **Swift:** gate records in `docs/verification/`.
- **L4. State what a number does not mean, and report what got worse.** Their PRs separate counts from timing and decline claims on a busy host. *High.*
- **L5. Two hand-kept copies drift.** 150 against 32 px; late growth fixed 2.5 months apart. Sharing the *decision* (#1920) worked better than aligning looks. *High.* **Swift:** one pure rule plus per-platform numbers, as `SidebarMetrics` and `MarkMetrics` do.
- **L6. Reproduce the reported cause.** #711's was wrong. *High.*
- **L7. "Out of scope" ages badly.** Following was scoped as small (#250) and then needed #1415, #1435, #1460, #1790, #1955 and #1966. *High.*
- **L8. Record rejected options with the evidence that would reopen them** (E6). *High.*
- **L9. Unchecked documents rot.** The design guide's radii, fonts and shimmer were stale within two months, while token *use*, which a test scans, held. *High.*
- **L10. Look at main after stacked merges.** A squash landing silently undid 49 files (#1567). *Medium.*

---

## 13. What did NOT work or was undone

| Idea | Lived | Why it failed | Replaced by |
|---|---|---|---|
| Smooth scroll per update (#32) | 25 days | overlapping animations, 33 of 37 calls | one direct write (#172) |
| Scroll on every new message (#34) | 7 months | moved people who were reading | own actions only (#1435) |
| Second, append-only renderer for streaming (#107) | 22 days | froze when text shrank; two renderers for one text | reparse per frame, then incremental parser |
| Full reparse per frame (#186) | 2 days | correct but a stopgap | incremental parser (#193) |
| Throttling message text (#107) | 23 days | collapsed visible streaming | none for messages, then opt-in pacing |
| Merging by text prefix (#191) | 2 months | lost characters | declared event kind (#751) |
| Matching messages by content to keep ids (#176) | weeks | equal texts collide | ids |
| "Quiet for 600 ms means finished" (#743) | 12 days | silence is not completion | explicit phase (#803) |
| Skeleton over the whole bubble (#246) | hours | placeholder not where the content lands | fallback per element with a latch |
| Second progressive UI renderer (#297) | 3 days as the active path; code removed months later | nested children empty in two releases; tests used fake types | the one proven renderer (#371) |
| Per-row signals read in shared templates (#1480) | 14.5 hours | every row enrolled in the parent | per-row owners (#1488) |
| Checkpoint marker, avatars, progress shimmer | weeks to months | undiscoverable or noisy | removed, or a breathing dot |
| Keeping all rows and skipping offscreen paint | hours | more long tasks, slower start | windowing |
| Measuring everything first, or in the background | hours each | 2.6 s start-up; doubled busy time | on-demand measuring |
| Browser FPS from traces (`BENCH`) | about a month | never qualified | task durations and counts |
| Raising a size budget when it fails | three times | hid a doubling | gate on a minimal app |

**Built and not adopted:** Fenwick heights, sparse corrections, paged transcript storage, incremental terminal frames (branches of 12-20); coalesced follow writes (a local prototype, no proven gain).

**Shipped but still wrong there; do not copy:** Angular's 150 px pin after real upward input; tool arguments reread whole; every assistant row subscribed to the tool list; React's whole-tree redraw of the live message; the row-skip hole with sub-agents; parser errors that propagate; live links to unfinished addresses; tool-group disclosure lost on recycling; default transcripts mounting every row.

---

## 14. Where the reports disagree, checked against commits and code

| Question | Answer |
|---|---|
| Is 5,124 to 98 ms the combined effect of four PRs, or of #1719? | **#1719 alone.** Its body reports both figures (three runs per build on 0.4.0-rc.1) before the others merged, and adds "Angular row work is separate". `CHANGELOG.md:333` lists four PRs beside the number, which misled two reports (`tp-angular-transcript`, `tp-history-sweep`). It is *completion* time, not cost per token. |
| Did the quadratic merge "come back", or was it never fixed? | **Both, for different readers.** The neutral reducer had `findIndex` and an array copy per message from its first version (`bf48ca566`, 09-21), before #1431 repaired only the old Angular bridge (11-01). #1685 (11-21) moved Angular onto the unrepaired one and deleted three guards. For Angular users it was a regression; in the code it was a second copy. |
| Does any upward scroll unpin? | **React: yes** (over 1 px, except when the end has suddenly moved more than 32 px away). **Angular: no.** `#syncPin` sets `pinned` from the 150 px distance even after a confirmed wheel. `tp-history-sweep` rule 2 ("unpins at once") is wrong for Angular. |
| Does following exit early near the end? | **No**, in neither framework. Under 1 px only sets the pin; the write still happens. |
| Why were the windowing prototypes dropped, and was windowing timed? | Reasons and paired numbers exist in the owner's local reports (G3), not in commits or the repository. The final comparison exists too, but **0 of 6 pairs passed its own idle criteria**. "Unproven" is too harsh; "proven" is too strong. |
| Are blocks keyed by id or by position? | **Both occur.** #663 moved from object identity to *index* in Angular chat; React and neutral Angular use `type:id`. The common rule is "never object identity". |
| Is Threadplane's conclusion a full reparse per frame? | **No.** That lasted two days. There were four designs: `marked` output, append-only writer, reparse per frame, incremental tree. |
| Was the 16 ms throttle removed in May? | Only for messages (`2a1c56319`). State values kept it until #1685. `agent.fn.ts:369-377` before that commit shows both. |
| Was 982 events to 9 updates an effect of frame batching? | **No**, of stable identity stopping re-evaluation; batching took 9 to 1. |
| Is per-token cost independent of thread length? | Only for LangGraph with measured history. The default Angular transcript still copies the reference array per publication; React and AG-UI do several O(n) passes. |
| Is one `memo` enough in React? | Mostly, with the sub-agent hole (B6) and no skipping inside the live message (B11). |
| When did reasoning's "first step only" rule arrive? | #1966 (`f210dda96`). `a3188f89a` is its pre-squash branch commit. |
| How many array methods does the work probe patch? | 18 named plus the iterator, 19 entries. |

**Hashes on main** for commits the reports cite by branch hash: #172 `b3239a836` (not `a0b028609`), #175 `b2bface0f` (not `4dde81f74`), #177 `6dba86724` (not `b9981f3ee`), #186 `10fa1fa09` (not `9da6ba927`), #191 `2a1c56319` (not `cccd8444a`), #193 `9c976aff0` (not `2e427767d`), #1785 `f44df101b` (not `40b2b5641`). The four windowing prototypes and `dcfe7d942` were squashed into #1766.

---

## 15. Web-only lessons that do not transfer

| Threadplane work | Why not | What is left of it |
|---|---|---|
| Initial JS budgets, lazy chunks, telemetry in the eager chunk | no download before first paint | launch time and size are separate topics; "gate before you optimise" (J14) |
| `content-visibility`, `overflow-anchor`, intrinsic size hints | browser features | the *findings* about estimates and anchors (G3, G5) |
| ResizeObserver delivery loops | a DOM contract | "no layout change inside a layout callback" (F10) |
| Wheel event ordering, passive listeners, `preventDefault` settlement, `setTimeout 0` | exists because the compositor scrolls before script knows | native scroll phases replace the whole state machine (F3) |
| `visualViewport`, `dvh`, pinch-zoom guards | iOS Safari | the caret stays visible; the field height cap (F16) |
| Angular consumers, `@let`, embedded views, OnPush; React `memo`, StrictMode, context identity | framework rules | "know your framework's unit of invalidation" (B3), relearned for Observation and `body` |
| `Object.freeze`, WeakMap certificates, lazy getters for a public array | JavaScript has no value types and must defend a public API | value semantics plus revision numbers (B2) |
| Prerender guards, hydration, style tree-shaking, CSS layers, bundler constant folding | web build pipeline | test the Release build (J12) |
| Patching `Array.prototype` to count work | impossible and undesirable in Swift | injected counters (J16) |
| Long-task API, second animation frame as "paint" | proxies for signals Apple platforms expose | signposts, display links, hitch metrics (K12) |
| Flex-basis rounding at multi-million-pixel heights | browser layout units | none; b4app's window keeps heights small |
| Workers per interactive block | sandboxing model programs in a page | suspend what is off screen (E7) |
| Trust rules for HTML and entity-encoded URLs | HTML injection | an allow-list of link schemes, which b4app has [b4] |
| Install-time collection, sampling at scale, PostHog dashboards | a public library with many users | b4app has one owner; only the event *shape* is useful |
| 10,000-message numbers as targets | headless Chromium with eager DOM rows | use the ratios and the method, not the milliseconds |

**The reverse, native costs that Threadplane cannot teach:** whole-window redraw for each SwiftUI animation frame (D-419); `Text` with `.textSelection` over 150 eager rows; `AttributedString(markdown:)` per tick; main-actor decoding by default isolation; `Observation`'s deep equality on large values; `String.count`; WindowServer cost of continuous layers; ProMotion.

---

## 16. First reading for b4app

From the `b4-*.md` reports; every cost is unmeasured unless a number is given. A starting point, not the plan.

**Already in place:** text isolated from `ThreadDetail` (B1); conservative parse with an open-line projection (D1); frozen code chunks (D3); instant follow, own-send re-pin, floating pill, dock as an inset (F1, F4, F8, F2); folds outside rows (G6); pager stepping (G8); endless marks in Core Animation (I2); CPU-time growth tests (D2).

**Gaps, roughly by value:**

1. **Correctness: the window slides under a held reader**, and opening a line on a 12-row page can remove it (G5).
2. **Tool and turn events re-project the whole thread on the main actor**, twice on the Mac while a turn runs (A7, B5, C1, C2).
3. **Live command output** goes through `detail`, the database and the hub whole, four times a second (C6, E2).
4. **B4 replies bypass the streaming path**: whole rereads and whole reparses, in steps of 200 ms or more (A1, C4).
5. **Opening a thread**: whole read, repeated JSON passes on the main actor, up to 150 rows parsed and laid out in one go, parse cache dropped on switching (A8, D10, G8).
6. **Open tables and long paragraphs** are rebuilt whole per tick (D2, D3).
7. **The first scroll tick reprojects the thread** (B3, B6).
8. **The reveal clock** is not aligned to the display, and turn end can cut its drain (E1, E4).
9. **Measurement**: counts per tool event and turn end (J1), a Release streaming probe with idle window (J10), signposts and a per-turn local record (K4, K5).

Items 1 and 2 can begin without new infrastructure. The first counters and signposts should land *before* 2 to 8 are changed, so each gets a before-and-after (L2, J5).

## 17. What could not be established

- Any frame rate or dropped-frame figure for Threadplane; any parser timing for PM 0.5.9 or later; any timing for tool-delta cost (B5).
- The distribution of real thread lengths, in either product.
- Touch scrolling, keyboard changes and spoken VoiceOver on physical devices.
- Whether today's `LazyVStack` or `List` still shows D-237's fault; whether SwiftUI has a per-tick floor cost set by the window; what MetricKit delivers on macOS. Each needs a small experiment.
- Pull request *discussions*: I read the bodies of #1431, #1719, #1728, #1732 and #1735 only.
