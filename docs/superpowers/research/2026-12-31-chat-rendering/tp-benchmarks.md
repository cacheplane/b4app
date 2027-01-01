# Threadplane: benchmarks, performance tests, budgets and CI measurement

Research date 2026-12-31. Threadplane at `ae616351a` (0.5.0-rc.9), `/Users/blove/repos/angular-agent-framework` (paths below are relative to it unless prefixed). The separate harness is `/Users/blove/repos/chat-ui-bench` at `cd93934`, prefixed `BENCH:`. PR bodies were read with `gh pr view` (repos `cacheplane/threadplane`, `cacheplane/chat-ui-bench`).

Marking: **[code]** read in source, **[PR]** claimed in a PR or doc and not re-run by me, **[inferred]** my reading.

What I did not read in full: chat-ui-bench is about 124,000 lines of tracked JS/TS/Python under apps/packages/scripts/tests/tools. I read the README, the instrumentation contract, the findings documents, the whole commit list, the fixture generator, and `tools/threadplane-history/` (except the tail of `stress.mjs` and the Python graph). The Perfetto and hosted-CopilotKit tooling I know from docs and commit subjects only.

## 0. The short version

Threadplane measures chat rendering in five different ways, and only the deterministic ones gate CI.

| Layer | What it measures | Gate? | Evidence of value |
| --- | --- | --- | --- |
| Work-count unit tests | reads, visits, template checks, parser characters, copies per streamed token | Yes, every PR | Highest. Most render and reconcile fixes from #1078 on add one or state a count (not all: #1966's 15.3 to 1.0 s JSON gain is pinned only by a "one parser per answer" test). A count test protects only while it exists: see "Missed", item 1 |
| Browser correctness at scale (`measured-history`) | mounted rows, scroll drift in px, observer leaks, focus | Yes, 3 engines | High. Found a real WebKit bug |
| Byte budgets (initial JS, component CSS) | bytes before first paint | Yes | High. Angular 1,556 to 451 KiB measured (budget 1,625,226 to 471,287 bytes) and held |
| Browser timing (`answer-ui` conversation benchmark, transcript profiler, `chat-ui-bench`) | ms, long tasks, heap, RSS | No, prints or warns | Good for choosing what to fix, too noisy to gate |
| FPS / presentation tracing (`chat-ui-bench`) | displayed frames | Never qualified | Low. About one month of tooling (9 October to early November), `FPS: null` in every stock report |

There is **no in-product (field) telemetry of chat rendering performance**. I searched for `PerformanceObserver`, `longtask`, INP and web vitals: the only field capture is PostHog `web_vitals: true` on the marketing/docs site (`apps/website/instrumentation-client.ts:39`), and the only `longtask` observer is in a lab script (`libs/answer-ui/e2e/transcript.ts:143-145`).

## 1. How it works today

### 1.1 Work-count tests (the real regression gate)

The idea: count the operations one streamed token causes, at a history size where O(N) would be obvious, and assert zero or a constant. No clock.

- `libs/angular/chat/src/lib/compositions/chat/chat-render-work.spec.ts` **[code]**
  - Mounts the real `ChatComponent`. The classifier test uses 1,000 history messages plus one streaming tail (`HISTORY_COUNT`, line 12); the zero-read test below uses only 20, and the action test 4.
  - "skips history reads for certified deltas and falls back on a middle edit" (87-124): 20 history rows are frozen objects whose `id` is a counting getter. One tail delta must give `reads === 0`; an edit in the middle must still render.
  - "does not push unchanged historical content through its classifiers" (from 126): spies on the 500 real classifiers made by the production template, replaces every wrapper object with a fresh clone, asserts 0 historical `update` calls and more than 0 for the tail, and that the DOM node and document object identities are unchanged. Prints a JSON line (`schema: 'chat-render-work-counts-v1'`).
  - "updates action availability without checking historical row templates" (46-85): running/idle/blocked changes the real buttons and never calls the row projection.
  - Each "skips work" test is paired with "still renders" tests: in-place mutation, phase-only change, new generation with identical content, shortened text, equal-length different text, a failed push that must retry.
- `libs/langgraph/src/runtime/testing/transcript-work.ts` **[code]**: patches 19 array methods for the duration of one operation, wraps only arrays recognised as the transcript (first element `history-0`, length at least N) in a counting Proxy, and counts lock objects through `Object.freeze`. Its comment states the limits: "No clock or profiler is involved"; direct numeric loops are outside the budget, so the spec wraps the wire frame separately (`wireReads`).
- `libs/langgraph/src/runtime/terminal-work.spec.ts` **[code]**: 6 kinds of completion (full, shorter, replacement, correction, tail, tail replacement) at 100, 1,000 and 10,000 messages. Budgets as multiples of N: at most N+1 visits for a normal final snapshot, 0 for tail-only, `4 * length` for a correction, 0 at end of stream, at most 1 lock (N+1 for a correction). It also asserts unchanged rows keep identity (`after[i] !== before[i]` throws) and tests the probe itself first.
- `libs/angular/a2ui/src/partial-args-bridge.performance.spec.ts` **[code]**: the only file named `*.performance.spec.ts`. Feeds every prefix of the JSON twice and asserts the parser received exactly `args.length` characters.
- `libs/angular/chat/.../chat-owned-presentation-dependencies.spec.ts:40-83` **[code]**: mounts chat at 20, 40 and 80 rows, reads Angular's internal signal graph and asserts that the number of dependencies per consumer does not grow with history.
- `libs/answer-ui/src/view/work.spec.ts` **[code]**: same style for drawing. Its opening comment is the whole philosophy: "How much work the largest drawings are, counted and not timed: it grows with how much there is, and not with one count times another." It compares two sizes with slack, e.g. `looks(128) < looks(32) * 5`.

