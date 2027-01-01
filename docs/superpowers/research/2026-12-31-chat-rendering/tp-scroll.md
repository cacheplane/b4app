# threadplane: scroll behaviour, stick-to-bottom, reader position and focus

Read-only study of `/Users/blove/repos/angular-agent-framework` at `ae616351a` (2026-12-31, 0.5.0-rc.9). Nothing was built, run or changed, so behaviour described here comes from code, tests, specs and commit messages, not from observation. Items marked **(inference)** are my reading. Line numbers are from that HEAD. A second reader checked the report on 2026-12-31 and corrected it in place; see "Verification" and "Missed by the first pass" at the end. The second section holds the timing evidence the first pass did not find.

Path shorthand:

- `NG/` = `libs/angular/chat/src/lib/compositions/chat/`
- `RX/` = `libs/react/src/chat/`

## 0. The short version

The chat went through six models of "follow the end":

1. Always yank to the bottom (April 2026).
2. Smooth-scroll when near the bottom.
3. Instant write, with a 150 px pin and a "scroll to latest" bubble (May).
4. Follow layout growth, not message events (October to December).
5. Let the reader's input beat our own writes (late October to November).
6. Treat *touching* the transcript, not only scrolling it, as a reason to stop (December).

Each step fixed something the previous model could not express. The rules now in force:

- Follow with an instant, idempotent write. Never animate per token. (The write is not skipped when already at the end; about three in four were measured to move nothing, see M1.)
- Follow only while the reader is at the end, and never while they are using something in the transcript.
- The reader's own turn always returns them to the end. Somebody else's content never does.
- The way back floats and takes no layout space.
- Focus lost because a control removed itself continues in the composer.

## 1. How it works today

### 1.1 Two implementations, one behaviour

| | Angular | React |
|---|---|---|
| Owner | `NG/chat.component.ts` (2,148 lines) | `RX/message-list.tsx` |
| Pin distance | 150 px, strict `<` (L187-194) | 32 px (`PIN_THRESHOLD`, L272) |
| Unpin signal | Scroll position, plus wheel intent and a programmatic-scroll counter | Movement toward older content only (L1221-1245) |
| Content growth | Signal effect (L1316-1348) plus ResizeObserver on list, activity and interrupt regions (L1350-1381) | One ResizeObserver on content and viewport (L1246-1260), plus a layout effect (L1261-1305) |
| Viewport shrink | Followed only if the reader was within **2 px** of the previous visible end | Followed whenever pinned |
| Bubble | `chat-scroll-bubble`, in the footer wrapper | `RX/scroll-bubble.tsx`, in a zero-height sticky wrapper |
| Bubble focus | Composer, only on keyboard activation | Transcript region |
| In-use tracking | `NG/transcript-use.ts` | `RX/internal/transcript-use.ts` (same but for one comment word) |

### 1.2 Data flow for one streamed token (Angular)

1. The agent's messages signal changes. The transcript reconciles only the tail when nothing else changed; the live answer lives in its own `responseRow` container (`NG/chat-transcript.component.ts`).
2. The auto-scroll effect runs (L1316-1348). Its comment says it "fires on every signal update during streaming" and so must be cheap and idempotent.
3. It decides whether to re-pin: transcript replaced, last message is the user's, or a new user message during a run. Otherwise it leaves the pin alone.
4. `#followIfPinned` (L1510-1539) exits early if:
   - the transcript is in use (it then only recomputes `pinned` as "less than 33 px below"),
   - the reader is not pinned,
   - or an upward wheel is not yet settled (the follow is deferred, not dropped).
   Being less than 1 px from the end is **not** an exit: that check only sets `pinned` (no scroll event will come to say so), and the write still happens. React's `follow` (`RX/message-list.tsx` L1015-1028) is the same.
5. Otherwise it increments the programmatic counter, writes `scrollTop = scrollHeight`, records it, and decrements on the next frame.
6. If the row's height changes later (image, font, disclosure, Markdown laid out late), the ResizeObserver runs the same function.

### 1.3 Deciding that the reader left

- `onScroll` (L1441-1459) handles only events whose target is the scroller itself.
- While the counter is above zero the event is ignored **unless** a settled, uncancelled upward *wheel* was recorded and the position is above where that wheel began. An upward move by touch momentum, keyboard or scrollbar inside the guard is dropped (L1445-1449).
- A pinned view whose `scrollTop` dropped while the end is now far below is "content shrank, then grew", not a reader leaving, so it follows.
- The passive wheel listener (L1262-1314) records an upward wheel as intent *before* a scroll event exists. It ignores pinch zoom (`ctrlKey`), prevented events, and nested scrollers that can still move up. It settles in a `setTimeout 0` task, since microtasks can run before later bubbling listeners.
- `libs/example-layouts/src/lib/example-transcript.directive.ts` is a third, 55-line Angular copy of the React rule (32 px, direction test, no guard), added in #1460. The main Angular chat never adopted it.
- React needs none of that. It unpins only on `scrollTop < min(last, max) - 1`, so a late event from its own downward write can never look like a reader leaving. **(inference)** This is the better design; the direction test makes the guard unnecessary. It still needs one exception, also in React: when pinned and the end is more than 32 px beyond the last position, a drop in `scrollTop` is content that shrank and then grew, and is followed (L1227-1233).

