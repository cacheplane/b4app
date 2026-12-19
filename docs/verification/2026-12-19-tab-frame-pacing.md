## 2026-12-19: Frame pacing when switching large iPhone threads

### Method

The [original run](2026-12-18-iphone-expanding-tabs.md) visited threads 8–12, each with one short answer. The long answer was on thread 3. In the same iPhone 17 Pro Simulator on iOS 26.5, the short control again showed a gap over 60 ms. There is a cost to changing selection even with very little content.

The Release layout harness used `LAYOUT_SCREEN=tab-alert`, `LAYOUT_NOTICE=healthy`, `LAYOUT_TAB_FRAMES=1` and, for the stress case, `LAYOUT_TAB_LARGE=1`. The stress case adds 100 user messages and 100 Markdown answers to each destination. It uses the in-memory mirror and a fake relay. Eight adjacent switches run through the same model action as a tab tap. The display link samples main-thread scheduling from just before the open through 320 ms. A gap spanning the boundary is counted in full. A severe stall leaves fewer intervals, so compare counts alongside percentiles.

### Isolation

A main-thread sample during switches showed SwiftUI updates and layout. The transcript is an eager stack for correct bottom anchoring (D-237). Reducing only its initial window from 150 to 10 brought the largest gap down from 460 ms to 87 ms. In a diagnostic build with both the transcript and composer replaced by placeholders, the largest gap was still 60 ms. Removing the hidden list, reusing the preview and delaying the handoff gave no consistent route to a 16.7 ms budget. Those experiments are excluded from the change.

The compact pager starts with the latest 12 rows on both the live and preview pages, reaching back up to two more rows to include a nearby user message. The full detail is still read. Show earlier adds 150 rows, and a request to reveal an older step can still reach the entire history. The Mac and regular-width iPad keep their original first page. A single very large answer can still be expensive.

### First experiment with smaller pages

Each row covers eight switches without recording. The 150-row stress baseline used the diagnostic build with the controls and transcripts enabled and the normal 150-row limit.

| Workload | Intervals | Median (ms) | p95 (ms) | Maximum (ms) | Over 20 ms |
| --- | ---: | ---: | ---: | ---: | ---: |
| One answer, original | 138 | 16.7 | 50.1 | 64.8 | 18 |
| One answer, revised | 139 | 16.7 | 45.0 | 65.1 | 16 |
| 201 items, original | 26 | 128.2 | 260.7 | 460.0 | 18 |
| 201 items, revised 1 | 114 | 16.7 | 74.3 | 83.5 | 23 |
| 201 items, revised 2 | 113 | 16.7 | 65.7 | 81.4 | 26 |
| 201 items, revised 3 | 111 | 16.7 | 72.7 | 81.7 | 24 |

The revised large-thread runs still show a gap overlapping the start of the switch and another around the return of the live detail. The single-answer case remains close to its original timings. The smaller window removes most of the added cost of many rows, leaving the base switching cost unresolved.