There are a few clock assertions in unit tests: `libs/answer-ui/src/view/highlight.spec.ts:225` (a 48,000-character line under 1,000 ms of **CPU** time by `process.cpuUsage`, so a busy host matters less), `libs/middleware/src/langgraph/decisions/conversation-state.spec.ts:141` (a 10,000,000-character tool result cut in under 250 ms), `libs/answer-ui/src/correction.spec.ts` ("reads a long reply in linear time", two 60,000-space inputs under 500 ms) and `hero-mode.component.spec.ts` (under 400 ms, at least 600 ms), the latter being about pacing rather than speed.

### 1.2 `examples/chat/angular/measured-history/` (browser correctness at scale)

A production build of one component with a mock agent, served from disk by Playwright request interception, so there is no server, backend or network (`history.spec.ts:20-27`). README: "This is a correctness suite. Timing comparisons belong in the benchmark harness."

Fixture (`main.ts`): 240, 241 or 480 messages; URL parameters choose `edit`, `expand`, `stress`, `markdown`, `mutations`, `commands`, `tools`, and `full` or `measured` renderer. `window.mutate(...)` prepends 40, deletes 20, deletes the anchor, branches, regenerates, switches threads, hides and shows.

Asserted numbers **[code]**:

| Invariant | Threshold |
| --- | --- |
| Mounted rows at 1280x720 | fewer than 40 at open and as peak through 480 traversal steps |
| Reading anchor drift after prepend/delete/branch/regenerate/late growth above | at most 1 px |
| Gap to bottom while pinned | at most 1 px |
| Row height after eviction and return | within 1 px |
| Observers after hide | `{count: 0, detached: 0, edits: 0, resize: 0}`; exactly 1 ResizeObserver and 1 MutationObserver while shown |
| Disclosures | 240 opened, 240 restored on the way back |
| Page errors | none (`afterEach`), which is what caught the WebKit ResizeObserver loop |

Flakiness handling: `retries: 0`, one worker, `trace: 'retain-on-failure'`, a `settle()` helper that awaits fonts and N animation frames instead of sleeping, 180 s test timeout and 480 s for the 960-frame traversal "including under shared CI load".

### 1.3 Byte budgets