### 1.4 "In use" (`transcript-use.ts`, 100 lines)

Following stops while the person is doing something in the transcript that is not scrolling:

- a press anywhere in the transcript,
- the control they last pressed or focused (anything with `tabIndex >= 0`),
- text selected there.

It ends when they scroll themselves to the end, press the bubble, or send. Details that were clearly learned the hard way:

- Safari does not focus a pressed button, so the pressed control is remembered separately.
- `pointercancel` means a touch became a scroll.
- Reaching the end counts only if the *person* scrolled. Browsers also scroll for focus and anchoring.
- `runStarts()` releases a button or link that has done its job, but keeps a field, slider, press or selection.
- A press on the transcript itself is treated as its scrollbar.

### 1.5 Runs

- **Start** (L1221-1260): if the last message is the user's, re-pin and follow.
- **End**: follow once more on the next frame, because action buttons render on idle and would land below the fold. Announce "Response complete." or "Response stopped." politely. Streaming text is not announced token by token.

### 1.6 Focus

- `focusLost` (L164-167) = no active element, body, or a disconnected one.
- `onFocusMovedAway` (L152-162) waits one task and checks `isConnected`, because browsers dispatch `focusout` *during* removal.
- `#continueInComposer` (L1560-1575) moves focus only if it was actually lost.
- Angular: pointer presses on the bubble leave focus alone; focusing the composer would raise a touch keyboard over the content. React always focuses the transcript region after the press (`RX/chat.tsx` L690-700).
- Regenerate, edit, version switch, approval and close each hand focus somewhere defined (L1097-1139, L1925-1935, L1994-2080).
- The scroll region is `role="region" tabindex="0"` named "Conversation" (L341-342), so a long reply with no links can be scrolled by keyboard.

### 1.7 Windowed history (experimental, opt-in)

`NG/measured-history.ts` (704 lines), enabled by `ɵprovideMeasuredHistory()`. **The default chat mounts the full transcript** (stated in `examples/chat/angular/measured-history/README.md:26`).

- Mounts one viewport of overscan either side, by binary search over prefix sums (L43-60).
- Up to 32 rows mount in full. Longer histories start with the last 16 (L294-341), never the whole thread.
- Only visited rows are measured. Others use an estimate scaled by character count from a sampled row of the same role (default 100 px, L73-80).
- Heights are cached by message *object identity* and previous role, for at most 3 widths (L87-102, L507-517).
- It turns browser anchoring off (`overflow-anchor: none`, L188-201) and corrects the position itself: keep the first visible row's offset, act only above 0.5 px, and only if `scrollTop` still equals the value the anchor was taken at (L591-616).
- It never evicts the focused row or an open editor (L472-500). Disclosure state is kept by message, not by view (L454-470).
- The live answer is outside the window, so its growth never remeasures history (L149-174).
- It never mounts inside a ResizeObserver delivery (L136-147).

### 1.8 Navigation

`NG/chat-navigation.directive.ts`: `scrollToMessage(id, {focus?})` returns `scrolled`, `not-found`, `superseded` or `unavailable`. The newest request wins. It centres the hit but keeps the beginning of an oversized row visible, and moves only the conversation's own scroller.

## 2. History

