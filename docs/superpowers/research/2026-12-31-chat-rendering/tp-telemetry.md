# Threadplane: telemetry, devtools and debug instrumentation

Repo read: `/Users/blove/repos/angular-agent-framework` at `ae616351a` (0.5.0-rc.9, 2026-12-31). Read only; nothing was built or run.

Labels: **[read]** = seen in source, a doc or a commit message. **[inferred]** = my reading of it. Test and benchmark results are the repo's own claims; I reproduced none of them.

## Short answer

Threadplane has five separate instrumentation channels, and none of them *collects* how well an ordinary chat streams or renders for a real user. (Corrected: the libraries do expose raw timestamps and one timing callback locally; see the paragraph under the table and "Missed by the first pass".)

| Channel | Where it goes | On by default? | Content? |
| --- | --- | --- | --- |
| A. SDK events `tplane:*` | App's sink, or `threadplane.ai/api/ingest` | Browser: no (opt-in). Node: the helpers are not disabled by default, but nothing is sent unless app code calls one | Closed allowlist in the Node client and at Threadplane's own ingest. **Not** applied to a browser app's own sink, endpoint or PostHog |
| B. "Growth" development collector and npm install collector | `threadplane.ai/api/growth/collect/...` | **Yes**, development builds and installs only; opt-out | Dev: milestones and duration bucket. Install: package/OS facts **and git name/email** |
| C. Product analytics: website and cockpit (docs demo app), PostHog | PostHog | Yes on the public site, with GPC/DNT/cookie opt-out | URLs scrubbed, no prompts |
| D. DevTools reports (`CustomEvent`) and the Chat Debug panel | Never leave the page | Development only | Reports: names and timestamps. Panel: full state |
| E. Offline benchmarks, work-count tests, bundle budgets, CI runner metrics | Developer's disk or CI log | By hand, or in CI | Recorded fixtures |

The notable absence: a search for `performance.now/mark`, `PerformanceObserver`, `Profiler`, web-vitals and TTFT found no measure of render time, frame time, dropped frames, long tasks, tokens per second or reveal lag in the shipped chat libraries, and no computed time to first token. The only duration the SDK *sends* is total `durationMs` per stream. Two local surfaces qualify this. (1) Sessions stamp `lifecycle.streamStartedAt` (first stream event), and Angular's `<chat>` stamps `CHAT_LIFECYCLE.inputSubmittedAt` and `messageCount`, so an app can subtract the two for a session's first run; nothing in the repo does. (2) Generated-UI blocks (`@threadplane/answer-ui`) have an optional `onEvent` callback with `elapsedMs` at `first-frame` and `ready`. Otherwise rendering performance is judged in channel E.

---

## 1. How it works today

### 1.1 Channel A: explicit SDK telemetry (`libs/telemetry`)

**Taxonomy** (`src/shared/events.ts:2-15`), seven events:

- Runtime: `tplane:runtime_instance_created`, `tplane:runtime_request_created`, `tplane:stream_started`, `tplane:stream_ended`, `tplane:stream_errored`
- Browser: `tplane:browser_provided`, `tplane:browser_chat_init`

**Allowed properties** (`parseTelemetryEvent`, `src/shared/ingest.ts:13-61`): `transport`, `surface`, `requestType`, `provider`, `model`, `errorClass`, `angularVersion`, `durationMs`, `sample_weight`.

- Strings are at most 128 characters with no control characters. `durationMs` is 0 to 86,400,000.
- `parseTelemetryEvent` runs in the Node client (`src/node/client.ts:53-61`) and in the website's `/api/ingest`. The **browser** service does not call it: `capture()` passes whatever properties it is given, plus `sample_weight`, to the app's sink, endpoint or PostHog (`src/browser/service.ts:69-98`).
- An unknown property is dropped; a malformed known one rejects the event.
- Getters are never executed; hostile proxies return null.
- `requestType` is a free string to the validator; each adapter has its own list. AG-UI: submit, resume, retry, regenerate, edit, client-tool-continuation (`session-instruments.ts:11-17`). LangGraph: submit, resume, continue, retry, fork, reconnect, join, join_queued, enqueue (`session-hooks.ts:24-26`). The shared label helps grouping, but the vocabularies differ, and it is on `runtime_request_created` only, not on `stream_ended`, so a duration cannot be split by request type without joining events.
- An error becomes a short label and the message never travels. The label is not one thing: the generic helpers send the JavaScript class name; LangGraph sends `AgentError.kind` (connection, auth, server, interrupted, aborted; `session-hooks.ts:261`); AG-UI sends the constants `Error`, `InterruptedError` or `UnknownError`.