A separate recording used the [same strip crop and change threshold](2026-12-18-iphone-expanding-tabs.md#animation-verification). The first 300 ms of visible movement on each switch showed 17, 18, 18, 18, 17, 18, 18 and 19 changed frames. Gaps between changes reached 68 ms. A near-60 average still includes uneven spacing. The Simulator recording can also introduce timing variation. No physical-device GPU trace was taken.

### First regression checks

The Swift filter `DenseTranscript|ThreadTab|NeighbourDetails|MessageStreamStore|TranscriptEnd` passed 233 tests. The 29 existing tests in TabStripTests, TabSwipeTests, GlassComposerTests and BackgroundPageTests passed. The new large-tab test initially targeted an offscreen scroll view with the same identifier as the live transcript. After changing the gesture to drag the visible page, it passed separately, checking the latest answer, loading earlier history and switching back to the other large thread.

### Separating the slide from the live thread

[Apple’s render loop guide](https://developer.apple.com/documentation/xcode/understanding-hitches-in-your-app) distinguishes a late app commit from a late render. The display-link signal and the transcript experiment pointed to app-side work. Two techniques guided the next experiment. Apple describes [preparing cells before display](https://developer.apple.com/videos/play/wwdc2021/10252/), and [Signal’s conversation loader](https://github.com/signalapp/Signal-iOS/blob/8bbac7867195482f5f91d51aa5f2d93d323adeda/Signal/ConversationView/Loading/CVLoadCoordinator.swift) checks for active animations before applying a load.

The existing neighbour reads already prepare the data. The horizontal pager now lays out the neighbouring previews before a tap. The remaining tabs have title placeholders. A tap sets a transient destination for the strip and the pager. The current transcript stays live during the slide. The outgoing composer ignores input. When the native [scroll phase](https://developer.apple.com/documentation/swiftui/scrollphase) returns to idle, the pager opens the destination through the same model path as a swipe. No timer guesses when motion ends. A later tap or notification supersedes a pending programmatic landing. The strip on the new-thread screen has no pager, so it opens directly.

Waiting for a spring to settle cost about 490 ms before opening began. A fixed 320 ms ease-in-out for the pager ends near the strip’s 300 ms glass animation. Mounting the destination lazily cost up to 44.6 ms during the slide. Laying out its small preview in advance removed that work from the first moving frames. A trial with an estimated-height lazy history above an eager tail stalled on the third large switch. Restoring all 150 rows as soon as the pager settled added a 121–165 ms stall. The 12-row initial window remains in place.

The benchmark now drives the same tap request as the strip. The interval from the tap until the live detail appears includes the slide. It is sampled every 10 ms and can include the first layout. The original 320 ms metric alone misses most work after landing, so the probe also reports the first 300 ms and the full handoff through 150 ms after observing the loaded detail.

### Baseline with the read starting after the slide

The table covers three unrecorded Release runs of eight large switches each. The motion metric covers 300 ms from the tap, including any wait before the first visible movement. The full handoff metric includes both the movement and the live thread load.

| Run | Motion median / p95 (ms) | Motion max (ms) | Over 20 ms in motion | Original 320 ms p95 (ms) | Full handoff max gap (ms) | Median time to live detail (ms) |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| 1 | 16.7 / 16.7 | 39.1 | 2 of 150 | 16.7 | 109.6 | 545.5 |
| 2 | 16.7 / 16.7 | 38.5 | 2 of 150 | 16.7 | 108.9 | 540.0 |
| 3 | 16.7 / 23.6 | 55.8 | 9 of 141 | 27.5 | 142.7 | 584.5 |

The short control had no gaps over 20 ms in either the motion or 320 ms window. Across the large runs, 428 of 441 motion intervals were at most 20 ms. That threshold allows jitter above the 16.7 ms frame budget. The live detail appeared after 440–653 ms, median 550.5 ms. The read-only preview moves before then. This deliberately trades time to edit for a smoother transition. A far tab without a preview shows its title until the real read. These measurements cover adjacent taps, not far jumps or live provider traffic.

A separate capture showed 18, 20, 19, 19, 19, 19, 18 and 19 changed strip frames over the first 300 ms of visible motion. The largest gap between changes was about 27 ms, down from 68 ms with the smaller first page alone. Capture jitter includes very short intervals. The results do not establish a locked frame rate. The blank composer during a draft load is now an inert glass shape with the destination's placeholder, no actions or editor, and no draft binding. Frames before, during and after the handoff showed the composer remained visible.

The optimized Local app built and opened the existing paired workspace in B4 Tab Preview. The isolated fixture is the source of the timing numbers. All 236 focused Swift tests and 30 iOS tests passed. All 11 strip and composer UI tests passed again after the inert composer change. The model tests cover a superseding tap, a notification interrupting a tap, returning to the origin, leaving the pager and saving the outgoing draft.

### Read on tap and activate at rest

The iPhone requests a single speculative read of the tapped thread and its draft from the on-device mirror. The transport assembles the same typed result as an ordinary read with a newly focused overlay. It runs concurrently, without holding the relay lock or converting the result through JSON. The existing page remains live until SwiftUI reports that scrolling is idle. A slow preparation can finish after idle. There is no minimum delay.

The model checks the destination, navigation, client and request revision after any wait. On activation the transport checks for an overlay or placeholder and checks the single writer's SQLite change count. It uses nonblocking lock attempts and moves the watch only when it can use the result. A busy store or transport, any intervening write (including a draft flush), or an unavailable preparation takes the ordinary read path. The new read and draft go through the existing installation, pending edit, request projection and read marker rules. A newer selection or leaving the pager cancels preparation. Swiping, browsing the strip and opening a notification retain their existing paths.

The following runs use the same Release harness, simulator, fixture and timing windows as above. Each row covers eight adjacent taps with 201 items each. The probe polls every 10 ms, so these measurements include scheduling delay and can include layout after publication. The host was less busy during this series. This is a comparison of the two builds, including the shared sidebar change, without attribution to individual changes.

| Run | Median tap to detail (ms) | Range (ms) | First 300 ms max (ms) | Over 20 ms through 320 ms | Handoff p95 / max gap (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| 1 | 414 | 400–422 | 16.7 | 0 of 160 | 20.9 / 95.8 |
| 2 | 417.5 | 405–419 | 16.7 | 2 of 162 | 22.6 / 94.1 |
| 3 | 419.5 | 402–425 | 16.7 | 1 of 161 | 21.3 / 95.4 |

Median time to live detail across all 24 taps fell from 550.5 to 417 ms (133.5 ms, 24%). All 456 display-link intervals in the first 300 ms measured 16.7 ms to one decimal place. Three gaps overlapped the end of the 320 ms window. Across the full handoff, 40 of 730 intervals exceeded 20 ms, previously 84 of 777. A main-thread gap of up to 95.8 ms remains around the live view update. Even the one-answer control had a gap of 69 ms at handoff.

A separate recording showed 18, 18, 18, 18, 19, 18, 18 and 19 changed strip frames during the first 300 ms of visible movement with a maximum interval of about 25 ms. These are simulator observations with fixture data. Physical-device GPU presentation, distant jumps and performance during real sync bursts remain unmeasured.

The relay fixture checks the old watch stays active during preparation, the exact watch transition on landing, zero SQLite statements at activation and equality with the normal live read. A sync write or transport close invalidates the result. Model fixtures cover the original and an updated destination draft. A separate regression covers Back while the outgoing draft save is suspended.

### Related changes and checks

The Mac and iPhone sidebar pass one sorted layout through to the rows and use its pre-hiding live count for the empty state. The coordinator checks for one cached item with a bounded query before deciding whether to load history. It no longer decodes a populated native thread twice for a single open. These two changes have functional coverage and no isolated latency measurement.

The initial combined Swift run and a subsequent database-only run exited with signal 10 in the Swift task executor. The crash report identified no application frame. Recompiling the coordinator test target was followed by green runs of the 56 storage and coordinator tests, then all 681 focused tests together. The 625 other tests also passed independently. The crash's cause is unconfirmed. Strict Swift format lint and the document index check passed. The optimized Local app launched with the existing workspace on B4 Tab Preview. Only the layout fixture supplied the performance measurements.

All 30 tests in TabStripTests, TabSwipeTests, GlassComposerTests and BackgroundPageTests passed on iOS 26.5 after the read-ahead change, with no skips.

### Keeping the same page and limiting sync reads

A sample of the previous Release build showed SwiftUI graph updates, UIKit layout and Core Animation commits on the main thread during switches. The sampler disturbed timing, so that run is excluded. In an experimental build with one transcript view identity, the largest handoff gap was 70 ms. Removing only the sidebar, transcript, composer, header and toolbar, or strip in turn left 62–70 ms maximum gaps. Removing all five left a 33 ms maximum. The shipping path retains all five.

The pager now transfers stream pacing on the zero-size follower while the transcript stays mounted. The old page can use its last live content until its bounded peek arrives. The read-only page cannot take touches or VoiceOver focus. The split view's visibility modifier observes which thread is selected. Unchanged thread and tab values no longer trigger repeated list and pager updates.

The mirror limits a neighbour to 48 stored display items, the tail of its turns and any older turns owning those items. A very long turn can begin outside this window, so the preview's fold counts may differ from the full page. A distant refresh reads the row with activity, pending requests and a matching operation when needed. It skips message history. A partial result cannot become the live detail. Updates during a read request one trailing refresh, with navigation, account and deletion checks. The Mac continues to use the existing wire command.

The mirror tracks one speculative destination. An outgoing draft save or a batch of known unrelated row updates can leave it valid. Inserts, deletes, snapshots, display item changes, ambiguous writes and writes affecting the destination still invalidate it. A busy lock falls back to the regular open.

The relay now checks the update time or resolution state of only the IDs it is holding. The compact sidebar keeps its layout while hidden. The strip compares its visible labels and selection before rebuilding its controls. Holding the old titles in the strip alone still allowed the list update to stall motion. Only a rename affecting neither the destination nor the open thread, with no other change except an update timestamp, can wait until rest. A newer row supersedes it. Alert state and removal still update immediately.

### Full transition with background sync

The Release fixture now also supports `LAYOUT_TAB_SYNC=1`. It applies and publishes three unrelated title updates 65 ms after every tap. Threads 4–6 have the same large histories as the destinations. They stay outside both the current page and the neighbours. The first checks under concurrent test load reached 95.5 ms without the burst and 94.2 ms with it. The six runs below alternated after the builds and Swift tests finished. Other host workloads remained active. Each row covers eight adjacent taps into 201-item threads.

| Sync burst | Run | Median tap to detail (ms) | Over 20 ms in first 300 ms | Over 20 ms through handoff | Handoff p95 / max (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Off | 1 | 369.5 | 0 of 152 | 14 of 239 | 23.8 / 49.4 |
| On | 1 | 375.5 | 0 of 152 | 14 of 235 | 23.9 / 83.3 |
| Off | 2 | 382 | 0 of 152 | 13 of 244 | 21.0 / 100.0 |
| On | 2 | 389.5 | 2 of 150 | 15 of 243 | 22.5 / 76.1 |
| Off | 3 | 365.5 | 1 of 151 | 17 of 239 | 25.1 / 46.7 |
| On | 3 | 372.5 | 0 of 152 | 10 of 244 | 18.8 / 52.7 |

Over the first 300 ms, 906 of 909 display-link intervals were at most 20 ms. Through 150 ms after the live detail appeared, 83 of 1,444 intervals exceeded 20 ms. Median time to observed live detail was 373.5 ms without the burst and 377 ms with it, previously 417 ms without. Taking the longest gap starting from 300 ms through 150 ms after observed live detail on each tap, the median fell from 83 to 44.5 ms without the burst. With it the median was 51.5 ms. The per-tap log truncates to whole milliseconds. The table uses the untruncated display-link samples.

Every measured switch still missed the 16.7 ms frame budget at landing. The 100 ms outlier started 316 ms after a tap. These measurements include host scheduling and SwiftUI layout and cannot establish GPU presentation on a physical phone. The comparison uses different runs on a shared Mac. A separate sync-burst video showed 19, 18, 18, 18, 18, 18, 19 and 19 changed strip frames during the first 300 ms of visible motion. The largest spacing between those changes was about 25 ms.

All 757 focused Swift tests passed, including bounded mirror SQL, relay catch-up, pending sends, stale reads, coalesced refreshes and a new approval superseding a queued rename. The optimized Local app opened the existing paired workspace in B4 Tab Preview. Strict Swift format lint and the document index check passed.

The first Release UI test build attempted the Intel Simulator slice. The fixture's existing stack sampler requires ARM64, so it stopped before running any tests. Repeating with `ARCHS=arm64 ONLY_ACTIVE_ARCH=YES` passed all 14 tests in TabStripTests, TabSwipeTests and GlassComposerTests on iPhone 17 Pro Simulator, iOS 26.5, with no skips.

### Isolating the live page, composer and navigation

In a diagnostic build I separated the model, transcript, editor, neighbours and title updates in time. The model call took about 1 ms on the prepared path. Layout and view updates continued afterwards. A sample included the hidden list's thread rows and transcript layout. The harness also observed the selected detail at the scene root to inject one test error. That observation now runs only on the action-error detail screen. The app has no equivalent scene observer. Earlier and later measurements include different fixture costs and host load, so their difference cannot be attributed solely to the app changes.

The compact list stops observing selection behind the detail. The pager stays mounted across toolbar updates. On a tap, the native scroll phase determines when the slide has finished. A display link then schedules work on successive refreshes and stops when the pages catch up. There are no diagnostic delays in the app. The neighbour becomes interactive without recreating its scroll view. Each page retains parsed Markdown for settled replies. Active replies and completed streams waiting for their stored messages use the live stream store. Neighbour layout grows from four to eight to twelve recent rows. A targeted page takes the full initial window immediately. Unrelated title-only changes can wait for this work to finish. A new request, an alert or a deletion still takes the immediate path.

The probe now reports intervals over 16.7 ms. The landing window starts 300 ms after the tap and ends 150 ms after observing the model detail. The full handoff starts at the tap and ends at the same point. The extended window continues until 600 ms after observation so deferred layout still counts. The 10 ms polling interval and model observation timestamp do not establish the first interactive or presented frame.

### Separating navigation from draft restoration

All three scenarios use the same 201-item destinations. The sync case applies three background title changes per tap as above. The additional draft case restores a different saved string in the same vertical glass editor on every switch. Each row below combines three Release runs of eight taps, interleaved by workload, without recording or running tests. In this build the selection and editor update together, the title changes on the next refresh and the preview becomes live on the following refresh.

| Scenario | Median tap to model detail (ms) | Over 16.7 ms through handoff | Over 16.7 ms through extended window | Max interval (ms) |
| --- | ---: | ---: | ---: | ---: |
| Large | 371.5 | 2 of 761 | 2 of 1,409 | 99.57 |
| Large with sync | 372.5 | 0 of 767 | 0 of 1,415 | 16.67 |
| Large with sync and drafts | 373 | 15 of 752 | 15 of 1,400 | 35.03 |

One switch without sync had a 99.57 ms gap starting 229 ms into motion followed by a 17.10 ms interval. Its cause is unknown. The 15 misses with drafts occurred on different switches at landing. Holding the previous editor and releasing it at the same time as the title also left four of eight switches with gaps in a separate trial.

### Independent editor, title and transcript updates

The final implementation captures a display-only outgoing draft when the pager reaches idle. Selection starts inside the next display callback. The model still restores the destination draft and detail together. On the prepared path, successive refreshes then release the editor, the navigation title and the read-only transcript preview. The outgoing field has a constant binding with hit testing and accessibility disabled, and cannot send. A late read falls back to the normal loading UI. Commands use the current thread ID throughout.

These are three further interleaved runs per workload with the same thresholds. The host was quieter than in the previous series. Tests, builds and the separate recording were kept out of the measurements.

| Scenario | Median tap to model detail (ms) | Over 16.7 ms at landing | Over 16.7 ms through handoff | Over 16.7 ms through extended window | Max interval (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Large | 370.5 | 1 of 334 | 1 of 766 | 1 of 1,414 | 33.33 |
| Large with sync | 370 | 0 of 335 | 0 of 767 | 0 of 1,415 | 16.67 |
| Large with sync and drafts | 373 | 4 of 332 | 4 of 764 | 4 of 1,412 | 33.33 |

All 1,368 intervals in the first 300 ms were within budget. Through handoff, 2,292 of 2,297 intervals were within budget (99.78%). Across the 72 taps, 67 met the budget throughout. The other five each had one 33.33 ms interval starting 347–364 ms after the tap. No additional misses appeared in the extended window. Median time to observing the model detail was 372 ms (range 360–379 ms). The stages above add up to three more refreshes for live interaction on the prepared path. Each run's handoff p95 was 16.67 ms.

A separate recording with drafts and sync showed 18 changed strip frames in the first 300 ms of visible motion on seven switches and 19 on the eighth. The largest interval between detected changes was about 25 ms. Capture timing varies. These measurements cover adjacent taps and background renames in the iOS 26.5 simulator. They do not establish sustained 60 fps on hardware, during real provider streaming, when a sync invalidates the prepared read, or on distant jumps.

### Regression checks after isolation

The optimized Local app built and opened the existing thread list in the paired B4 Tab Preview simulator. The simulator timings above use only fixtures. The new page-buffer test first failed to compile because the assertion macro took an immutable argument for a mutating method. Moving each advance outside the assertion fixed the test. All 868 focused Swift tests in 55 suites passed, including page supersession, title deferral, draft restoration, live replies and bounded reads.

All 14 Release tests in TabStripTests, TabSwipeTests and GlassComposerTests passed without skips on the ARM64 iPhone 17 Pro simulator, iOS 26.5. The large-thread test confirms the title, saved draft and latest message on two destinations with Show earlier in between. Strict Swift formatting, git diff whitespace and the documentation index checks passed.

### Draft restoration and offscreen layout

The next investigation kept the same tap sequence, animation, 16.7 ms threshold and measurement windows. A temporary diagnostic build marked scroll idle, the start of selection, the first body evaluation enabling hit testing for the destination composer and transcript, and the next main run loop before-waiting callback. The callback approximates the end of the update pass. It does not measure presentation or inject a touch.

With the original buffer a new neighbour peek could replace the outgoing snapshot in the same update as the editor. Even after promotion, the live page body ran again as other pages grew. The new buffer takes the outgoing snapshot at idle and preserves it through promotion. A later pass uses the newest neighbour read. Cancellation discards the snapshot. Comparing the page's inputs skips a redraw for unchanged pages while the live page keeps observing its model. The trace then showed one live body evaluation for the handoff in place of repeated evaluations during offscreen work.

The compact composer now uses SwiftUI Layout to reserve the fixed controls and propose the remaining width to the multiline field. This keeps the native editor, glass and one-to-three-line behaviour. No new phase, timer or wait precedes selection, the editor or the live transcript.

The first diagnostic series ran under substantially greater host load than the previous 72-switch run. One-minute load averages reached 32.6 on a 10-core Mac. Even the empty-draft control missed frames on all eight switches. The later layout series ran with load averages around 6–8. Each row below covers 16 switches with drafts and sync, with eight other switches per control scenario in each series. Differences include scheduling, so the table cannot isolate the effect of any single code change.

| Diagnostic version | Median model detail (ms) | Median editor body to loop end (ms) | Median tap to editor pass end (ms) | Median tap to live page pass end (ms) |
| --- | ---: | ---: | ---: | ---: |
| Previous handoff under load | 374.8 | 13.9 | 393.9 | 434.5 |
| Buffered departure and explicit editor width | 371.3 | 5.8 | 387.1 | 418.6 |

The later diagnostic series had three gaps in 32 switches, all on the first switch with sync in a fresh process, starting 422–433 ms after the tap. That is after promotion, while building offscreen content. The final change starts a newly mounted neighbour at two rows and grows by four to twelve. A targeted page still gets the full initial window immediately. Only an untouched offscreen preview can take one more refresh to fill. The final timing build removes the diagnostic markers. The probe checks the destination, the 201 items and the expected saved draft after each settle period.

### Repeat of the 72-switch test

This is the first complete series after the smaller offscreen batch, with one run of eight adjacent taps per workload in each of three rounds. The order in each round was drafts and sync, sync, then the large control. Each run started in a new harness process. The simulator was the iPhone 17 Pro running iOS 26.5 on ARM64. No recording, concurrent builds or tests were part of the timing series.

| Scenario | Within budget | Median tap to model detail (ms), previous → now | Handoff intervals | Extended intervals | Max interval (ms) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Large | 24 of 24 | 370.5 → 362 | 768 | 1,416 | 16.667 |
| Large with sync | 24 of 24 | 370 → 363.5 | 767 | 1,415 | 16.667 |
| Large with sync and drafts | 24 of 24 | 373 → 372 | 768 | 1,416 | 16.667 |

No display-link interval exceeded 16.7 ms across 2,303 handoff intervals or the 4,247 intervals in the longer window. The medians across all 72 taps were 372 ms previously and 364 ms now (356–375 ms this time). The probe polls the model about every 10 ms, so small differences should be treated as noise. These results show no observed regression in the time to model detail. The diagnostic runs and the unchanged sequence of display callbacks provide separate evidence for the editor and transcript. The observations do not guarantee GPU presentation on a phone or a frame rate under sustained CPU saturation or arbitrary sync traffic.

A separate screen recording of eight switches with drafts and sync had one 33.33 ms interval about 448 ms after the second tap. The strip crop had 18 changed frames in the first 300 ms of motion on seven taps and 19 on the eighth. The largest interval between detected changes was about 28 ms. Recording changes the workload, and there is no trace attributing the miss to a particular cause.

### Regression checks after draft layout changes

The regression test first reproduced a synced preview replacing the outgoing one in the promotion step. A second failing assertion verified the old first batch was four rows. All 20 neighbour and tab model tests passed after the changes, including cancellation and newer sync data superseding a pending preview. All 870 focused Swift tests in 55 suites and all 14 Release UI tests passed without a UI skip. The large-thread UI test now checks the three-line and one-line saved values, the change in editor height, hit testing, both titles and the latest messages with Show earlier in between. Swift format lint, the documentation index and git diff whitespace checks passed. The optimized Local app opened the existing paired workspace on B4 Tab Preview.