| Date | Commit / PR | What changed | Lesson |
|---|---|---|---|
| 2026-04-06 | `e3ac24a58` #27 | `setTimeout` then jump to the bottom on every message count or loading change | Unconditional following fights the reader |
| 2026-04-06 | `31ecda260` #32 | `requestAnimationFrame` + `scrollTo({behavior:'smooth'})`, only within 150 px | Conditional following is right; animation per update is not |
| 2026-04-06 | `520c27dc7` #34 | Any new message force-scrolls; refocus input after send | "New message" is the wrong trigger. Reversed seven months later by #1435 |
| 2026-05-01 | `b3239a836` #172 | Profiled: **37 `scrollTo` calls in 2.87 s, 33 of them smooth**. Replaced with a direct write: **0 calls, 1 write** for the same prompt | Overlapping smooth scrolls queue and interrupt each other. Measure before restyling |
| 2026-05-11 | `d6cfe9d00` #250 | Pin state, bubble, post-stream scroll, composer cap `min(40vh, 320px)`. A boolean "our scroll" flag raced: a stale frame cleared it during a newer scroll. Became a counter (inside the same PR; the boolean came from the spec and never shipped) | Overlapping asynchronous windows need a count or, better, no window |
| 2026-05-19 | `85e086394` #461 | Hide the floor typing indicator while the answer streams | One working signal at a time; two indicators move the tail |
| 2026-09-05 | `f98247a8c` #1030 (`60eb90ca4`, `76096bc7e`, `947bd3797`) | Replay seek: the last scroll landed before tool views rendered, leaving the newest content about **700 px** below the fold. Fixed in the stage example only, by reaching into the chat's private scroller; the library's part was #1045 | Data settled is not layout settled |
| 2026-09-06 | `d30fd1ea1` #1045 | Public `scrollToBottom()` | Hosts that change layout need a supported way to ask |
| 2026-09-30 | `11ae9b11f` | React list with pinning | Second implementation, chose 32 px |
| 2026-10-01 | `198d98829` #1208 | Follow late height growth with a ResizeObserver | Follow size, not messages |
| 2026-10-01 | `97a06e69a` #1209 | Also observe the viewport | The end moves when the viewport shrinks too |
| 2026-10-08 | `2e630857b` #1287 | Angular observes activity and interrupt regions | Everything in the scroll content counts |
| 2026-10-31 | `a11b2225f` #1415 | An upward wheel could be swallowed by the "our scroll" guard while it was live. Added wheel intent and a real-wheel browser test | A guard timed in frames is on for part of every streamed second. How much is not stated: the code comment gives about 12 writes a second, so roughly a fifth of the time at 60 Hz, more with several triggers **(inference)** |
| 2026-11-02 | `db88560ba` #1435 | Rubric evaluation in three browsers. A reply arriving no longer moves a scrolled-up reader; own turn, retry and replaced transcript do. Focus continues in the composer | Whose action was it? decides, not what arrived |
| 2026-11-06 | `b8023da76` #1460 | iOS Safari keyboard and visual viewport. React unpins only on movement toward older content | A scroll event can arrive after the next chunk; compare direction, not distance |
| 2026-11-08 | `fb930b41b` #1484 | React ScrollBubble and controls | |
| 2026-12-13 to 15 | `b750a0436` #1766 | Measured history and message navigation, after four prototypes (2.1) | |
| 2026-12-15 | `f44df101b` #1785 | WebKit "ResizeObserver loop completed with undelivered notifications"; extend the window next frame | Do not change layout inside a layout callback |
| 2026-12-16 | `5da85f71b` #1790 | Angular follows late answer growth, only while pinned. The local report measured the largest sampled follow gap falling from **117 to 1 px** (full) and **78 to 1 px** (measured), and 231 to 0 px in a burst | The same bug React fixed 2.5 months earlier: parity drifts |
| 2026-12-22 | `4dc200ce9`/`6773ceafb` #1895 | Skip scroll and focus work in prerender | |
| 2026-12-25 | `1347fa5d4` #1955 | React's bubble had its own row: appearing resized the transcript by **44 px plus the row gap**, moving content under the pointer so clicks could miss. End-to-end tests had a `showLatest` workaround. Now floats | A control that depends on scroll must not change scroll geometry. A test workaround was hiding a product bug |
| 2026-12-26 | `f210dda96` #1966 | In-use tracking, shrink-then-grow, viewport rule, focus after Regenerate/Retry, row identity | "At the end" does not mean "not busy" |
| 2026-12-29 | `09bfe6bc9` #2009 | Shared immutable rows, tail-only checks for measured history | Cost must depend on the window, not the transcript |

### 2.1 The four measured-history prototypes (all 2026-12-13)

1. `11ec3853f`: CSS `content-visibility: auto` with measured intrinsic sizes. All rows stayed mounted; the browser skipped offscreen layout. Required a full remeasure at each new width. Dropped: it shortened the longest stall but produced *more* long tasks and a slower start (M1).
2. `31288bfdf`: a real window with prefix sums, but it **mounted and measured the whole transcript first**, on every history change and width change.
3. `a5b414198`: mount only the tail, then measure the rest in the background in an offscreen probe box, at most 24 rows or **4 ms** per task.
4. `732279e48`: no background measuring at all. Measure visited rows, estimate the rest, cache by width. This is what shipped.

The commit messages give no reason for each replacement and no numbers, but the owner's local reports give both. They are summarised in M1 below. Each step removed work proportional to the transcript.

The shipped squash also changed what survives eviction: `dcfe7d942` stopped keeping expanded rows mounted and began storing their disclosure state instead, and `a703b28db` added restoring the reader's row across edits to history.

## 3. Performance techniques