**Not collected by design**: messages, prompt, thread id, assistant id, API URL, error text (the forbidden list in `tools/posthog/telemetry-contract.ts`; the demo's sink also blocks four of them itself, `examples/chat/angular/src/app/shell/runtime-telemetry.ts`). That forbidden list is used by the contract spec and the daily live-data check; it is not a runtime filter in the SDK. What keeps content out of the browser path is that the adapters never put it in the payload.

**Flow**: session, then `createInstruments` (`libs/ag-ui/src/runtime/session-instruments.ts`) or its equivalent in `libs/langgraph/src/runtime/create-session.ts` (settle path about :1800-1860), then the sink, then optionally the browser or node service, then ingest.

- Every hook is in try/catch and async rejections are swallowed (`session-instruments.ts:251-266`).
- Duration is `Date.now()` from request to settle (`:298-324`), a wall clock that can jump.
- The two adapters treat a stop differently. LangGraph's `settle` sends nothing for an aborted run; AG-UI's `request` end callback maps every outcome except error and interrupted to `stream_ended` (`session-instruments.ts:313-324`). So stops are either invisible or counted as normal ends, and never labelled **[read; traced in verification]**: AG-UI's cancel aborts the handle, `handle.done` settles with `result.outcome` = `aborted`, and `attempt.ended('aborted')` falls to the `else` that sends `stream_ended` (`create-session.ts:1005, 1045-1051, 1150-1155, 1975-1984, 2254, 2588-2594`). No spec pins this.
- The instruments notice the first qualifying event (`:357-362`) only as a "transport connected" milestone, and only when a development collector is present. The *session* does keep the time: `lifecycle.mark('streamStartedAt')` runs on the first event (AG-UI `create-session.ts:1098`; LangGraph `create-session.ts:2878`). It is once per session, epoch ms, and local; no TTFT is derived from it.

**Consent**: the browser service is inert unless `provideThreadplaneTelemetry({ enabled: true })`. An adapter's own `telemetry` option is a second, separate opt-in: a function given to the session, with no sampling or filtering. Delivery tries sink, then endpoint, then the deprecated PostHog key (lazy import). Node sends only where app code calls a capture helper (README, "Node capture is explicit"); `DO_NOT_TRACK`, `TPLANE_TELEMETRY_DISABLED` and CI turn it off (`env.ts:14-29`). Ids are random, per process, memory only (`anon-id.ts`).

**Sampling**: rate with `sample_weight = 1/rate`. Node hashes the anonymous id (FNV-1a), so a process is wholly in or out. The browser rolls `Math.random` **per capture** (`src/browser/service.ts:69-77`), so a sampled stream can report a start and no end, which breaks any per-run ratio **[inferred]**.

### 1.2 Channel B: development and install collection

**Development collector** (`libs/telemetry/src/browser/development/`):

- Five milestones, each first occurrence only: `transport.connected`, `runtime.first_stream_completed`, `thread.persisted`, `interrupt.handled`, `generative_ui.rendered`; plus `runtime.session_started`.
- Properties: integration, package name, version, `durationBucket` (`lt_1s`, `1s_to_5s`, `5s_to_30s`, `30s_plus`; `collector.ts:91-104`).
- Gates (`runtime.ts:61-98`): Angular dev mode, no server rendering, not `navigator.webdriver`, two local opt-out switches, and never when the app supplied its own `telemetry` option, `false` included.
- Bounded transport: 10 s minimum interval, 50 pending, 20 per request, 3 attempts with backoff, 3 s deadline, Retry-After honoured, response at most 32 KiB, no polling when idle, no promise of delivery at unload.
- `getDevelopmentCollectionDiagnostics()` returns local counters (acknowledged, failures, discarded, pending): the telemetry reports on its own health.
- Scripted (fake) runs do not count as milestones; the code says such a run "proves nothing" about a backend. They are **not** excluded from channel A: `tell()` / `report()` for request, start and end are not conditional on `scripted`, so an app with a telemetry sink receives them unlabelled.
- React apps get no development collector: a session made outside Angular "is given no collector and reports nothing" (`libs/telemetry/README.md`).

**Install collector** (source in `libs/telemetry/install/*.cjs`, but shipped in and run by the postinstall of `@threadplane/angular`, `@threadplane/langgraph` and `@threadplane/ag-ui`; the published `@threadplane/telemetry` declares no install script): the npm postinstall sends package, version, OS, arch, node, CI evidence, a persistent installation id, **git name and full email, and repo owner**. It is disclosed in the READMEs and opt-out by `DO_NOT_TRACK` or `TPLANE_TELEMETRY_DISABLED`. Unlike the Node client, CI does **not** disable it: `install/policy.cjs` labels a CI install and still sends. Its stated purpose is founder outreach. It is the opposite trust posture to channel A, in the same source library. **A caution, not a model.**

### 1.3 Channel C: cockpit and website

- `libs/cockpit-telemetry`: nine `cockpit:*` events (recipe opened, mode switched, code copied, first message, transport connected, thread persisted, interrupt handled, component rendered, activation complete). "Activation" is all five runtime signals inside 30 minutes. PostHog persistence is memory only; autocapture, recording, surveys and flags are off.
- `apps/website/src/lib/analytics/*`: about 30 marketing events. `privacy.ts` honours GPC, DNT and an opt-out cookie, scrubs URLs and uses an exact host allowlist. `engaged-time.ts` counts visible time only (10 s and 30 s). `pre-analytics-beacon.ts` counts people who leave before the SDK loads.
- **Contract as code**: `tools/posthog/telemetry-contract.ts` gives each event's required and allowed properties and breakdowns. Dashboards are code and are checked against it. `live-quality.ts` samples real events daily (`.github/workflows/posthog-quality.yml`) and says "Zero samples do not establish healthy collection".
- The only real-user performance numbers anywhere are the website's weekly **p75 LCP, INP and CLS, shown with sample counts**. Not the chat.

### 1.4 Channel D: DevTools reports

**Run report** (`libs/angular/src/devtools/devtools-emitter.ts`; React equivalents). A window event `threadplane:devtools` carries `{v, agent, adapter, seq, eventType, wrote, tMs}`: which wire event caused which signals to change.

- Names only, never values; closed vocabulary (`:13-20`). `wrote` comes from comparing snapshot fields by identity (`session-instruments.ts:367-388`).
- Nested begin/end pairs join the outer report; an empty report is not sent; dispatch errors are swallowed.
- `seq` and the agent id survive a thread switch.
- `tMs` is `performance.now()` at the start. **No duration**, so it gives order and arrival gaps, not cost.
- The consumer is a separate browser extension (not in this repo; not read).

**Render report** (`libs/angular/chat/src/lib/devtools/devtools-render-report.ts`, `libs/react/src/render/devtools.tsx`): `{v, kind:'render', surface, seq, registry, elements:[{key,type,state}], tMs}`, states mounted, fallback, unresolved, hidden.

- Coalesced over 50 ms, deduplicated by JSON signature, and capped at 500 registry names, 2,000 elements, 128 characters (an over-long name is dropped, not cut).
- The payload is a lazy closure, so the cost is paid only at a flush.
- It says *what* mounted; not how long it took or how often it re-rendered.

**Scripted runs** (`devtools-scripted-runs.ts`): the extension can arm a fake run. Limits are 8 runs, 5,000 items, 2 MiB, 10 minutes. It acknowledges each as armed, consumed, expired, disarmed or rejected. One store per page through `Symbol.for`.

**A2UI findings** (`a2ui-message-reports.ts`, `libs/angular/a2ui/src/message-report.ts`): why a generated-UI message was not drawn. The latest 100 messages, 50 findings each with errors first and an omitted count, source cut to 500 characters. Shown on the console (#1915) and as a tab reading "A2UI · N failed" (#1917). Absent from production builds.

### 1.5 Channel D: the Chat Debug panel

Angular: `libs/angular/chat/debug/src/lib/compositions/chat-debug/*`, a small launcher with lazily imported inspectors. React: `libs/react/src/debug/chat-debug.tsx`.

| Tab | Fed by | Shown when |
| --- | --- | --- |
| Timeline | The agent's **saved checkpoints** (`timeline-inspector.component.ts:208-235`), newest first | `checkpoints()` is a list |
| State | `state()` as JSON | Always |
| Decisions | `AgentDecision` records: name, version, outcome, probabilities, model, request id, **`latencyMs`** (#1864) | `decisions()` exists |
| A2UI | The findings record | There are findings |

The Timeline is *not* an event or performance timeline: it is a list of saved states with a diff. The documented diff compares the selected row with the newer row above it ("2 → 1"; `chat-debug.mdx`). That reads backwards in time and is documented as intended. `debug-checkpoint-card` has badges for duration and token count, but `toDebugCheckpoint` (`debug-utils.ts:9-14`) never fills them: dead slots.

`latencyMs` on a decision, `reasoningDurationMs` (below) and a tool activity's optional `durationMs` are the per-step durations a person can see. `latencyMs` uses the monotonic `performance.now()` (`libs/middleware/src/langgraph/decisions/decide.ts:187-189`).

React bounds everything it shows: 32 KiB view, 131 KiB owned, depth 6, 200 entries, 2,000-character strings, never runs getters or `toJSON`, and refuses to diff a truncated input (`bounded-value.ts`, `state-diff.ts`). Angular's State tab prints the whole state as JSON with no bound (`debug-state-inspector.component.ts:30`), and its Copy stringifies all of it: the debug tool can itself become the slow thing on a large thread **[inferred]**.

### 1.6 User-visible timers

`libs/langgraph/src/runtime/reasoning-timing.ts`: "Thought for N s" is measured on arrival, from the first publication holding only reasoning to the first with text, a tool call or completion. Reasoning first seen already settled (saved history) stays **unmeasured**, not zero. The clock is injected, read at most once per publication, and nothing is stored or sent. An honest small design. AG-UI has its own equivalent (`libs/ag-ui/src/runtime/reasoning-clock.ts`), so it is not LangGraph only.

It is not the only timer (corrected). A running tool group shows elapsed time, ticking once a second and only while it runs: React `useElapsed` (`libs/react/src/chat/tool-activity.tsx:369-384`), Angular `chat-tool-activity.component.ts:455-475`. A tool row also shows `durationMs` when it has one.

### 1.7 Channel E: how performance is actually measured

- **Transcript profiler**, `libs/answer-ui/e2e/transcript.ts` (841 lines, `nx run answer-ui:profile-transcript`). The most complete harness. It drives the *built* React and Angular chats in Chromium against the real graph with recorded model replies (one replay is 12 characters every 60 ms), at 1, 5 and 20 blocks. It records task, script, layout and style time (CDP), long-task count and ms, DOM mutation batches, messages to and from workers, heap after GC, renderer RSS and idle CPU. `--first-frame` measures from **the token that opens a fence to its first usable frame**, by teeing the live response stream; `--network 4000x150` shapes the link. `--control` repeats the conversation with the blocks left as quoted code, which its comment calls "the cost of the transcript alone"; it reports `taskMsPerEvent` and `scriptMsPerEvent` per stream event. This is the nearest thing to a benchmark of ordinary streaming chat, limited to 1, 5 and 20 answers by default.
- **Conversation benchmark**, `libs/answer-ui/BENCHMARK.md`: 1, 5 and 20 interactive answers, both frameworks, cold and warm first control, 40 warm edits, restore after scrolling back, memory, teardown to zero workers, timers and frames. Targets under 100 ms input p95 and 250 ms restore p95; hardware timings **warn, never gate** (the correctness half, `e2e-conversation`, does run in CI: `ci.yml:728`); investigate a median rise over 10%. "Paint opportunity" is the second animation frame after the expected DOM change, and the doc says it cannot observe physical presentation.
- **Matched tool benchmark**, `tools/tool-rendering-benchmark/`: the same scripted tool run through Threadplane, assistant-ui, CopilotKit and shadcn. Measures presentation (visible words, turn height, repeated facts, overflow), not speed, and deliberately does not rank.
- **Work-count tests** (section 3).
- **Bundle budgets**: `scripts/footprint/budgets.json` (Angular 471,712 and React 384,872 initial bytes).
- **CI runner metrics**: `.github/actions/runner-resources/measure.cjs`: busy CPU-seconds and peak RAM per browser job, in the job summary, and "Observability must never change a test result".

---

## 2. History

| Date | Commit / PR | What | Lesson |
| --- | --- | --- | --- |
| 04-05 | `34378c4b4` | First ChatDebug: timeline, state, diff | Began as a state inspector and never became a performance tool |
| 05-11 | `4f2941c3e` #249 | Floating launcher with an extension/slot API | The slot API and its primitives were later removed |
| 05-11 | `7d0d5ed1a` | Persistence never wrote: the effect returned before reading its signals, so never re-ran | Found by a browser check, not unit tests |
| 05-13 | `f33826340` .. `b3e8076ca` | Telemetry library with a permanent "silent unless enabled" test | Make the privacy promise a test |
| 05-13 | `88397644a` | npm postinstall with opt-out notice | Start of the opt-out line |
| 05-15 | `82dbfa02a`, `43e367999`, `e5a87df6e` | Live ingest proxy; packaging fix | Working in the monorepo is not working when installed |
| 05-16 | `ce93500b5` #359 | Panel shifted by 420 px, reacting to its own published size | Whoever publishes layout must not read it back |
| 05-16 | #387, #395, #400, #405 | Contract guardrails, live check, daily schedule, smoke test | A static contract does not prove events arrive |
| 05-18 | `4f72ac7c1` #429, `e54de6aac` #431 | Install context added, then removed in the next PR | Collection reversed at once |
| 09-04 | `0de706e43` (#1007) | Automatic install and dev-progress collection for outreach | 88 files, +5,358 lines, with its own retry, identity and consent machinery |
| 09-04 | `06af0aa1e` | Automated browsers excluded | Your own tests are your noisiest users |
| 09-17 | `3955621a7` #1101 | Session reported on creation; the publish-time bundle check had failed on main since v0.1.0 (2026-09-08), so about nine days | A check that runs only at publish time breaks unseen between releases |
| 09-18 | `23120d1fc` #1111 | Version constants stale by three releases (0.0.66 vs 0.2.0), in source checkouts only; "Published artifacts are unaffected" | Derive the version from the build |
| 10-26 | `b49f29734` #1109 | Weekly report: every row "Unavailable"; 9 of 13 insights refused | Dashboards rot unseen; test the read side too |
| 10-27 | #1203, #1204, #1215 | DevTools emitter, scripted runs, render report | Names not values; coalesce |
| 10-31 | `76a86af7e` #1407 | Bounded state comparison (React) | An inspector needs limits |
| 11-04 | `1c22d08bc` #1437 | Redundant empty publications avoided | Counting publications finds wasted renders |
| 11-05 | `f34eca5f5` | Tail update of a 10,000-message transcript: 15,007 message reads to 7 | See section 3 |
| 11-20, 11-21 | `655833e13` #1685, `6b61c7191`, `2cc09f0f9` | Telemetry moved out of the startup chunk (15 kB to 0, for an app using only a chat primitive; a side effect of deferring the renderer); separate `/browser/development` entry after `ng serve` failed without posthog-js | Instrumentation has a startup cost and dependency risk |
| 11-21 | #1692, #1696 | Debug and telemetry loaded on demand | Same |
| 12-11 | `0b8a2dccf` #1707 | zod out of the chat bundle | Gated since |
| 12-12 | `e9ac859b1` **#1715** | The posthog spec read a source file deleted in #1685, so failed with ENOENT on main. Now checks both adapters' event unions | A check that reads a path must run when that path moves; cover *every* emitter |
| 12-13 | `8c1de6804` #1732, `11110a8f5` #1735 | History skipped in reconciliation; run state no longer refreshes rows | Each landed with work-count assertions |
| 12-14 | `4cd5622eb` #1757 | A fixed 80 ms wait against the 50 ms coalescing window was flaky | Poll for the state, never sleep near a window |
| 12-22 | `e29cfbf83` **#1864** | Named decisions with outcome, probabilities and latency in the panel | A decision should explain itself; `decide` fails open |
| 12-22 | `3b1e8ddc9` #1890 | Inspectors deferred until the panel opens | |
| 12-23 | `8a50171ef` #1916 | One developer-tools factory and one store per page; limits made plain literals because bundlers kept computed ones in production | Stripping is only real if checked |
| 12-23 | `5981cb9c9` #1920 | Budgets raised for a feature: 467,835 to 471,712 bytes | A budget is a recorded decision, not a wall |
| 12-24 | `ffa4e2b7b` **#1915**, `321a632e3` **#1917** | Say why a generated message was not drawn, on the console and in the panel | A silent fallback is a support burden |
| 12-26 | `b237f3b52` #1969 | Runner CPU-seconds and peak RAM | Measure the measuring machine |
| 12-29 | `13a07fe4e` #2010, #2011, `ccf3d5ec5` #2015 | Traffic filters, privacy, Web Vitals dashboards | Percentiles with sample counts |
| 12-29, 12-31 | `9b8ae38bf` #2004, `d1ddece25` #2050 | Long-conversation benchmark; animation frames released on teardown | The leak fix and the teardown check landed together |

(All dates are 2026.)

---

## 3. Performance techniques in use

| Technique | Problem | Effect the repo states |
| --- | --- | --- |
| **Count work, not time**: getters and spies count message reads and classifier updates (`chat-render-work.spec.ts`, `measured-history.spec.ts`, `partial-args-bridge.performance.spec.ts`) | Wall-clock assertions flake on shared CI | 15,007 to 7 reads at 10,000 messages, and also 7 at 20 messages, so constant when measured. The spec's own bound is `<= 100` reads, not 7, and since `c4ac698a8` (#1569, 2026-11-12) its large case is 2,000 messages, not 10,000. 0 history classifier updates across 1,000 messages for one tail token. Each streamed character parsed exactly once, duplicates included |
| 50 ms coalescing plus signature dedupe of render reports | A report per token would swamp the page | No number found |
| Lazy payload closure | Building a report nobody flushes | No number found |
| Identity diff of snapshot fields | Deep compare per event | No number found |
| Dev-only code folded away, with a bundle check | Diagnostics shipped to users | Production bundle lacks the marker strings |
| Telemetry split out of startup | Apps using only a chat primitive carried it in a startup chunk | 15 kB to 0 for those apps; the minimal chat app is unchanged at 1,071 kB |
| Bounded queues, deadlines, no idle polling | Telemetry becoming load | By construction |
| Workers only for on-screen answers | 20 interactive answers | Settles to 1 worker in view, 0 off screen; input p95 about 17 ms and restore p95 88 to 95 ms on an M1 Max, one advisory run. Startup still peaks at 20 workers |

The authors are careful about scope. The 15,007 to 7 result is described as deterministic work-count evidence, "not a native latency, CPU-time or FPS claim", and native measurement is "parked".

---

## 4. UI and UX behaviours and rules

- The debug launcher exists only in development or with an explicit build flag (`chat-debug-gate.ts`), and its dot shows streaming.
- A tab appears only when there is data for it; the owner's chosen tab is kept even while unavailable. No history and an empty history are different: no tab versus an empty timeline.
- "Unknown/unavailable must never become an observed empty object" (`libs/react/src/debug/types.ts:46`).
- Copy copies exactly the bounded text shown.
- Late data is dropped by ownership tokens (`contextKey`, `pageGeneration`, `rowKey`), so one thread's state never appears under another.
- Replay and Fork only *ask*; the app decides.
- Dock left, right or bottom, with keyboard resize, saved size and reserved space so the composer stays visible. Escape closes the topmost thing first. Focus moves only on a deliberate open. Reduced motion and 44 px touch targets are respected.
- A failure message in the chat stays short; the detail (line, component, path, source) goes to the console and panel. Findings put errors before warnings and say how many were left out.
- A thinking time is shown only if it was observed.

---

## 5. How it is tested and measured

- **Silence test** (`browser-silence.spec.ts`), headed a permanent contract: analytics must not even be imported when not enabled; do not fix the test, fix the import. Cockpit has its own.
- **Bundle tests with a positive control** (`verify-devtools-bundle.mjs`, `devtools-bundle.spec.ts`): production must *lack* the marker strings and development must *contain* them, so a renamed marker cannot pass by accident.
- **Zero side effects** (`verify-development-bundle.mjs`): production, SSR and import-only do no storage, identity or fetch; an emitted batch is parsed by the server's real parser.
- **Contract test**: insights, breakdowns and filters must be registered, forbidden properties never allowed, and both adapters' unions must equal the registered events (#1715).
- **Live check**, daily, on sampled real events.
- **Devtools end to end** (`examples/chat/angular/e2e/debug-devtools.spec.ts`): docks, resizes and Escape order in a browser. The layout and persistence bugs were found this way.
- **Work-count tests** in ordinary CI. The strongest set is in LangGraph's runtime, not the UI (see "Missed by the first pass"). A few ordinary specs do assert generous wall-clock ceilings (`answer-ui/src/correction.spec.ts:412` under 500 ms, `middleware/.../conversation-state.spec.ts:141` under 250 ms, `hero-mode.component.spec.ts:204` under 400 ms), so "time never gates" is true of the benchmarks, not of every test; browser **timings** are in hand-run benchmarks on an idle machine, with trials rotated, machine and browser recorded.
- **Not found**: any test or budget on frame time, long tasks or TTFT for the ordinary markdown chat in CI. The profiler reports long tasks but does not gate them.

---

## 6. Lessons (platform-neutral)

1. **Name the channels and keep them apart.** Local diagnostics, developer profiling, consented aggregates and offline benchmarks have different rules. Threadplane's clean parts are clean because each has one contract; its uncomfortable part (git email at install, for outreach) shares a package with content-free SDK events.
2. **Make content impossible, not discouraged.** A closed allowlist of property names, types and lengths, applied where the event is built and again where it is received (Threadplane does both for Node only; its browser service forwards unfiltered properties, a gap not to copy), with a forbidden list tested never to appear. Error class, never message.
3. **Turn the promise into a test.** The silence test and the zero-side-effects bundle test are stronger than a policy.
4. **Telemetry must not be able to hurt the chat.** Never throw, never await on the hot path, bound the queue, deadline the send, do not poll when idle, accept loss.
5. **It has a startup cost too.** Deferring the renderer pushed 15 kB of telemetry into the startup chunk of apps that never render a spec, found by measuring the bundle. Load instrumentation on demand and budget it.
6. **Compile dev-only diagnostics out and prove it with a positive control.** Bundlers silently kept computed limits.
7. **Report names, not values, and causes, not just effects.** "This wire event changed these fields" is compact, private, and answers why the UI updated.
8. **Coalesce and deduplicate anything driven by tokens** (50 ms, by signature), and build the payload lazily.
9. **Give every inspector hard limits and say what was omitted.** Bound bytes, depth, entries and string length; refuse a diff on truncated input. React did this; Angular's State tab did not.
10. **Unknown is not zero and not empty.** Unobserved reasoning time stays absent; a missing history differs from an empty one; "zero samples do not establish healthy collection".
11. **Assert work counts in CI and measure time by hand.** Counting reads, parses or re-renders is deterministic, catches O(n) per token, and stays green on a busy machine. The best-documented improvement (15,007 to 7) is of this kind. Test the same count at two sizes to show it is constant.
12. **But work counts do not tell you it feels smooth.** They say so themselves. A second layer is needed: frames, hitches, main-thread time.
13. **Measure from the user's moment.** The best metric in the repo is "token that opens the fence to first usable frame". Others of that kind: send to first visible text, last token to settled layout, scroll-back to usable.
14. **Benchmark the built app with recorded replies at a realistic cadence**, at 1, 5 and 20 (and very long) sizes, cold and warm, and check teardown to zero timers and frames. Record machine and revision, rotate order, warn instead of failing on time.
15. **Say what a number cannot show.** Theirs state that a paint opportunity is not a presented frame and that one run cannot prove no leak.
16. **Stamp the moments you already pass through.** The session stamps the first event and `<chat>` stamps the submit, but on two objects, once per session and per latest submit, and nothing subtracts them or sends the result. Record both on one per-turn record so TTFT exists for every turn.
17. **Record duration as well as start.** `tMs` alone gives order, not cost.
18. **Exclude fakes, robots and yourself**: scripted runs, `webdriver`, CI and contributor installs, internal traffic.
19. **Sample whole runs or sessions, never single events**, and carry the weight. Prefer first-occurrence milestones, buckets, and percentiles with sample counts.
20. **Beware who is missing.** Visitors who left before the SDK loaded were invisible; sessions with one event read as zero seconds. For a chat, the runs that hang or are stopped are the ones a "completed" event never reports.
21. **Test the read side.** Every row of a weekly report was "Unavailable"; a publish check had failed for about nine days, across a release line. Unread telemetry is a cost with no return.
22. **One definition per event and one version source.** Duplicate unions, twin Angular and React copies marked "change them together", hand-kept version constants and a contract test tied to a file path all drifted or broke.
23. **Monotonic clock for durations.** The stream duration and all lifecycle stamps use the wall clock, so sleep or a clock change corrupts it **[inferred]**.
24. **Explain failures where the developer already looks** (console and panel) and keep the user's text short.

### What this suggests for b4app **[inferred]**

b4app's `Sources` and `Apps` have no `OSSignposter`, `os_signpost` or MetricKit (searched). It does have opt-in `ParserTimingTests`, `CodeColouringTimingTests` and `StreamingTickTimingTests`. It has one owner and a private, content-heavy product, so growth telemetry has no use here. In order:

1. **Local signposts and counters**, compiled in and cheap, for: send, first token received, first token drawn, each reveal tick, parse, layout, turn settled. Durations and counts only.
2. **Work-count tests** in ordinary CI: rows re-evaluated, blocks re-parsed and bytes parsed per tick, equal at 20 and 1,000 or more messages.
3. **A replay harness** with recorded replies at real cadence, run by hand: hitches, main-thread ms per tick, reveal lag, memory.
4. **A small developer panel**, local flavour only, bounded: TTFT, tokens/s, reveal backlog, worst frame, rows drawn, last cause of update.
5. Only then, if wanted, **opt-in, content-free per-turn summaries** to the owner's own hub: closed allowlist, bucketed or percentile, stops and failures included, sampled per turn.

---

## 7. Open problems and weak spots in Threadplane

- **No field performance data is collected for the chat**: no TTFT, throughput, frame, hitch or transcript-size measure is sent. Submit, first-event and message-count values exist locally and are unused for this. A regression in feel would arrive as a complaint.
- The profiler and benchmark centre on Answer UI blocks. The profiler's `--control` run streams the same replies with no live block, at up to 20 answers by default; I found no timed run of a very long (hundreds or thousands of messages) plain-markdown transcript, only work-count tests.
- Stopped runs send no terminal event in LangGraph and, by its mapping, a plain `stream_ended` in AG-UI, so abandonment is not visible and the two adapters' figures are not comparable.
- Per-capture browser sampling can split a run's pair of events.
- `cockpit:activation_complete` sends `duration_ms`, but its contract allows only `capability` (`activation-aggregator.ts:34-37`). `sampleRate` in the cockpit config is unused.
- Angular's State inspector is unbounded; checkpoint duration and token badges are never filled; the diff reads newest to older.
- Angular and React copies of the scripted-run and report code are kept in step by comment.
- Opt-out collection of git identity at install conflicts in spirit with the content-free contract beside it.

## What I could not find or did not check

- The browser extension that consumes `threadplane:devtools` is not in this repo.
- No stored results from `profile-transcript`, and no measured overhead for the DevTools emitter or render report.
- The real contents of PostHog; I saw only code and docs.
- I did not run any test, build or benchmark, and read the plan `2026-08-31-threadplane-runtime-analytics-v1.md` and the devtools plan only in part.

---

## Verification

Second pass, 2026-12-31, by an independent reader against `ae616351a`. Statements above were edited where they stood. Nothing was built or run, so "15,007 to 7" and the benchmark tables remain the repo's own numbers.

1. **"No shipped chat library measures TTFT or render time; the only production number is `durationMs`." Corrected.** True that no TTFT, frame time, throughput or reveal lag is computed or sent. False that the first-event time is thrown away: `lifecycle.streamStartedAt` keeps it (`libs/ag-ui/src/runtime/lifecycle.ts:10-37`, marked at `create-session.ts:1098`; LangGraph marked at `create-session.ts:2878`), and `CHAT_LIFECYCLE` has `inputSubmittedAt` and `messageCount`. `@threadplane/answer-ui` ships `onEvent` with `elapsedMs` at `first-frame` (`libs/answer-ui/src/binding.ts:64-98`).
2. **"Privacy is enforced structurally by a closed allowlist." Corrected.** Confirmed for the Node client and the server ingest. The browser service never calls `parseTelemetryEvent` (its only non-test callers are `node/client.ts` and `apps/website/.../api/ingest/route.ts`), so a custom sink, endpoint or PostHog gets the caller's properties as given. The forbidden list is a test and audit list. `model`, `provider`, `requestType` and `errorClass` are free strings up to 128 characters, so the allowlist limits names and size, not meaning.
3. **"Work counts guard CI; 15,007 to 7." Corrected in detail.** The commit message says exactly that, with the "not a native latency, CPU-time or FPS claim" caveat. Today's test runs 20 and 2,000 messages and asserts `<= 100` (`chat-shared-template-reads.spec.ts:333-372`), so a regression from 7 to 90 passes. `chat-render-work.spec.ts` does assert 0 historical classifier updates over 1,000 messages (500 assistant classifiers), and `partial-args-bridge.performance.spec.ts:55` asserts parsed characters equal the argument length with every update sent twice.
4. **"Time is measured by hand and never gates CI." Corrected in detail.** `transcript.ts` measures as described (fence to frame, long tasks, CDP task, script, layout and style time, heap; 12 characters every 60 ms, per its comment). The p95 targets only `console.warn` (`e2e/conversation/run.ts:235`). But the correctness half runs in CI, a few unit specs have wall-clock ceilings, and `--control` measures the transcript without blocks.
5. **"DevTools reports carry names, never values, and a start stamp but no duration." Confirmed.** `devtools-emitter.ts:88-134`; render caps and the 50 ms window at `devtools-render-report.ts:38-44`; signature dedupe in `flush`. Nuance: React's deprecated `useAgentDevtools` hook reports only four fields and labels changes `run:start`, `run:end` or `snapshot`, not the wire event (`libs/react/src/debug/agent-devtools.ts`).
6. **"Dev diagnostics are proved absent with a positive control." Confirmed.** `verify-devtools-bundle.mjs` asserts each marker present with `ngDevMode` undefined and absent with it `false`, and that production is smaller. The #1916 message says the limits became plain literals because "production bundles kept the computed ones". The silence spec makes importing `posthog-js` throw.
7. **"Instrumentation had startup costs unnoticed until measured." Corrected.** The 15 kB applied to an app using only a chat primitive, and arose "once chat deferred its renderer"; the minimal chat app did not change (1,071 kB). It was not a cost every app paid. The `posthog-js` `ng serve` failure (`2cc09f0f9`) is confirmed. The mechanism is worth keeping: a bundler emits a chunk for every parsed `import()`, used or not, and a shared dependency can then land in the eager chunk.
8. **"The Debug panel inspects state, not performance; badges never filled; Angular unbounded." Confirmed.** `debug-utils.ts:9-14` returns only `node` and `checkpointId`; the card's `duration` and `tokenCount` have no other writer; `debug-state-inspector.component.ts:30` is `state() | json`. React limits confirmed (32,768 and 131,072 bytes, depth 6, 2,000 characters).
9. **"Contracts and reports rotted unseen." Confirmed for #1715, #1109 and #1111; corrected for #1101.** The publish check failed from v0.1.0 (2026-09-08) to 2026-09-17, about nine days, not "months". The stale constants affected source checkouts only.
10. **"Sampling is per capture; stops are unlabelled and differ between adapters." Confirmed, and now traced.** `service.ts:73`; LangGraph's `stop()` uses `detach('aborted')` and never reaches `settle`, and `settle` also skips `aborted` (`create-session.ts:1830`), so a stopped run leaves a `stream_started` with no end; AG-UI sends `stream_ended`. A new LangGraph attempt that replaces a running one also detaches it silently (`beginAttempt`, about `:3221`). At a browser sample rate r, both ends of a run survive with probability r squared **[inferred arithmetic]**.
11. **"Unknown is distinct from zero." Confirmed.** `reasoning-timing.ts`: `timing = settled(message) ? { index } : { index, startedAt }`; the clock is read at most once per publication through `at ??= now()`.
12. **"Install telemetry sends git identity from the same package." Corrected.** Payload confirmed (`collector.cjs`, `git-context.cjs`: display name, email, repository provider and owner). It is *run by* the angular, langgraph and ag-ui packages, not by `@threadplane/telemetry`, and it still sends from CI.

## Missed by the first pass

### A. Lifecycle timestamps: the shipped, public timing surface

Three small observable objects exist beside the chat's state. They came with cockpit instrumentation (`c06de8c17`, #351, 2026-05-15) and reached the framework-neutral sessions in `36a1d0660` (#1651, 2026-11-19).

- **Session / agent** (`libs/ag-ui/src/runtime/lifecycle.ts`, `libs/langgraph/src/runtime/lifecycle.ts`, `libs/angular/src/agent-lifecycle.ts`): eight epoch-ms values, null until they happen: `streamStartedAt` (first event on any run's stream), `streamErrorAt` (`{at, kind}`), `interruptReceivedAt`, `interruptResolvedAt`, `threadCreatedAt`, `threadPersistedAt`, `toolCallStartedAt`, `toolCallCompletedAt`. "Nothing here is stored or sent." Error and `interruptResolvedAt` keep the latest value; the rest keep the first. A session serves one thread, so nothing resets; Angular's facade returns to null on a thread switch.
- **`CHAT_LIFECYCLE`** (`libs/angular/chat/src/lib/lifecycle.ts`): `componentReady`, `firstMessageSent`, `messageCount`, `inputSubmittedAt` (`Date.now()`, set just *after* `submit()` is called, `chat.component.ts:1590-1613`).
- **`RENDER_LIFECYCLE`** (`libs/angular/render/src/lib/lifecycle.ts`, `render-lifecycle.service.ts`; for generated UI, only under `provideRender`): `firstMountAt`, `mountCount`, `lastMountAt`, `lastStateChangeAt`, `lastHandlerInvokedAt`. A live **mount count** is a production work counter of the kind the tests use.

Design worth copying: the #1651 message says the timestamps "are kept apart from the snapshot, so they cause no transcript render and no existing snapshot comparison changes". Marks only set a dirty flag; `flush()` runs after the snapshot listeners, notifies once per batch and swallows listener errors. External instrumentation reads these signals (`libs/cockpit-telemetry` does, through `AgentLifecycleRegistry`), so the chat never calls an analytics SDK.

Limits: first occurrence per *session*, so it cannot give TTFT for turn two onward; it marks the first event (AG-UI includes `RUN_STARTED`), not the first visible text; wall clock; no "first drawn" or "settled" stamp. **For b4app [inferred]:** use this shape, a per-turn record outside the observed thread state, but on a monotonic clock, keyed by turn, with send, first event, first text received, first text drawn, last text received and settled.

### B. Answer UI's `onEvent`: a content-free first-frame timing hook in a shipped package

`libs/answer-ui/src/binding.ts:64-98`, added in `34ebcea35` (#2002, 2026-12-29), documented in `REFERENCE.md` "Observe a binding". Events are `start`, `first-frame`, `ready`, `suspended`, `restoring`, `disposed`, and `error` with a code from a closed list of ten; each carries only `elapsedMs`, rounded, from `performance.now()`, and restarting on each attempt. Properties to copy:

- Delivered in a microtask with failures caught: "A listener cannot interrupt a frame, rollback or worker cleanup."
- An unrecognised failure code becomes `host-failed`, so text from another version's error cannot leak.
- No ids, URLs, program text, frames or control values.
- The docs state how to read it: use it for "a first-frame histogram", it *includes any wait for visibility*, it is not browser paint ("Measure browser paint and worker counts separately"), an interrupted attempt may never produce a frame, and aggregate by release and policy.

This is the one place where Threadplane gives a consuming app real-user rendering latency. It covers interactive blocks, not text.

### C. The best work-count tests are in the runtime, not the UI

`libs/langgraph/src/runtime/terminal-work.spec.ts` with `testing/transcript-work.ts`, and `streaming-history.spec.ts` (`36c528828` #1827, 2026-12-19; `09bfe6bc9` #2009, 2026-12-29).

- **Method.** `measureTranscriptWork(size, op)` temporarily replaces 18 array methods plus the iterator so that any array at least as long as the transcript and starting with `history-0` is read through a counting proxy; it returns `visits` (indices read) and `locks` (`Object.freeze` calls on delivery objects). A separate proxy counts indexed reads of the wire frame, because plain loops bypass the method probes. The helper is itself tested for exact counts and for restoring the originals on error. Its comment is explicit: "No clock or profiler is involved."
- **Budgets**, at 100, 1,000 and 10,000 prior messages and for six endings (full, shorter, replacement, correction, tail, tail replacement): wire reads at most 2 per row (2 in total when only the tail arrives); visits at most one pass, or 4 passes when an earlier row is corrected, and **0** for a tail-only frame; **0 visits at end of stream**; at most 1 lock unless a row is corrected. Unchanged messages must keep object identity.
- **Streaming**: with 256 saved messages, a token delta must cause **no** `every/findIndex/includes/some/map/filter/find` over a transcript-sized array, across two turns, with and without reasoning. With 256 and 10,000 rows, a final full frame reads each history row's id and content exactly once, and settling then reads none.
- Angular pairs with this: `chat-render-work.spec.ts` ("skips history reads for certified deltas") asserts 0 reads of `id` on history rows once the runtime has certified the prefix unchanged (`ɵrecordMessageHistory`), and a correct fallback after a middle edit.

**Lesson:** state the budget as a function of size and of *which part changed*, budget the end of the stream separately from each token (the whole-transcript final frame is where O(n) work hides), test the fallback path as well as the fast one, and set the limit near the real number. The UI spec's `<= 100` against an actual 7 shows how a loose bound weakens the guard. **For b4app [inferred]:** the same matrix (delta, final row, correction of an older row, turn end, at 100, 1,000 and 10,000 items) fits the transcript projection and row building, using a counting collection or injected counters.

### D. A second bounded inspection channel

`libs/cockpit-runtime-bridge/src/lib/inspection.ts` feeds the website's learning workbench. An embedded demo publishes frames of messages, scalar state, calls, busy flag, event name, sequence and `elapsedMs` (monotonic, from recorder start). It **does** carry text, unlike the DevTools report, with hard limits: 50 messages, 20 calls, 32 scalar keys, 2,000 characters per text, 64 KiB encoded, private-looking keys dropped, and a `limited` flag when anything was cut. The viewer (`apps/website/src/components/workbench/live-trace.ts`) is a ring of 200 frames or 2 MiB with a `dropped` count, a cursor that pins one frame while live ones continue, and an explicit `expired` state when the pinned frame falls out. That is a more useful model for a developer timeline panel than the Debug panel's checkpoint list. `examples/chat/native/tooling/capture-workbench.*` records real session frames to JSON for replay (120 frames, 200 KB) and notes that `elapsedMs` "is never authored playback pacing".

### E. Smaller gaps

- `tplane:browser_provided` is declared, allowed and contracted, but no non-test code emits it; `browser_chat_init` is emitted only by the example app (`demo-shell.component.ts:843`), not by the library. In effect the SDK has five live events, all emitted by the adapters.
- The demo wraps its sink in `oncePerAgent` because each thread switch makes a new session and would emit another `runtime_instance_created` (`runtime-telemetry.ts`). Any app with its own sink will over-count instances unless it does the same.
- LangGraph's `enqueue` reports `runtime_request_created` with no `stream_started` at that moment (`create-session.ts:3746`), so requests and streams are not one to one.