- **Packed-consumer gate**: `scripts/footprint/initial-load.mjs` and `scripts/footprint/budgets.json` (today Angular 471,712 bytes, React 384,872) **[code]**. It packs the built libraries as tarballs, installs them into a minimal app with one session and `<chat>`, versions pinned to the root lockfile, builds, then walks `index.html` entry scripts, modulepreloads and *static* imports with `es-module-lexer`. Dynamic imports do not count. Raw bytes are gated, gzip is printed. It fails if over and, if more than 5% under, prints the number to lower the budget to (`checkBudgets`). The header explains why it is not the example app: "changes to the example applications never move it."
- **Angular CLI budgets** on the demo, `examples/chat/angular/project.json:59-70`: initial warning 1.6 MB, error 1.85 MB; any component style 10 kB warning, 16 kB error. Most cockpit examples carry their own; a 500 kB initial budget applies to the installed Angular consumer (#1890, quoted as 503 kB in #1930).
- CI: "Verify initial-load size budgets", `.github/workflows/ci.yml:499-503`, library packages lane.

### 1.4 `tools/tool-rendering-benchmark/`

Despite the name it measures no speed. README, first line: it "measures tool presentation, not model intelligence or latency." It is a developer-only comparison of tool-call UI across five consumers (Threadplane Angular and React, assistant-ui, CopilotKit, shadcn).

- One scripted local agent streams native AG-UI and AI SDK events with fixed data (`scenarios.mjs`): references, repeated calls, tool error, falsy results, slow (for Stop), approval, partial failure, an 18-call sequence with one failure, and `deep-workflow` (plan, delegate, read, gated save, restore).
- The server keeps a ledger with prompt/argument/result hashes and execution counts, so "ran once" is judged from the server, never from what the UI shows.
- `run-layouts.mjs` measures **repetition**: how many visible sentences state each fact, visible words and turn height, at 1440x1000 and 480x900 in light and dark, for four layouts. It asserts hard facts (sources at most one disclosure away, no horizontal overflow, activity collapsed) and "does not rank the layouts: comprehension is a human judgement."
- `run-deep.mjs` records each fact as visible / behind a disclosure / absent, live and after reload.
- CI runs only the backend unit tests (`ci.yml:217`, `npx nx test tool-rendering-benchmark`). The browser runs are by hand and evidence stays out of git.

### 1.5 `libs/answer-ui`: timing for interactive replies

- **Conversation benchmark**, `libs/answer-ui/e2e/conversation/{run,page}.ts`, described in `BENCHMARK.md` **[code]**. Fresh Chromium per trial, everything served from memory, 1/5/20 answers, two frameworks, three worker policies. Trials rotate policy order and alternate framework order (`run.ts`, bottom loop).
  - Input latency: dispatch an `input` event, wait by `MutationObserver` for the *expected total* (not just any change), then the second `requestAnimationFrame`, "a conservative proxy for presentation". 40 samples, median and p95.
  - Restore latency: scroll away, wait until the worker has really gone, scroll back and edit immediately, 20 samples.
  - Memory: forced GC then JS heap by CDP, and renderer RSS by `ps`, at five lifecycle points.
  - Leaks: wraps rAF and `setInterval`, tears down mid-animation, asserts `{ intervals: 0, frames: 0 }` and zero workers.
  - Asserted in CI: worker counts, correct arithmetic, no engine assets downloaded for plain Markdown, teardown. **Timing only warns** (p95 paint at least 100 ms or restore at least 250 ms prints "Review p95 targets").
  - CI: `answer-ui-browsers` job, lane `interactions`, target `e2e-conversation` (`ci.yml:713-759`), managed policy only.
- **Transcript profiler**, `libs/answer-ui/e2e/transcript.ts` (`profile-transcript`) **[code]**. The most transferable design in the repo. Drives the two *built* example apps against the real Python graph with recorded model replies.
  - Per streaming window it takes the delta of CDP `TaskDuration`, `ScriptDuration`, `LayoutDuration`, `RecalcStyleDuration` and divides by the number of events received: `taskMsPerEvent`, `scriptMsPerEvent`; plus long-task count and total, and DOM mutation batches.
  - An **idle window** of 10 s: main-thread work, worker active ms by sampling profiler, messages, DOM mutations, API requests.
  - Reload: composer ready, first block, all blocks; RSS at settle and 15 s later.
  - `--control` replays the same recorded text without the feature, "the cost of the transcript alone".
  - `--first-frame` times from the token that opens a fence to the first usable frame, optionally with an emulated network.
  - Not a CI target that I could find.

### 1.6 `chat-ui-bench` (separate repo)

Purpose, stated 2026-11-01 (`BENCH:docs/research/2026-11-01-outcome-learning-and-threadplane-priorities.md`): "learn how long chat histories affect browser responsiveness and use that evidence to improve Threadplane."

- **Workload** (`BENCH:packages/contract/src/long-thread.ts`) **[code]**: seeded generator, history of 100 / 1,000 / 10,000 messages of exactly 512 bytes, response of 6,400 or 262,144 bytes in exactly 200 deltas at 50 ms, two journeys: `follow` (pinned to the end) and `history-reading` (scrolled up while the reply streams). Seed-one fixtures are pinned by hash. The history is plain ASCII prose, so it does not exercise markdown, code or tools.
- **Compared**: Threadplane, CopilotKit React, assistant-ui, Vercel AI SDK with a benchmark-owned plain-text renderer. The docs repeatedly say these are not equivalent products.
- **Metrics**: complete `RunTask` and `Layout` trace events on the owned renderer thread, per-run maximum and count of tasks of 50 ms or more; V8 heap and DOM counters; receipt-to-DOM latency and backlog in the calibration app. CPU time and FPS are always null.
- **Protocol**: a fixed schedule declared beforehand, 3 rounds interleaved, no retries, no dropped or replaced attempts, failures kept in the denominator.
- **Calibration by injected fault** (`BENCH:docs/instrumentation.md`): seven variants including a deliberate main-thread stall, delayed display, an omitted delta (must be rejected) and a deliberate retention leak, to show the instrument detects what it claims to.
- **`BENCH:tools/threadplane-history/`** (Dec 2026, about 1,700 lines) is a small successor for full vs measured history: gated deliveries, scroll drift within 2 px at deltas 1, 25, ... 200, burst mode, axe scan, and seven agentic cases (tools, failure, approve, decline, stop, reconnect, history) on a real local LangGraph server. "Do not put these runs on a timing leaderboard."
- CI proves the *instrument* works; the Threadplane cohort is separate from an advisory four-stack matrix ("a green Threadplane regression check must never mean the full matrix passed").

### 1.7 Measuring CI itself

`.github/workflows/ci-resources.yml` with `.github/scripts/ci_resources.py` compares the latest landed merge group with up to 10 prior comparable runs: busy CPU-seconds, peak RAM, runner time, queue wait. Read-only, daily, never a gate. (#1969, #1977, #1979, #1986.)

## 2. History

| Date | Commit / PR | What happened | Lesson |
| --- | --- | --- | --- |
| 2026-09-08 | `1b0cc5ede` #1078 | A production trace showed the partial JSON parser dominating. Fix parses only appended characters. Test: 52,212 characters fed to the parser became 228 | Trace to find, count to guard |
| 2026-10-09 to 10-10 | BENCH `e15f1ff`..`7008c13` | chat-ui-bench starts, with calibration by injected faults | Validate the instrument before the subject |
| 2026-10-10 | BENCH `3303fa3` #3, `dcf7199` #6 | "Renderer presentation feedback" FPS | Later downgraded to a "conditional trace association rate" |
| 2026-10-13 to 10-20 | BENCH #44 to #108 | Hosted CopilotKit capture, renamed V19, V24, V26 ... V58, many failing on bundler provenance, selecting the wrong scroll element (#88) or strict guards | Harness work displaced product work [inferred] |
| 2026-10-20 to 10-31 | BENCH #109 to #178 | Perfetto import, clock joins, wheel ancestry, presentation ledgers | FPS still unavailable at the end |
| 2026-11-01 | BENCH findings doc | Purpose restated: "Do not make FPS availability a prerequisite for learning." Trace V1 (6 categories) exceeded its 1 MiB cap in 6 of 6 runs; V2 requests 2 categories | Ask for the least trace that answers the question |
| 2026-11-01 | `6643790a1` #1431 | ID matching restarted a linear search per row: 50,015,001 predicate visits at 10,000 messages. Longest task in follow 219-244 to 169-192 ms, replicated in reverse order (209-237 to 175-181) | Quadratic work hides in completion, not only in tokens. **The guard was later deleted and the bug came back: see #1685 and #1719 below** |
| 2026-11-04 | `1c22d08bc` #1437 | Fresh empty arrays/maps published per token invalidated all history | An "equal but new" empty value is a change |
| 2026-11-05 | `f34eca5f5` (0.3.6) | Reads per tail update at 10,000 messages: 15,007 to 7 | See the next row |
| 2026-11-05/06 | BENCH stock 0.3.5, 0.3.6, 0.3.7 reports | At 10,000 / follow, tasks of 50 ms or more: about 80, then 83, then about 90 per run; median longest 203, 190, 177 ms | A 2,000-fold drop in one count barely moved the user-visible number |
| 2026-11-06 to 11-08 | #1453, #1475, #1480 | Skip empty tool groups, share configuration reads (501 to 1), OnPush markdown body | Each proven by counts and claims no speed |
| 2026-11-07 to 11-08 | BENCH #197, #200 to #203 | Candidate comparison capabilities merged *inactive*; the reports in the repo contain no measured result from them | Machinery outran use |
| 2026-11-19 | `85efbd203` #1679 | Demo budget raised 1.75 to 1.85 MB because the deploy failed after merge; same remedy as #776 (1.5 to 1.75) | A budget with no owner is raised, not met |
| 2026-11-21 | `655833e13` #1685 | The move to the framework-neutral session deleted three work specs with the old bridge: `batch-snapshot-work.spec.ts` (the #1431 guard), `derived-publication-work.spec.ts`, `agent-empty-derived-work.spec.ts`. The new reducer did a linear `findIndex` per message again | Carry the budget over when you replace the code |
| 2026-11-22 | `fac0830f2` #1690 | Packed minimal-app gate, "lock in initial-load size before the reductions land". Trigger: a regression from 872 kB to 2.03 MB had surfaced only as an example build failure | Gate first, then optimise |
| 2026-11-22 | #1692, #1694, #1696 | Budget 1,625,226 to 1,118,639 to 547,722 to 471,287 bytes in one day | Lower the budget in the same PR |
| 2026-12-11 | `0b8a2dccf` #1707 | zod out of the initial load; the old import would give 905,952 against 471,287 | One import cost about 450 kB |
| 2026-12-12 | `37f7843d7` #1719 | Snapshot applied as one batch with an ID index. 10,000 messages, 200 deltas, three production runs per build on 0.4.0-rc.1: **median completion 5,124 to 98 ms, median longest task 5,145 to 165 ms**; long-task count unchanged (118 vs 119) **[PR]** | The largest measured win in this history, invisible in the long-task count |
| 2026-12-12 | `0303d7b9f` #1728 | Active response in its own container. History template checks per tick 10,000 to 0 over 105 ticks. Long-task time 8.99 to 8.14 s, but their *count* rose 98.5 to 110.5 while those of 100 ms or more fell 14.5 to 10.5 | Count of long tasks alone can point the wrong way |
| 2026-12-13 | `8c1de6804` #1732 | Certified snapshots let the UI reconcile only the tail. Median long tasks 100.5 to 63.5, long-task time 6.05 to 3.74 s, six alternating runs per build | The largest win for the *streaming* phase of a text transcript. The measured build was the PR's first version, before the citation-token fix |
| 2026-12-13 | `11110a8f5` #1735 | Completion tick 40.6 to 13.7 ms, but end-to-end completion "stayed near 95 ms" | Report the end-to-end number beside the local one |
| 2026-12-14 | `4cd5622eb` #1757 | Two load-sensitive specs: a fixed 80 ms wait replaced by `whenStable()`; a real-work test given 30 s. Stress: 3 of 16 failed before, 0 of 24 after at load average 374-616 | Prove a flake fix under synthetic load |
| 2026-12-15 | `b750a0436` #1766 | Measured history, experimental and opt-in, with a 90-check browser suite. The 10,000-message timing comparison "remains deferred to an idle host" | Correctness shipped, speed unproven |
| 2026-12-15 | `f44df101b` #1785 | Seven merge-queue failures in a row had **two** causes: six a Firefox caret-reveal sequence in the test, one a real WebKit library bug that #1764's settle would have hidden | Split a flake by signature before calling it a flake |
| 2026-12-18/19 | #1808, #1811, #1817, #1827 | Completion and streaming in the session layer. Merge calls 20,000 to 0; element visits over 200 deltas 16,001,200 to 2,000,200 | All state counts, and decline timing because the host was busy |
| 2026-12-20 | BENCH `cd93934` | In `tools/threadplane-history`, the progress poll read `agent.messages()`, which builds the whole array from lazy rows; in *measured* mode it now reads the tail (the full renderer keeps the array path) | The observer can defeat a lazy structure it observes. No cost was measured, and this harness does not time anything |
| 2026-12-22 | `2b3120d7f` #1907 | 468,281 against 467,835 (446 over). Removed dead and duplicated CSS, minus 725 bytes. 12 computed-style comparisons in 3 engines | Budgets find dead code |
| 2026-12-24 | `090201ff8` #1928 | 40 bytes over when three pending PRs were combined. Grouped heading selectors with `:is()` | Test the combination, not each PR |
| 2026-12-24 | `b84750f17` #1930 | Faster JSON parser: 1,000 rows about 23 s to 6.5 s of total parsing. It cost 1,290 bytes with 67 to spare, so a token prefix was shortened: identical CSS, gzip unchanged at about 143 kB | A tight raw-byte gate starts paying for changes users cannot feel |
| 2026-12-24/25 | `edfb67d52` #1945 | PR wall time median 78.7 min to 8.4-9.8; 147 tests that could not fail removed | Part of the gain was a bigger runner plan, and the PR says so |
| 2026-12-26 | `b544dde9d` #1981 | One history job builds the fixture once and runs three browsers serially (8 runners to 6; 102 tests) | Share the build, keep one worker |
| 2026-12-26 | `41ed420e9` #1979 | The rolling baseline had included a run that never landed | Baselines need an admission rule |
| 2026-12-29 | `9b8ae38bf` #2004, `09bfe6bc9` #2009 | Conversation benchmark; shared immutable rows (10,000 rows, 200 updates, zero transcript copies until settled) | |
| 2026-12-31 | `d1ddece25` #2050 | Teardown assertion added with a fix that cancels leftover animation frames; "Report latency without hardware-dependent gates" | Leak checks can gate where timing cannot |

Initial-JS budget by commit (Angular / React bytes): 1,625,226 / 838,456 (11-22) ... 471,287 / 485,816 (11-22), 455,793 / 485,816 (12-11), 461,580, 463,080, 463,129, 463,173, 463,431 (12-11 to 12-15), 467,835 (12-19), React 384,872 (12-21), Angular 471,712 (12-23). After the big cuts the Angular budget crept up about 16 kB in seven steps, each inside a PR made for another reason (features #1710, #1730, #1920; styling #1743; fixes #1746, #1763; a dependency update #1822) **[code: git log of budgets.json]**. The first budgets were the measured size plus 2%, and `checkBudgets` suggests size x 1.02 when more than 5% is free.

## 3. Techniques, the problem, and the measured effect

1. **Counting getters / proxies / spies on the real component** for "does old history get touched?" 15,007 to 7 reads (0.3.6); 501 to 1 (#1475); 10,000 to 0 template checks per tick (#1728).
2. **Two-size growth checks** (20/40/80, 32 vs 128, 100/1,000/10,000) to assert shape rather than speed.
3. **Alternating runs, six per build, medians** for timing claims (#1732; #1728 also used six per build but does not say they alternated, and notes that background load varied), and **reverse-order replication** (#1431).
4. **Severity bands for long tasks**: count at 50 ms, count at 100 ms, total time and maximum together. Any one alone misled (#1728; CopilotKit at 10,000 had a 512 ms maximum but 4 long tasks, Threadplane 177 ms and about 90).
5. **Per-event normalisation** (`taskMsPerEvent`) so runs of different length compare.
6. **Control transcript**: the same text with the feature off (transcript.ts `--control`; the `always` policy as control in the conversation benchmark).
7. **Semantic wait plus double rAF** as a paint proxy, always labelled "paint opportunity".
8. **Gated delivery**: send up to delta n, wait until the page shows exactly that many characters, then sample ("so a busy machine cannot skip the checks", `check.mjs`).
9. **Packed minimal app for bytes**.
10. **Idle window** as a first-class measurement.
11. **Forced GC before heap reads**; RSS sampled again after a delay because workers do not return memory at once. The demo's leak check allows 20 MB of growth after 10 mode switches (`browser-hygiene.spec.ts`).

Recorded results worth quoting:

- Stock 0.3.7, headless Chromium, M1 Max, median of three per-run maxima (`BENCH:docs/stock037-native-findings-20261106.md`): 1,000 messages / follow, longest task 28.8 ms, layout 1.9 ms, no long tasks. 10,000 / follow, longest task 177.4 ms, layout 24.0 ms, 89-92 long tasks for 200 deltas. That predates the December fixes, and I found no later cross-library run.
- Same report, 10,000 / follow longest task: CopilotKit 512 ms, assistant-ui 1,050 ms, Vercel plain text 129 ms. assistant-ui's 10,000 / history-reading failed readiness 3 of 3. The report refuses a ranking.
- Answer UI, 31 Dec, M1 Max: input p95 17.0-17.3 ms, restore and edit p95 87.6-95.0 ms, first control 69 ms warm for one answer and 176-247 ms for twenty; opening 20 answers briefly starts 20 workers.
- Workers: 20 answers kept 21 workers with `always` and 2 with `managed`, 361 vs 245 MiB in React (`docs/superpowers/specs/2026-12-22-generative-ui-design.md`, 7.3).
- Compile step at 6x CPU slowdown on 18 recorded answers: 21 ms for the first block, under 7 ms later (same spec, 7.2). That number decided *not* to add a worker, and the roadmap records what would reopen the decision.

## 4. UI/UX behaviours the measurements encode

- The reader's anchor moves at most 1 px (2 px in the external harness) when anything above it changes, or while a reply streams below.
- Follow the end only while pinned; late growth of an old answer follows only then (#1790).
- Reopened, evicted rows keep their disclosure state and their height within 1 px.
- An editor's draft and focus survive eviction, prepend and resize. A thread switch discards them even when message ids are reused.
- Accessibility positions are absolute (`aria-posinset` / `aria-setsize`) although most rows are unmounted, and hidden tool results are not counted.
- One completion announcement, silence while tokens stream.
- Plain Markdown never loads the interactive engine (asserted by request list).
- Information density is measured as repetition (each fact stated once), and layout choice stays a human judgement.

## 5. How the measurement is itself tested, and flakiness

| Source of noise | What they did |
| --- | --- |
| Shared CI hardware | No wall-clock browser gate at all. `BENCHMARK.md`: "Hardware-dependent timings and memory do not gate CI" |
| Busy developer Mac | Publish counts, state "host was busy, so no comparative timing claims are made" (#1808, #1811, #2004) |
| Fixed sleeps | Await framework stability or N frames (#1757, `settle`) |
| Missing or skipped samples | Gated delivery, exact character counts, receipts compared to the fixture |
| Retry hiding failures | `retries: 0` in measured history and `workers: 1`. That is the minority: of the Playwright configs that set `retries`, 44 use 2 in CI and 14 use 0 |
| Order and warm-up | Rotate policies, alternate frameworks, fresh browser per trial, warm-up edits excluded |
| Survivorship | Failures stay in the denominator, no replacement runs |
| Instrument overhead | Kept separate: profiled runs never pooled with unprofiled ones |
| Baseline contamination | Only runs whose commit landed, first attempt, matching job layout (#1979, #1986) |
| Guards that cannot fail | Mutation-checking the guard (#1690, #1692, #1696); deleting 147 tests that could not fail (#1945) |
| Debuggability | Trace, screenshot, HTML and console uploaded on failure (`libs/answer-ui/e2e/evidence.ts`) |

### Useful versus noisy

**Useful**: work counts; mounted-row peak; px drift; zero-after-teardown; initial bytes; long-task *total time* over alternating runs at an extreme size; a production trace or sampled profile to locate a hotspot (#1078, #1437).

**Noisy or misleading**: single maximum task (one 573.7 ms outlier in 0.3.6, kept and never explained); long-task count alone; heap without GC; RSS; any single run; FPS from trace events; tiny byte deltas that gzip erases.

## 6. Lessons (platform-neutral)

1. **Gate on counted work, report time.** Counts are identical on a laptop at load average 600 and on CI. Evidence: 1.1, #1757, and no browser timing gate anywhere.
2. **Use traces to choose the work and counts to keep it fixed.** Each layer was removed after a trace or profile named it, then pinned by a unit test (#1078, #1437, 0.3.6).
3. **A count is not a speed-up.** 15,007 to 7 reads left about the same number of long tasks at 10,000 messages (separate serial cohorts, so weak evidence either way). The clear streaming gain came when nearly all per-row work went (#1732); #1728 alone moved total long-task time 9%, less than the drift between sessions (see Verification, 5). Always pair the count with one end-to-end number, even when it is unflattering (#1735).
4. **Test both directions.** Every "history is not touched" test needs "a history edit still shows" beside it. Skipping work is the easiest way to ship stale UI.
5. **Measure at 10 to 100 times a normal conversation.** At 1,000 messages follow mode showed no long tasks and history reading at most one per run; at 10,000 there were about 90.
6. **Measure completion, restore and idle, not only streaming.** The worst complexity (50 million visits, #1431) was at completion, and so was the worst measured freeze (5.1 s, #1719).
7. **Two journeys are the minimum**: following the end, and reading history while a reply streams.
8. **Report long work as a set**: total time over threshold, counts at two thresholds, and maximum.
9. **The probe must be cheaper than the thing it probes.** Whole-text range scans and whole-array polls distorted chat-ui-bench until BENCH #22 and `cd93934`; its reports still say observer cost was never isolated.
10. **Validate the instrument with injected faults** (stall, dropped delta, leak), then stop. This was the best idea in the original harness.
11. **Dead end: display FPS from outside the compositor.** From 10 October to 31 October (#179 of 31 October on turned to functional and task-duration cohorts, which did give usable numbers) produced parsers, ledgers and refusal diagnostics, and every report ends with FPS null. Do not build frame-rate inference if the platform supplies a supported signal.
12. **Dead end: harness governance.** Around 205 PRs, copied files per release (`stock035`, `036`, `037`, `v1` to `v5`), byte caps and admission rules. The later harness of about 1,700 lines answers more product questions. Version the *fixture*, not the harness.
13. **Do not wait for competitors.** Ranking was never achievable because the products render different things. The benefit was a sense of scale and of failure modes.
14. **Create the budget before the reduction, on a minimal consumer, and lower it in the same change.** Angular fell 71% in a day and stayed near there (471,712 budget today). The budget on the *demo app* was simply raised twice.
15. **Leave headroom and gate what users feel.** With 67 bytes spare, unrelated work had to golf CSS for savings that gzip hid (#1930), and three green PRs failed together (#1928).
16. **A flaky perf or scroll test may be two bugs.** Sort failures by engine and signature; one of the two in #1785 was a real library defect.
17. **Write down what a number does not mean.** "Paint opportunity", "whole-capture wall interval" and "unavailable, not zero" kept later decisions honest.
18. **State what evidence would reopen a decision** (ROADMAP M1: compile stays on the main thread until a real phone shows a step over 50 ms).

### Applying this to b4app (from a quick look, not a full audit)

b4app already has the time-ratio version of lesson 1: `Tests/StreamingMarkdownTests/ParserTimingTests.swift` compares thread CPU time at n and 16n and fails at 64 times or more, run alone in CI. `Tests/WorkspaceUITests/StreamingTickTimingTests.swift` times a streamed tick in a hosted 150-row transcript and fails only above 250 ms; it is opt-in and CI does not run it. A search of `Sources` and `Apps` found no signposts, MetricKit or hitch measurement. Gaps suggested by this research **[inferred]**:

- Work-count tests on the transcript: rows projected, row bodies evaluated, blocks re-parsed and text layouts made per tick, expected constant in history size, each paired with an "an edit still shows" test.
- A shared seeded workload with the two journeys, plus tool-heavy and markdown-heavy variants. chat-ui-bench has such a history only in its correctness harness (`BENCH:tools/threadplane-history/agentic-history.mjs`), never in a timed run.
- `OSSignposter` intervals around reveal, parse, projection and layout, so one Instruments trace attributes time by name.
- Field signals from the system (MetricKit hitch and hang reports), numbers only and never content. Threadplane has nothing here, so this would be new ground and not a port.
- An idle measurement: a quiet open thread should cost about zero redraws.

## 7. Open problems and weak spots

- **No field data on rendering.** The opt-out development telemetry carries only a coarse first-stream `durationBucket` (`lt_1s`, `1s_to_5s`, `5s_to_30s`, `30s_plus`; `libs/telemetry/src/browser/development/collector.ts:90-104`), and `tplane:stream_ended` can carry `durationMs`. Both time the model and network, not drawing. Nobody knows what real conversations look like, their length distribution, or their responsiveness.
- **No current end-to-end baseline.** The last published stock numbers are for 0.3.7 (6 November). The December work and measured history have counts and a few six-run comparisons, but the promised idle-host comparison at 10,000 messages (#1766, #1817) is not in either repo that I could find.
- **Measured history is still experimental** (exports prefixed `ɵ`), so the default still mounts every row.
- **Workload realism.** The *timed* long-thread history is uniform 512-byte ASCII prose with no code, tables, tools or images. The untimed agentic `history` case does have repeated prompt / reasoning + tool call / tool result / Markdown-with-code exchanges at up to 10,000 messages.
- **No reference device.** Targets of 100 ms input and 250 ms restore are "proposed", measured on an M1 Max; a physical phone run is still on the list (ROADMAP M0, M2).
- **Timing regressions are silent.** The conversation benchmark only warns, and no trend is stored. The 10% rule in `BENCHMARK.md` depends on someone re-running it by hand.
- **React has less coverage.** React does have counted render tests, but small ones: `libs/react/src/chat/message-list.spec.tsx:1890-1932` (two rows, a tail delta must render only the tail) and `:322-352` (per-row counts through append, removal and reorder). Both use a custom `renderMessage`; there is none at 1,000 rows and none counting the default row's internals.
- **Raw evidence is local.** The chat-ui-bench traces cannot be re-examined by others.
- **Method patching is brittle.** `measureTranscriptWork` replaces `Array.prototype` methods and misses plain indexed loops, as its own comment says.
- **Screen-reader speech is unverified** in both harnesses.

## Verification

Second reader, 2026-12-31. Read from source, `git show` and `gh pr view`; nothing was built or run, so every timing remains **[PR]** or **[doc]**. Statements above were corrected in place.

1. **Counted work is the main rendering gate: confirmed, one detail corrected.** `terminal-work.spec.ts:102-140` has the sizes and multiples quoted. The "0 id reads" test (`chat-render-work.spec.ts:87-124`) has **20** history rows, not 1,000. The 1,000-row test counts classifier `update` calls. Not every fix has a count test.
2. **Skip-work tests are paired with still-renders tests: confirmed.** The same file edits row 9 after the zero-read check, and later cases cover the others. #1732's body says the React theme contract exposed missing citation names in its first version.
3. **Count cuts did not by themselves smooth long chats: confirmed, with weaker evidence than it reads.** 0.3.5 to 0.3.6 to 0.3.7 follow at 10,000: median 80, 83, 90 tasks of 50 ms or more; longest 202.6, 189.8, 177.4 ms. The 0.3.6 report says these are "separate serial cohorts" that cannot isolate the read fix, and the 0.3.7 report makes "no 0.3.6 to 0.3.7 speedup claim". Median maximum layout did fall, 47.6 to 34.1 to 24.0 ms. #1735's 40.6 to 13.7 ms is an *instrumented* tick; end-to-end "near 95 ms" is confirmed.
4. **"Largest measured gain is #1732": refuted.** #1732's numbers are right (100.5 to 63.5 tasks, 6.05 to 3.74 s, zero visits over 156 updates, on the PR's initial version). #1719 is far larger: completion 5,124 to 98 ms. #1966 (React JSON answers, 15.3 to 1.0 s of processor time) and #1930 (about 23 to 6.5 s) are also larger ratios on other workloads. #1732 is the largest for streaming plain text.
5. **No single long-task statistic is reliable: confirmed, and total time is not safe either.** #1728 figures are as quoted. The build #1728 produced measured 110.5 tasks / 8.14 s in its own PR and 100.5 / 6.05 s as the baseline in #1732 a day later: about 26% less total time for nominally the same build and journey **[inferred: unrelated commits and host load differ]**. #1728's own 9% gain is inside that drift. Compare only within one interleaved session, and treat single-digit percentages as unproven. In #1719 the count did not move (118 vs 119) while the longest task fell 31-fold, so the maximum was the one that mattered.
6. **History size and journey are both needed axes: confirmed.** 28.8 vs 177.4 ms in follow; 63.6 vs 214.4 ms in history reading, where 1,000 messages did show one long task per run. The 50,015,001 visits are in #1431's body.
7. **Timing advises, correctness and leaks gate: confirmed.** `run.ts` calls `console.warn` at 100 / 250 ms and asserts workers, `{intervals: 0, frames: 0}` and requested files. One memory gate exists in the example suite: under 20,000,000 bytes of post-GC heap growth over 10 rounds of mode switches (`browser-hygiene.spec.ts`).
8. **FPS and provenance work was a dead end: broadly confirmed, scope corrected.** #44 to #178 (13 to 31 October) is the custody, bundler and trace-decoder run. #179 to #203 include the functional matrix and the stock task-duration reports, the source of most numbers here, so "roughly 160 PRs" is too many. The whole effort was one month, not two. A headed calibration did compute a "conditional" feedback rate (`BENCH:docs/instrumentation.md`), whose timestamp origin was never established.
9. **The harness can be an O(N) cost: confirmed for structure, not for size.** `cd93934` is an 8-line change to a correctness harness, only for measured mode, with no cost given. The 0.3.7 report does say observer overhead "has not been isolated", and its whole-capture window includes the bench's own DOM scans.
10. **Budget ratchet: confirmed.** All 16 revisions of `budgets.json` were read; 455,793 to 471,712 is seven steps. #1928 (471,752, 40 over) and #1930 (1,290 bytes added, 67 spare, gzip about 143 kB) match. Not all steps were feature PRs. "Today's" 471,712 is a budget; #2009 measured 471,595.
11. **Scroll quality in px, frame waits, no retries, one real bug: confirmed.** Config and assertions match. #1785 gives 6 Firefox + 1 WebKit, and its fix fails 2 of 3 WebKit runs when disabled. The Firefox cause was inferred from a trace and an isolated page; it was never reproduced locally in the suite.
12. **No field telemetry for chat rendering: confirmed.** The "DevTools render report" (`devtools-render-report.ts`) is not a performance tool at all: it lists generative-UI element names, types and states, with one `tMs` stamp. See the telemetry nuance in section 7.

## Missed by the first pass

### 1. The quadratic completion bug was fixed, its guard deleted, and it came back as a 5-second freeze

This is the strongest lesson in the history, and the first pass missed both halves.

- **1 November, `6643790a1` #1431.** Exact-ID matching searched the whole transcript for every row of the final snapshot: 50,015,001 predicate visits at 10,000 messages. Fixed with an index and guarded by `libs/langgraph/src/lib/internals/batch-snapshot-work.spec.ts` ("reconciles a full 10,001-row values snapshot with linear predicate visits after restore and streaming").
- **21 November, `655833e13` #1685.** Angular moved to the framework-neutral session. The commit deletes that spec with the old bridge, along with `derived-publication-work.spec.ts` and `agent-empty-derived-work.spec.ts` (the #1437 guards). The replacement `libs/langgraph/src/runtime/message-reducer.ts` ran `state.messages.findIndex(...)` and `state.canonical.some(...)` for each incoming message, so a full snapshot was quadratic again **[code: parent of `37f7843d7`]**. No counted test covered the new path at scale. It shipped in the prerelease `v0.4.0-rc.1` (11 December).
- **12 December, `37f7843d7` #1719.** Found by a production follow run, not by a test. Three runs per build, 10,000 messages, 200 deltas: median completion **5,124 to 98 ms**, longest task **5,145 to 165 ms**, long-task count 118 vs 119. The changelog (`CHANGELOG.md:333`) lists it together with #1728, #1732 and #1735, but the PR body gives the numbers for #1719 alone and says "Angular row work is separate".
- **The fix:** `createMessageBatch(state, size)` builds the ID and generation maps once and only for more than one message, copies arrays lazily, and publishes one frozen state at the end. A single delta skips the index. New guard: 256 rows, fewer than `16 * N` id reads (`stream-projection.spec.ts`, "bounds history lookups while committing the final response and corrections"). `terminal-work.spec.ts` later added the 10,000-row budgets.

Lessons:
- Write work budgets against the *behaviour* (one final snapshot over N messages through the public entry point), not a private class, so that they survive a rewrite. When a change deletes a budget test, the same change must name its replacement.
- Keep at least one end-to-end run at an extreme size in the release checklist. The unit suite was green while completion took 5 s.
- Always report the longest task and completion time as well as counts. One 5-second task counts as one.

For b4app **[inferred]**: put counts at the edge a rewrite keeps (events applied to the model, then rows and blocks rebuilt), include the terminal snapshot and reload, and look for deleted timing or work suites when a transcript view is replaced.

### 2. React counted-render tests, and work counters built into production code

- `libs/react/src/chat/message-list.spec.tsx:1890` pushes the row id into an array on each call of `renderMessage`, clears it, streams one delta, and asserts `['b']` exactly. Asserting the *exact list* catches both extra work and a missed update in one line. `:322` does the same through append, removal and reorder: a row that stops being last renders once more, others not at all.
- `MessageListProps.renderMessage` documents the trap: it "must be referentially stable", since a new function each render re-renders every row. The SwiftUI equivalent is a fresh closure or a non-equatable value passed to every row **[inferred]**.
- `libs/content/src/markdown/projection.ts:103-114` exports an internal `ProjectionWork { visits, nodes, arrays, definitions }`, and `createProjection(work?)` increments it when one is supplied. The test projects an unchanged document twice and asserts more than 0 visits but **0 new nodes, arrays and definitions**, and the same root object. This is much sturdier than patching `Array.prototype` and separates "looked at" from "allocated". It is the best pattern here to port to Swift: an optional counter struct passed to the parser or projection.
- `measured-history.spec.ts:18-77` (chat unit test, #2009; 10,000 rows) streams 200 steps and asserts at each one that the public `messages` array is never read, that fewer than 128 history rows are read by index, **and** that the new text is on screen; then one public read costs exactly one materialisation. The fixed 128 bound is "independent of transcript size".

### 3. Structured (JSON) replies: measured, and still superlinear

Both the timed and counted suites use prose. The JSON path is recorded only in `docs/superpowers/specs/2026-12-22-generative-ui-design.md:635` and #1930:

| Case | Before | After |
| --- | --- | --- |
| React, 1,000 elements in 1,457 updates (one document per streaming message, #1966) | 15.3 s processor time | 1.0 s |
| React, 3,000 elements in 4,519 updates | not given | 11 to 15 s |
| Angular (not changed by #1966), 1,000 / 3,000 elements | 2.3 s / 24.3 s | not given |
| Dashboard of 1,000 rows in 40-character chunks (#1930, "rough", busy laptop) | about 23 s parsing | about 6.5 s |

Each update still visits every element, and the spec says preparing the same text as Markdown "in case it turns out to be text costs more than either". The guard (`libs/react/src/chat/chat-deep-json.spec.tsx:222-261`) counts calls of `createJson` across every prefix, in strict mode and not. It would not notice the remaining per-update walk. Benchmarks need a large structured reply as well as a long history.

The same spec (items 7 and 8, and #1966) records pathological *single lines*: one line of 2,000 spaces "froze the page for seconds" by a cubic pattern, now shortened to 128 characters before parsing. Long runs of one character deserve their own parser growth test.

### 4. `libs/answer-ui/experiments.md`, about 600 lines of recorded experiments

Not mentioned by the first pass. Its habits are worth copying: each table states what the interval starts and ends with and what it excludes; order alternates; raw observations from a loaded host are kept but labelled. Useful results:

- Suspending off-screen workers with 20 orders: 356.4 to 244.6 MiB (31%), about 40 ms to return. At 5 orders the saving was 4 MiB alone and 39 MiB in a run that overlapped other tests, so the document calls the benefit for short threads "uncertain".
- A two-worker pool at 20 active answers: 271.36 to 178.56 MiB (34%) and restore 23 to 3.3 ms, but "cold startup showed no consistent gain". Pooling is still not the chat default, because pooled answers share a failure boundary. A measured win was declined on isolation grounds.
- "Sub-millisecond differences should be treated cautiously."

### 5. The docs-site performance series has the best timing protocol in the repo

Outside chat rendering, but a method to copy (#1837, #1860, #1876): seven *paired* cold loads per case, alternating old and new production builds, 390 x 844 viewport with **4x CPU slowdown**, analytics stubbed, and a table that includes the cases that did not improve. They report "blocking" (sum of time beyond 50 ms over all long tasks), the lab form of Total Blocking Time. It has neither flaw above: a task split into two 45 ms pieces scores zero, and a 5-second task scores 4,950. Example (#1860, React Chat A2UI page): blocking 44 to 12 ms, initial peak 77 to 49 ms. I found neither this metric nor CPU slowdown in the chat-transcript benchmarks (the Answer UI compile step was measured at 6x). For b4app the native equivalent is time beyond the frame budget, summed ("hitch time"), over paired runs on the slowest supported device **[inferred]**.

Field vitals on the site are stored as weekly p75 LCP, INP and CLS beside a **sample-count** chart, whose description says to check counts before reading a percentile (`tools/posthog/insights/health-{lcp,inp,samples}.json`). Any b4app telemetry should show the count beside the percentile in the same way.