| Technique | Problem | Effect stated |
|---|---|---|
| Instant write instead of smooth scroll | Queued, interrupted animations | 37 calls to 0 calls and 1 write (#172) |
| ~~Early exit when under 1 px from the end~~ (does not exist, see 1.2) | Redundant writes | An unmerged prototype cut writes from 274 to 75 over 199 deltas with the same 69 position changes (M1) |
| Follow from size observation | Missed growth; follows with no growth | About 700 px miss in the replay case (#1030) |
| Live answer in its own container | Token updates touching history | `CHANGELOG.md` L333 (#1719, #1728, #1732, #1735 together): median completion 5,124 to 98 ms at 10,000 messages and 200 deltas. That total includes batching in the LangGraph session, not this alone |
| Tail-only reconciliation, immutable rows | Per-token work proportional to transcript | Test: 200 deltas over 10,000 rows, 0 reads of the public array, fewer than 128 history reads per delta (`NG/measured-history.spec.ts`) |
| Windowing with overscan | Mounted row count | Browser test: fewer than 40 mounted of 240 to 480 rows. Local timing at 10,000 messages: startup 2,617 to 115 ms, layout 2,485 to 83 ms (M1) |
| Tail-first mount | Opening long threads | Unit test: at most 32 of 500 rows |
| Three-width height cache | Resize and divider drags | Test: returning to a cached width takes 0 new measurements |
| Estimates by role and text length | Scrollbar jumps, wrong windows | Not stated |
| Per-row estimate correction with an anchor | Drift when real heights replace estimates | Drift at most 1 px in browser tests |
| Passive, capture listeners | Blocking scroll | Not stated |

The repository holds **no published frame-time, memory or open-time number** for measured history; the owner's local reports do (M1). The README says: "This is a correctness suite. Timing comparisons belong in the benchmark harness." That harness is a separate repository, `/Users/blove/repos/chat-ui-bench`.

## 4. UX rules and the reason for each

1. **Follow only a reader at the end.** Arriving content never moves someone reading earlier text (#1435).
2. **Your own action takes you to the end**: send, edit-and-send, retry, regenerate, open a thread. Loading older history, switching a version or an id being renamed does not (`RX/message-list.tsx` L1261-1305).
3. **Using something counts as reading.** Dragging a slider, selecting text or opening a disclosure stops following, even at the end. A press on a disclosure keeps the button where it was (`examples/chat/native/e2e/message-list.spec.ts`).
4. **The way back appears only when it is worth a press**: more than 32 px below while the transcript is in use.
5. **The way back floats** over the composer or list end, 44 by 44 px, and changes no measurement.
6. **It says what is happening below**: three dots while running, an arrow when idle; "Scroll to latest, response in progress" or "Scroll to latest". Reduced motion and forced colours are handled. It adds no unread count.
7. **One working indicator.** The floor typing indicator shows only when pinned and nothing is streaming (L373-380).
8. **A taller composer does not move a reader slightly above the end** (Angular's 2 px rule, L1350-1381). React follows a viewport change whenever pinned, so a reader up to 32 px above the end is moved.
9. **Rows in use do not move in the DOM.** Reparenting ends a drag and drops focus, so they stay in place until released.
10. **Focus never falls to the page.** If the control disappeared, continue in the composer; if it did not, leave focus alone.
11. **Pointer and keyboard differ** (Angular). Only keyboard activation moves focus to the composer. React moves focus to the transcript for both.
12. **A refused action restores everything**: pin state and draft (L1994-2019).
13. **Reasoning opens by itself only for the first step.** From the second step it stays closed, because the earlier text sits below it and would move (`a3188f89a`, `chat-reasoning.component.ts`). A reader who opened it keeps it open.

## 5. Tests and measurement

- **Pure rule**: `pin-state.spec.ts` checks the 149/150 boundary.
- **Component, simulated geometry**: `chat-following.spec.ts` (532 lines) and `.spec.tsx` (684 lines): a 200 px viewport over 1,000 px content with stubbed observers and frames. Covers 32 versus 33 px, slider, selection, Safari press, touch cancel, long press, End key, shrink-then-grow, viewport 200 to 176 to 152, and that a row in use is never removed.
- **Frame control**: tests hold `requestAnimationFrame` callbacks and flush them, to reproduce an input landing inside the guard.
- **Real input**: `examples/chat/angular/e2e/scroll-interruption.spec.ts` sends a trusted wheel of -600 mid-stream and checks a history node stays visible through two more token advances and completion; zero retries. It calls itself a behaviour regression, "not a benchmark or frame measurement".
- **Held streams**: `examples/chat/native/e2e/*` releases server events one at a time, so "during streaming" is a state, not a race.
- **Three engines**: measured-history suite (655 lines) in Chromium, Firefox and WebKit, one worker, zero retries, run against both the full and windowed renderers. CI runs it in its own lane (`.github/workflows/ci.yml` L967-973).
- **Geometry invariants**: the bubble must not change `clientHeight`, `scrollHeight` or the composer's top (`cockpit/ag-ui/client-tools/react/e2e/client-tools.spec.ts`).
- **Manual**: `examples/chat/smoke/CHECKLIST.md` L35, L73-74 and L421 ("no visible flicker / layout shift").

**Not found**: any telemetry measuring layout shift, dropped frames, long tasks or anchor drift in *production*, or any CI gate on them. Lab measurement does exist: `libs/answer-ui/e2e/transcript.ts` counts long tasks and layout time while the two stock example chats stream, and `chat-ui-bench` measures follow gap, reading drift, long tasks and time to paint (M1, M2). The only layout-shift value I saw is the website's web-vitals field (`docs/gtm/taxonomy.md:84`).

## 6. Lessons (platform-neutral)

1. **Never animate a per-token follow.** Animate, at most, a one-off jump the reader asked for. (#32, undone by #172 with numbers.)
2. **Make following idempotent and cheap**: check the distance, exit if there is nothing to do. Threadplane has *not* done the second half; its own diagnostic found 205 of 274 follow writes redundant and the prototype that removes them is unmerged.
3. **Trigger on layout, not data.** Message events miss images, tool views, fonts and end-of-run buttons. (#1030, #1208, #1287, #1790.)
4. **Viewport and content are separate triggers.** Handle keyboard, composer and docked cards separately, with a much tighter "at the end" test for viewport changes. (#1209, #1966.)
5. **Judge the reader by direction, not distance.** A time-based "that was us" guard is on for part of every streamed second and eats real input that lands in it. (`a11b2225f`, #1460.)
6. **Ownership of the action decides whether to jump.** Mine: go to the end. Anyone else's: stay. (#34, reversed by #1435.)
7. **"At the end" is not "available to be moved".** Pressing, dragging, selecting and focusing must suspend following. (#1966.)
8. **The way back must not alter layout.** (#1955: 44 px shift, missed clicks.)
9. **Treat a test workaround as a bug report.** `showLatest` hid #1955.
10. **Keep the live answer out of the history's container**, but do not reparent a row someone is using. (`a3188f89a`.)
11. **If you window, own the anchor.** Record row, offset *and* the scroll position it was taken at; discard it if the reader has moved since. (`dcfe7d942`.)
12. **Do not measure the whole transcript**, even in the background. Estimate, measure what is visited, correct with an anchor. (Four prototypes, each timed: background probing doubled renderer busy time during streaming.)
13. **Do not change layout inside a layout callback.** (#1785.)
14. **Preserve state, not views.** Store disclosure state by message; keep only the focused row or editor alive.
15. **Define where focus goes for every control that can remove itself.** (#1435, #1966.)
16. **Open automatic disclosures only where nothing below them will move.**
17. **Write one rule and test it from both platforms.** Two copies drifted: 150 versus 32 px, and a fix 2.5 months late.
18. **"Out of scope" notes age badly.** The May spec needed "no new e2e suite" and "no special-casing" for iOS momentum. Later fixes needed real-wheel and WebKit tests (#1435, #1460, `a11b2225f`).
19. **Correctness tests are not performance evidence.** In commit messages the only before/after scroll measurement is from #172. The real evidence sits in local reports outside the repository, so it is invisible to anyone reading the code: record results where the code is.

### 6.1 Quick comparison with b4app

Read only in `Sources/WorkspaceUI/TranscriptView.swift` L185-425. I did not study b4app further or run it.

- b4app already has lessons 1, 4, 6 and 8: instant `scrollTo`, a separate container-height trigger (L249-256), own-send only (L295-299), and "Jump to latest" as an overlay (L259-273).
- It already isolates token following in a zero-size leaf (`StreamFollower`, L348-357), similar in purpose to the live-answer container.
- `follow` runs on every stream revision (L218, L340-343) with no distance check. Threadplane does the same and measured 75% of such writes as redundant, but removing them showed no proven speedup (M1). **(inference)** Worth measuring whether SwiftUI makes a `scrollTo` at the end free, given `.defaultScrollAnchor(.bottom, for: .sizeChanges)` also holds the end (lesson 2).
- `repinning` (L242-255) is a boolean cleared in a later task, the shape that raced in #250. **(inference)** Two viewport changes in quick succession could overlap; check whether a reader's scroll in that window is ignored (lesson 5).
- Holding is triggered by reading direction and by opened lines (`folds.hold()`). I did not see text selection or a focused control hold the view in the lines I read (lesson 7).
- It deliberately avoids a lazy stack because estimated heights with a pinned end went wrong (comment at L396-399), and bounds rows with `DenseTranscript.window`. This is the problem threadplane spent four prototypes on; its answer was explicit measuring plus its own anchor, not the platform's estimates.
- The button label is the same whether or not a reply is running (rule 6 in section 4).

## 7. Open problems and weak spots

1. **Different thresholds** (150 and 32 px) and mechanisms for one product behaviour.
2. **Within 150 px, Angular still counts the reader as at the end** once a wheel settles or by other input. A reader who moves up 100 px while a reply streams is pulled back by the next follow (read in code: `#syncPin` L1461-1468 sets `pinned` true, then `#followIfPinned` writes). The browser test wheels 600 px, so it does not cover this.
3. **Angular's intent detection is wheel-only.** Scroll events from touch momentum, keyboard and scrollbar that arrive inside the guard are ignored outright (L1449); a later event or follow decides. A finger still down suspends following through `transcript-use`, unless the browser has taken it over as a scroll (`pointercancel` releases it).
4. **Full transcripts mount every row by default.** Windowing remains experimental, with no published timing.
5. **Unmounted rows lose what is not explicitly stored.** The generative UI design notes that a block restarts from its defaults when its row returns (`docs/superpowers/specs/2026-12-22-generative-ui-design.md:311`).
6. **Outside windowed mode, position above the fold relies on browser scroll anchoring.** I found no fallback.
7. **Every follow reads and writes layout.** Confirmed by the owner's trace of the final follow: median 1.26 ms, 94% of it style and layout. Disabling that one call only moved the layout elsewhere (M1).
8. **No runtime signal** for jank, unwanted jumps or how often readers use the way back.
9. **No unread count and no saved position per thread** that I could find.
10. **Duplicated `transcript-use.ts`** can drift, as the pin rules did.
11. An orphaned docblock for `isPinned` sits above an unrelated function (`NG/chat.component.ts` L148-152).

## 8. Measurements worth copying or adding

None of these exist in threadplane's production telemetry or CI. Several do exist in the owner's separate harness (follow gap, reading drift, redundant writes, mounted rows, wheel response; see M1), which gives reference values.

- Scroll writes per second while streaming, and the share that moved nothing (#172's method).
- Distance from the end after each follow; anything over 1 px is a missed follow (#1030, #1790; the harness fails above 2 px).
- Displacement of the first visible row while the reader is *not* following; the budget is 1 px, the limit its browser suite uses.
- Time from upward input to following stopped (`a11b2225f`).
- Uses of the way back within a few seconds of an automatic jump, as a proxy for unwanted jumps.
- Rows mounted and rows re-evaluated per token, against transcript length.

## Verification

Method: read the cited code at `ae616351a` and the commits with `git show`. Nothing was built or run. Twelve claims were tested. Nine hold, some with a limit added; three were wrong in part. Two further statements were also wrong.

### Confirmed

1. **Animated follow caused jank; an instant write fixed it.** `b3239a836` states 37 `scrollTo` calls in 2.87 s, 33 smooth, then 0 calls and 1 write for the same prompt, checked against a live model. One prompt and one run each; no frame rate was given.
2. **Follow layout growth, not message events.** `f98247a8c` states about 700 px and the cause (the last scroll lands before the tool view, the A2UI surface and the interrupt panel render). Limit: that PR fixed only the stage example. The observers came in #1208 and #1209 (React), #1287 (Angular regions) and #1790 (Angular answer).
3. **Whose action decides.** `520c27dc7` scrolled on any count change. `db88560ba`'s message says a reply no longer moves a reader who scrolled up, and that own turn, a run on their prompt, a replaced transcript and regenerate re-pin. Current code: Angular L1326-1348, React L1278-1294. Difference: Angular re-pins whenever the count *falls* (`count < previousCount`), so switching to a shorter version can move the reader; React's rule excludes version switches **(inference for Angular, no test found)**.
4. **In use suspends following.** `transcript-use.ts` was added at 100 lines per framework in `f210dda96`, with specs of 532 and 684 lines. The two copies differ in one comment word.
5. **The bubble must not take layout space.** `1347fa5d4` states 44 px plus the row gap and that a click in progress could miss. Its diff deletes `showLatest` from one spec and the same steps, inline, from another. Limit: a standalone React `MessageList` still renders its control as a sibling.
6. **Viewport changes use a stricter test than content.** Angular only. L1371-1375 calls `isPinned(..., visible, 2)`, strict `<`, with the *previous* visible height. The spec at `chat-following.spec.ts` L383 holds a reader 100 px up while the area goes 200, 176, 152, 200. **(inference)** Part of the need comes from Angular's wide 150 px pin; a narrow pin needs the rule less.
7. **Per-token cost is bounded for measured history.** `measured-history.spec.ts` L18-79 checks 0 array reads and fewer than 128 history reads per delta over 10,000 rows. Limits: it uses one length, counts row reads rather than time, stubs all sizes, and covers only the experimental renderer. The local report found a median of 5 reads per delta following and 13 reading, with maxima of 34 and 106.
8. **Focus continuity.** `onFocusMovedAway` and `continueInComposer` first appear in `db88560ba`; `focusLost` and the Regenerate case in `f210dda96`. It waits one task, then checks `isConnected`.
9. **The two copies drifted.** 150 px and 32 px are still in place; #1208 is 2026-10-01 and #1790 is 2026-12-16. There is also a third copy (`example-transcript.directive.ts`) that uses React's rule inside Angular.

### Corrected

10. **"The guard was live almost constantly."** Not supported. `a11b2225f` (PR #1415) has no body, and its comment says only that native events *can* arrive while the guard is live. The guard lasts one frame per write and the code comment gives about 12 writes a second. The swallowed input is real; "almost constantly" was an overstatement. The boolean-to-counter race was found and fixed inside #250, before release. The direction rule is correctly attributed to `b8023da76`; it replaced a distance test in React, not a guard.
11. **"Four prototypes; no reasons and no numbers."** The sequence and descriptions are right (24 rows and 4 ms are in `a5b414198`), but the reasons and timings exist in local reports. See M1. One detail: the 4 ms covers creating rows, not the layout that follows.
12. **"Scroll performance is not measured; the only before/after scroll measurement is #172."** True of production telemetry and CI, false of lab work. See M1 and M2.

### Other statements corrected in place

- **"Exits early when the end is under 1 px away."** Neither framework does this. Angular L1522-1535 and React L1024-1027 set `pinned` and then write anyway. The report listed it as a performance technique and drew lesson 2 from it.
- **"The event is ignored unless the position moved up."** It is ignored unless a confirmed upward *wheel* was recorded (L1445-1449). Other upward input inside the guard is dropped.

## Missed by the first pass

### M1. The owner's measured results for these exact changes

Threadplane's worktree list points to a folder of local benchmark reports, and the "benchmark harness" named in the README is a separate repository. Neither is linked from the chat code.

- Reports: `/Users/blove/.codex/visualizations/2026/11/21/01a1fba7-0541-7190-bcb6-37315673b9bf/` (called `$R` here)
- Harness: `/Users/blove/repos/chat-ui-bench` (README; `tools/threadplane-history/`)

**How far to trust them.** They were read, not re-run. The common workload is 10,000 history messages of plain prose, 200 deltas at 50 ms and a 6,400-byte answer in headless Chromium 156 on an Apple M1 Max. The machine was shared and load varied, so compare columns within one table, never across tables. Counts and pixel positions are firmer than milliseconds.

**The prototypes, in order** (medians of six runs; follow journey; `$R/threadplane-rc2-viewport`, `-windowed`, `-progressive`, `-demand`, each `README.md`):

| Step | Compared with | What improved | What got worse, and why it was replaced |
|---|---|---|---|
| 1. `content-visibility` with measured sizes, `11ec3853f` | All rows mounted | Longest task 160 to 112 ms, paint 2.13 to 0.86 s | Long tasks 36 to **65.5**, their total 2.24 to **3.84 s**, about 2.2 s of browser intersection work, page time before tracing 4.1 to 5.8 s. Every row is still created and laid out once |
| 2. Window, but mount and measure all first, `31288bfdf` | All rows mounted | Long-task time 5,139 to 173 ms, layout 2,678 to 82 ms, paint 2,213 to 40 ms | Startup still blocked: longest startup task 2.6 s. Each width change cost another 2.6 to 3.1 s task |
| 3. Tail first, then background probes, `a5b414198` | Step 2 | First populated frame 2,704 to **110 ms**, worst frame gap on resize 2,649 to **23 ms** | Renderer busy time during the stream 2.0 to **4.3 s**; about 5 s of background work at the start and after each resize |
| 4. Measure on demand, `732279e48` (shipped) | Step 3 | Busy time 4.07 to **1.78 s**, resize settle 4.9 to **0.2 s**, rows measured on open 10,000 to **16** | Unvisited heights are estimates: with uneven lengths the total height was 1.0% off, and a jump to 80% landed on row 7,034 instead of 7,207 |

An earlier trial with a *fixed* 200 px estimate instead of measured sizes changed the scroll range by 72,130 px. All four versions reported zero reading drift once the wheel gesture had settled.

**Shipped measured renderer against the default** (`$R/threadplane-perf-dec16/report.md`, 2026-12-16, three runs per cell, source `5da85f71b`). **None of its pairs met the report's own idle-machine criteria**, and the report calls the figures leads, not a ranking. The gaps are large.

| Metric | Follow, full | Follow, measured | Reading, full | Reading, measured |
|---|---:|---:|---:|---:|
| History startup, ms | 2,617 | 115 | 2,611 | 115 |
| Rows mounted | 10,000 | 7 | 10,000 | 7 |
| Send to first text frame, ms | 269 | 71 | 242 | 68 |
| Wheel to upward movement, ms | | | **246** | **34** |
| Main thread busy over a 10 s stream, ms | 10,165 | 1,971 | 10,138 | 1,898 |
| Layout, ms | 2,485 | 83 | 2,338 | 82 |
| Worst frame interval, ms | 156 | 110 | 157 | 110 |
| Largest sampled gap or drift, px | 1 | 1 | 0 | 0 |

The wheel row matters most for this topic: on a long unwindowed thread the reader waits about a quarter of a second for a scroll to start while a reply streams. A follow gap of 0 to 1 px does not reveal that. Correct position and responsive scrolling need separate measurements.

**Late growth, before and after #1790** (`$R/threadplane-p1-p4/results.md`): largest sampled follow gap 117 to 1 px (full renderer), 78 to 1 px (measured) and 231 to 0 px in a burst. Before the fix every run still *finished* at 0 px, so a test of the final position alone passes with the bug present. Sample during the stream.

**Redundant follow writes** (`$R/threadplane-perf-dec16/geometry/report.md`, 2026-12-23, measured renderer, 0.5.0-rc.2). Over deltas 2 to 200:

| | Layout reads | Writes | Writes that moved anything | Redundant |
|---|---:|---:|---:|---:|
| Stock, following | 1,472 | 274 | 69 | 205 |
| Prototype, following | 660 | 75 | 69 | 6 |
| Stock, reading history | 414 | 0 | 0 | 0 |

The stock renderer tries to follow on the message signal, again on resize, and again at completion. The prototype lets the resize delivery do it once, after all sizes are applied. A new turn still follows at once. **It showed no proven speedup**: replay layouts were 209 against 210, and reading history measured slower in all four pairs (median +3.9 ms to paint) on a busy machine. It was kept as a prototype: its commit `2827d2d13` is not in the repository's object store. The lesson is narrower than "fewer writes are faster": count redundant writes, but judge by layout passes and time to paint.

**The final follow at the end of a run** (`$R/threadplane-perf-dec16/follow-dec22/report.md`): present in 17 of 20 traces between settlement and paint, median 1.26 ms, 94.4% of it style and layout. Disabling it did not remove the layout, which moved to the browser or Angular. The report's decision was to keep it, since it brings the action buttons into view.

**Definitions worth reusing**

- *Follow gap*: distance from the end, sampled about every 250 ms during the stream; fail above 2 px.
- *Reading drift*: after the wheel gesture settles, pick the first visible history row and track its top to the end of the run; fail above 2 px.
- *Wheel response*: from input to the first upward movement.
- Alternate build order, publish per-run counts, keep failed runs, and accept timing only when an idle check passes (mean idle at least 85% beforehand and 75% during).
- Keep the instrumented run separate from the timed run: the probe itself caused an extra layout pass.

### M2. A long-task and layout profiler already in the repository

`libs/answer-ui/e2e/transcript.ts` (added in `f2a0064d9`, #1967; run by `nx run answer-ui:profile-transcript`) drives both stock example chats in Chromium with recorded answers. A `PerformanceObserver` counts long tasks (L143-145), and Chromium's counters give task, script, layout and style time and heap (L163-174) across one streamed answer. It uses 1, 5 or 20 earlier answers, and `--control` runs the same text with no interactive blocks, which isolates the cost of the transcript alone. `libs/answer-ui/BENCHMARK.md` (#2004) covers scrolling away and back over live blocks: p95 restore 88 to 95 ms, against a review target of 250 ms. Neither timing gates CI, by design; behaviour and resource counts do.

### M3. The keyboard and the composer's own scroll position (#1460)

The first pass recorded only React's direction rule from `b8023da76`. The same commit has two more behaviours:

- **Viewport.** On iOS the keyboard shrinks the *visual* viewport, not `dvh`. The example shells copy `visualViewport.height` and `offsetTop` into CSS variables on its `resize` and `scroll` events, and ignore them when `scale !== 1` so pinch zoom is left alone (`cockpit/shared/react-example.tsx`, `libs/example-layouts/src/lib/example-viewport.ts`). This lives in the examples, so an app using the library must supply it.
- **Composer.** The field's cap is 40% of the *visible* height, at most 320 px. When the caret is at the end of the draft and the field is focused, it scrolls itself to the end after every resize, so a keyboard opening does not hide the caret (`libs/react/src/chat/chat-input.tsx` L133-190, `chat-input.component.ts` L200-218). React does this a frame after the size report, because writing an observed height inside the callback loops in WebKit (that part is from `16e6b9290`, #1442, the day before): the same lesson as #1785, about six weeks earlier.

### M4. Limits the owner's own checks recorded

From `$R/threadplane-p1-p4/results.md` and `$R/threadplane-rc2-mutations/results.md`:

- Physical touch scrolling, real keyboard-height changes, and spoken VoiceOver or NVDA output were **not** verified. The narrow-width tests ran on desktop engines.
- Across three engines, inserting 40 messages above a reader moved their row by at most 0.844 px and deleting 20 earlier ones by 0.450 px (measured renderer).
- Windowing first broke things that a fully mounted list gives for free. The on-demand prototype failed 12 of 27 interaction checks before fixes, including anchor kept on expansion above the view, reasoning kept open, late growth followed, focused editor and draft kept, and Tab order across evicted rows. Budget for these if b4app ever windows its transcript.
- An early version kept 121 of 241 old messages alive after a thread switch, through a closure that captured the message; capturing only the id fixed it.
