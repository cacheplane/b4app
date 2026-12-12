## 2026-12-12: the transcript hill climb re-scored, and the phone driven on the Simulator

The rubric of `docs/verification/2026-11-14-agent-chat-hill-climb.md` scored again against `main` at 46282863 (D-237 to D-283, PR 277 and PR 278 merged), with the phone checks that record left open run on the iOS Simulator. The rules are that record's: a check passes only for the cells its evidence names, a check whose phone cell nobody ran stays Untested, and reading source alone does not pass a check that needs a test. Nothing in this record changes code; it changes the research note's defect table, where four rows still read "Open" after they were fixed.

### What ran, and on what

- The re-score: every decision and gate record from D-237 on, read against the rubric; each cited test checked to exist on `main` (not run for this record). One citation no longer holds: the D-237 record's `testATallFirstMessageOpensAtItsEnd` and `testJumpToLatestAndCopyCode` are gone from `Tests/macOSSmoke`, so defect 18's harness-app evidence is historical; the hosted tests of D-237 still stand.
- The phone: the Local iPhone app, a Debug build of `main` at 46282863, on the iPhone 17 Pro Simulator (iOS 26.5, 23F77), already signed in to the Compose hub on `localhost:8080`, talking over the relay to the installed Local Mac app's coordinator. Codex 0.166.0 on the owner's account, real inference, a new thread in a thread folder ("No folder"). The Simulator's hardware keyboard was connected, so the on-screen keyboard never showed. Driven by taps and swipes; the pasteboard read with `xcrun simctl pbpaste`. Captures `docs/screenshots/phone-transcript-held-while-streaming.png`, `phone-transcript-jump-to-latest.png` and `phone-step-output-copied.png`.

### The phone, step by step

