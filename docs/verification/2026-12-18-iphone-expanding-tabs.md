## 2026-12-18: Expanding iPhone tabs and leading alerts

The iPhone 17 Pro simulator runs iOS 26.5. The initial Local build started at sign-in on an unpaired device. The layout harness exercises the shared composer, thread pager and strip through an in-memory mirror, with a fake relay. The harness uses no account. A separate pass used the signed Local build paired with the Mac and verified the strip with synced threads and a thread link. Physical devices, live push delivery and GPU profiling remain unverified.

### Interaction

At the default text size a tab fits its title within 80–96 pt and the selected tab expands to 150–164 pt. Each side has 8 pt of padding. Quiet threads reserve no space for a mark. Only overflowing titles fade over the last 10 pt. The selection uses a single system glass effect behind the labels, with a 35 pt capsule inside a 44 pt tap target. The strip uses the system footnote style in Regular and scales with the composer's existing text cap. The thread title remains available to VoiceOver when the visible label fades.

The strip and pager share one order. Threads needing approval or a reply lead in the list's attention order. An arriving request keeps the open thread selected. Browsing the strip does not open or read a thread. Tapping a tab, paging, or opening a notification brings the selected tab into view. A hidden question has its own leading capsule that restores the card.

### Results

The B4App-iOS simulator build succeeded. All 70 tests selected by `swift test --filter 'ThreadTab|NeighbourDetails|AsyncQuestionModel'` and all 13 layout tests in `GlassComposerTests`, `TabStripTests` and `TabSwipeTests` passed. The notification test opened the first tab from the twelfth, scrolled away without switching and reopened the same notification. The question test hid the card and restored it from the leading capsule. The suite also covered the largest text size, long transcripts in both appearances, closing tabs, keyboard focus and Reduce Motion.

### Reproduction

Use the iOS layout harness with `LAYOUT_SCREEN=tab-alert` and `LAYOUT_NOTICE=healthy`. It opens twelve threads, including an approval in the first and a question in the second. Set `LAYOUT_OPEN_ALERT=1` to exercise the same open request as a notification tap. The third thread has a long transcript. To start there after opening the other tabs, set `LAYOUT_TABS` to the comma-separated thread IDs in opening order and repeat `thread-3` last.

### Animation verification

The selected button supplies the frame for a persistent glass capsule. The strip stays in the bottom bar when the next thread's draft is loading. A native label clips its text to the proposed width and uses a Core Animation mask only for overflow. The system animates the geometry. The app has no frame timer.

The iOS 26.5 Simulator recording of the twelve-tab fixture showed a temporary duplicate title when the label changed width in an earlier build. In the revised recording the capsule moved between adjacent labels and the short title stayed legible throughout. The signed Local app also showed the new selection under a real thread in the paired simulator.

In a Release harness run with `LAYOUT_TAB_FRAMES=1`, the 129 display-link intervals overlapping eight 320 ms switch windows had a 16.7 ms median, a 58.7 ms 95th percentile and a 71.7 ms maximum. Sixteen exceeded 20 ms. These windows start before the model opens the thread and include draft and transcript work.

A separate Release recording showed 19, 19, 18, 18, 17, 18, 19 and 19 changed strip frames in the first 300 ms from visible movement on each switch, roughly 60 frames per second during the animation. To count, use the original video timestamps, crop the 1206 × 144 strip 286 pixels above the bottom of the 1206 × 2622 capture, and scale to 402 × 48 grayscale. Count frames where more than 65 pixels differ from the previous frame by over 30 levels, separating movements at gaps over 220 ms. Capture timing varies. Some early gaps reached 42 ms. Neither measurement establishes uninterrupted 60 fps or physical GPU performance.

### Returning from Background

The hosted iOS 26.4.1 suite and two iOS 26.5 runs reproduced a missing strip when returning to the first tab. The split view reset its preferred column to the sidebar while the thread remained visible. The shell now waits for the sidebar to appear before leaving the tabs. Both Background return tests and all three tab swipe tests passed locally. The first-tab test checks the selected title and switches to another thread after Back.