| Check | Result |
| --- | --- |
| Send from the phone | Pass. The message drew at once, then "Working" with a clock (0:01) before any text; the composer read "A turn is running. What you send joins it." with Stop beside Send |
| Following the stream | Pass. A 150-line numbered reply followed the end while it streamed |
| Scrolling back while it streams (R09.1) | Pass. A swipe back put line 8 at the top and "Jump to latest" over the transcript; the reply kept streaming past line 100 (the list's number column widened) and the top line stayed where the reader left it |
| Jump to latest | Pass. One tap returned to the end (line 143 streaming); the button went and the transcript followed again |
| The turn's end | Pass. The reader stayed at the end; the table (three rows) and the fenced block drew as blocks; Stop went and Running left the header |
| Copy on a fenced block | Pass. "Copy" read "Copied"; the pasteboard held exactly the two lines, backslashes and quotes as written |
| A command turn (R04.1, D-255, D-276) | Pass. "Working" while it ran, then one line "1 message · 1 step · 3s" with Show above the answer; Codex's commentary folded into the line |
| Opening the line and the step (R09.2 on the phone) | Pass. The line stayed where it was and its rows opened below it: the commentary, the command (✓, 1s), its folder, its output cut at 20 lines with "Show all 31 lines", Copy and "Exit code 0". When the end moved out of view, "Jump to latest" appeared |
| Copy on the step's output (R08.2, PR 278) | Pass. "Copy" read "Copied"; the pasteboard held all 31 lines (30 numbers and the sum), not the 20 shown |
| Accessibility Large text | Pass after a relaunch: the list, the thread header, the transcript, the line, the composer and its pickers grew and wrapped, and the thread opened at its end. A change made with `simctl ui content_size` while the app ran did not reach it, nor Apple's own Settings app, so the live change is a limit of the tool and stays untested |
| Dark appearance | Pass. The thread reopened at its end in dark, the table, code block, line and composer legible |

### The rubric

Status after this record, the 2026-11-14 status where it differs. Tiers: fixture or hosted test (F); real frames recorded and replayed through the adapter, and the store where named (Rec); an opt-in live test at the adapter (LiveA); a Local build on screen (App); the phone on the Simulator with a live runtime (Sim); a person or VoiceOver (H), which no check has.

| Check | Status | Evidence and scope |
| --- | --- | --- |
| R01.1 identity and owner (gate) | Pass (was Untested) | Risk 12 closed: D-238 `ContinuityTests.reconcilingAClaudeThreadAddsNoSecondCopyOfItsRows` (F); `ClaudeRuntimeTurnTests`, `CodexRuntimeTurnTests` on the 2026-11-19 recordings (Rec, with the store). No one harness runs native frames through adapter, `SessionService` and projection; B4's item ids are made up (`turn-N:mK`) and B4 was not run live |
| R01.2 streaming, snapshot, reconnect, corrections (gate) | Untested | D-278 output deltas (F, App), D-252 streams (F), D-265 reconnect to the coordinator (F, App), D-277 steer echo (LiveA, App), streaming on the phone (Sim). The B4 reattach gap still has no fixture; a Codex reconnect is unverified |
| R01.3 ordering, parallelism, retry, parents (gate) | Pass (was Untested) | Defect 11 closed: D-255 `ClaudeSubAgentTests`, `ClaudeSubAgentRecordingTests` (parallel, nested, background; Rec); D-272, D-273 re-addressing (Rec, LiveA); D-282 `aMessageSentDuringTheTurnStandsWhereItCame` (F). D-282's order fix not re-checked live |
| R02.1 state dimensions distinct (gate) | Pass | As before; D-274 keeps open work and stopped apart (F) |
| R02.2 no unsupported success or execution claim (gate) | Pass | Plus D-251, D-261, D-270 "Not sent." (F, App), D-274 Unfinished and Stopped (F). A shell Claude Code backgrounds reads finished while it runs, kept by the owner's choice (D-282) |
| R02.3 fallbacks | Pass (was Fail) | Defect 10 closed: D-243 plans (F), D-278 command output (F, App), D-282 system items in words (F). Codex and B4 plans live untested |
| R03.1 request, response, answer, summary findable | Pass | As before; on the phone (Sim) |
| R03.2 compression keeps blockers, failures, changes | Pass | Plus D-261 counts |
| R03.3 expansion keeps chronology and disclosure | Untested | Chronology on opening: hosted (F) and on the phone (Sim). An opened row's state across scrolling away and back is not asserted |
| R04.1 running state names the activity | Pass (was Fail) | D-239, D-255 `everyRunningStatusHasAWorkingLine`, D-274 (F); "Working" from the send onward on the phone (Sim) |
| R04.2 counts and progress | Pass | Plus D-261. A duplicate `turnFinished` can make a duration read long |
| R04.3 activity readable and ends correctly | Pass (was Untested) | D-252 pacing tests, `aPinnedReaderStaysAtTheEndThroughAPacedReveal` (F); D-251, D-274 terminal states (F); D-278 output growing (App); a stream and its end on the phone (Sim) |
| R05.1 tool summaries and targets | Pass | |
| R05.2 arguments, output, exit code, limits labelled | Pass | Timing shown (D-255); the opened step seen on the Mac (D-278) and the phone (Sim: folder, output, "Show all 31 lines", exit code) |
| R05.3 empty, custom, unknown results | Pass | |
| R06.1 plans, tasks, operations distinct | Pass (was Fail) | D-243 `TaskListRowTests`, `TaskListSessionTests`, D-255 step and agent rows (F); Claude Code task tools live through the installed build (D-247 records) |
| R06.2 plan revisions and task identity | Pass (was Untested) | D-243 one row replaced in place across restart and reconcile, D-246 a failed `TodoWrite` keeps the list (F); live (D-247 records) |
| R06.3 child work keeps owner and place | Untested | Live cells pass at Rec and LiveA (D-255, D-272, D-273, D-274; `ClaudeOpenWorkLiveTests`, `CodexOpenWorkLiveTests`). A running agent was not seen on screen (D-274's record) or on the phone |
| R07.1 decisions visible, scoped, supported choices only (gate) | Pass (was Fail) | Defect 8 closed: D-248 `RequestChoicesTests` (F), D-250 `sessionAllowStopsTheSameAskLive` (LiveA), the Codex card live on screen (D-267 record, App). Codex's `availableDecisions` is still not read; B4 live and the phone's card untested |
| R07.2 decision states never confused or sent twice (gate) | Pass | Plus D-253 `RequestAnswerTests`, PR 277 `anAutoDeclinedRequestLeavesItsThread` (F) |
| R07.3 stop and recovery (gate) | Pass | Plus D-267 Stop ends the turn's commands (F, App), `stopOpenWork` (LiveA) |
| R08.1 partial and final Markdown | Pass | D-252 every block kind, D-256 (F); lists, a table and a fence streamed on the phone (Sim) |
| R08.2 code, output, tables, diffs: copy and inspection | Pass (was Fail) | PR 278 `StepRowTests.copyTakesTheWholeOutput`, `inputAndEachDiffHaveTheirOwnCopy` (F); D-252 tables (F); Copy on a fence and on a step's output pressed on the phone, the pasteboard exact (Sim). Copying a table, and Copy on the Mac's running app, untested |
| R08.3 rich output bounded, accessible, routed | Untested | 20-line cut and Show all (F, Sim), `LinkPolicyTests`, the 150-row window (F). VoiceOver untested |
| R09.1 reading suspends follow; return restores it | Pass (was Untested) | macOS hosted, D-233, D-254 (F); the phone while Codex streamed, and Jump to latest (Sim) |
| R09.2 expansion, output, reflow keep the anchor | Untested | macOS: open, close, stream, turn end, dock growth (D-258) (F); the phone: opening a line and a step, the turn's end (Sim). A text size change while open and a resize untested |
| R09.3 selection, position, focus survive updates | Untested | `anotherThreadShownWhileHeldOpensAtItsEnd`, D-254 (F). Selection and focus untested |
| R10.1 composer matches runtime capabilities | Pass | Steer and Stop beside Send (D-277, D-282; F, LiveA, App, Sim) |
| R10.2 drafts and optimistic messages (gate) | Pass | Plus D-270, D-275, `SendStateTests` (F); live D-277 |
| R10.3 keys, multiline, paste, IME | Untested | `testPaletteAndSlashByKeyboard` (macOS harness). Paste and the phone's on-screen keyboard untested |
| R11.1 restore keeps available facts | Fail (was Untested) | B4 history (D-235) and Claude Code reconcile (D-238) pass (F). Failing cell: Claude Code keeps a sub-agent's steps in `<session>/subagents/agent-<id>.jsonl` (2026-11-19 recordings) and nothing in `Sources` reads them, so a Claude Code thread rebuilt from history shows its agents with no steps and says nothing. Source and recording; no test. S2 |
| R11.2 reading never executes or reopens (gate) | Pass | |
| R11.3 reconnect, compaction, runtime loss explained | Untested | D-264, D-265, D-266, D-280, D-282 compaction words (F, App). The phone and partial history untested |
| R12.1 latency within budget | Untested | `StreamingTickTimingTests` (hosted, debug: median about 7.5 ms, worst about 19 ms; asserts under 250 ms; not in CI). The 16 ms release budget never measured |
| R12.2 no unnecessary parsing or layout | Untested | `ParserTimingTests` linearity (CI), `aTokenDoesNotRerunTheGrouping` (F). No profile of layout |
| R12.3 memory and tasks bounded | Untested | |
| R13.1 macOS behaviour | Untested | The harness by hand (D-224), `testPaletteAndSlashByKeyboard`, many App checks. Transcript selection and resize untested |
| R13.2 iOS behaviour | Pass (was Untested) | The layout journeys (CI); D-277 on the phone (Sim); this record's phone table (Sim). A device, the on-screen keyboard and VoiceOver untested |
| R13.3 shared semantics | Pass | |
| R14.1 VoiceOver and keyboard (gate) | Untested | Labels in the accessibility tree (F). VoiceOver never run |
| R14.2 announcements and focus | Untested (was Fail) | D-279 `AnnouncementTests`, `AnnouncementModelTests` (F, with `announce` replaced). Its record's title says VoiceOver hears them; its body says they were not heard with VoiceOver running. Focus untested |
| R14.3 text scale, contrast, non-colour cues, motion | Untested | Reduce Motion pacing (F); Accessibility Large after a relaunch and dark on the phone (Sim). Contrast not measured; a live size change untested |
| R15.1 hierarchy and surfaces | Untested | Captures read by a model |
| R15.2 readable in both densities and themes | Untested | As above |
| R15.3 a reviewer finds work, blocker, changes, evidence, next action | Untested | No reviewer study |

Counts: 26 Pass, 1 Fail, 18 Untested (2026-11-14: 15, 6, 24). Tested coverage 27 of 45, 60%; acceptance coverage 26 of 45, 58%.

Hard gates: R01.1, R01.3, R02.1, R02.2, R07.1, R07.2, R07.3, R10.2 and R11.2 pass; R01.1 and R01.3 rest on recorded frames and the store, not on one harness from native frame to projection. R01.2 (the B4 reattach gap) and R14.1 (VoiceOver) are untested and still block any claim about them. No gate fails.

### Defects

All eighteen baseline defects are fixed in code; the research note's table now says where. Five are fixed at the fixture tier only: 9 (never heard with VoiceOver), 12, 14 (never seen on screen), 16 and 17's Copy (now pressed on the phone). The defect found here is new: a Claude Code thread rebuilt from history loses its sub-agents' steps (R11.1, S2).

### Not checked

- A device; the phone's on-screen keyboard; VoiceOver on either platform; a text size changed while the app runs; contrast.
- Claude Code and B4 on the phone; an approval card on the phone.
- The Mac's running app in this pass: the coordinator and relay were the installed Local build, not rebuilt from `main`.
- Performance: no budget measured in a release build, no Instruments.
- A human reader.

### Next

R14.1 needs a person with VoiceOver on (the Mac and the phone): it is the last untested hard gate besides the B4 reattach gap. The highest-value code change is reading Claude Code's `subagents/agent-*.jsonl` on history load (R11.1). The harness worth building is still one that feeds recorded native frames through the adapter, `SessionService` and the projection in one pass, which would settle R01 without leaning on separate tiers.
