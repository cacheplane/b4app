## 2026-12-29: Approval snapshots and standalone connections

### Device finding before the fix

A request arrived with the paired iPhone app in the background. The switcher
showed the previous question and buttons over the incoming approval. The
foreground list and Review sheet were legible. The phone declined the request.
Its expanded step showed the correct tool and the fixture recorded no extra
execution. This used the 0.1.5 Mac candidate from ac6a6c0a, the production
relay and a local 0.15.18 server with a simulated provider. The owner reported
the phone updated. Its installed build number was not independently checked.

For that window the Hub logged one approval key. Apple returned HTTP 200
for its alert at 04:17:01 UTC and its withdrawal at 04:17:18 UTC to the same
two destinations. The request was opened from the list. A forwarded tap and
removal from a locked phone’s Notification Center remain unverified on this
build.

### Regression checks

On iOS 26.5 the simulator harness drives the actual sidebar through the
inactive scene phase while keeping its frame sampler running. Before the fix,
the approval grew from 184 through 188, 191, 194, 197, 200, 203, 205 and 208
to 224 points. The regression requires only the two endpoint heights, the
normal gap below and working answers on return. The harness cannot observe
the system switcher snapshot itself.

Before the new command, the coordinator accepted another thread on the
profile after attempted removal and returned the same ID on re-add.

The iPhone 17 Pro simulator on iOS 26.5 passed all five focused tests with
zero skips. The inactive approval used the two expected heights, foreground
growth still animated, and the list accepted an approval. The notification
open journeys and the tab strip’s leading alert passed with fixture data.
The worktree’s simulator was removed afterward.

The local Swift run passed 77 tests across 11 suites. The new checks exercise
the exact-ID command, the revision guard, open and busy threads, managed
routes, standalone Agent Protocol removal, archived reads, event publication,
picker and filter updates, and adding a runtime again. They used a private
PostgreSQL cluster. The run also included notification outstanding-state and
push environment checks. Swift format lint and the documentation check passed.

### Mac motion checks

Three hosted package runs sampled only the extremes of the reversing card.
The opening test on main also missed intermediate positions. Both tests
measure the Mac thread view, separate from the phone sidebar. The opening
check now takes its five positions from a single accessibility traversal.
The reversal check reads the same live card and answers when it has moved
over five points, without first waiting 150 ms. Failures report positions
with elapsed milliseconds. The motion assertions are unchanged.

In one local diagnostic run the card started at 474 points, reached 464.5
when answered, rose to 441 and returned through intermediate values to 474.
Both tests passed together seven times locally after the sampling changes.

The hosted reversal then passed. The opening check recorded a 1,320 ms
pause after 121 ms of a 350 ms movement. Repeating the opening on a
stalled sample still failed in the hosted batch. The same batch locally
showed a 5,368 ms gap and a preview timeout while the sidebar pointer
check took 11.95 seconds. The pointer check was drawing full bitmaps for
each control and measuring ink it never used.

Removed the experimental retries. The pointer test now takes all three
fills from one bitmap and yields between pointer positions. Both scales
and the original 30-second deadlines are retained. The unchanged batch
of 139 tests in ten suites passed twice locally, with the pointer check
taking 3.91 and 1.73 seconds. The five opt-in capture and menu cases
stayed off. No test job or scheduling changes.

After integrating the list catch-up change from b593d95d, the iPhone
17 Pro simulator on iOS 26.5 passed seven tests with zero skips, including
the inactive approval and the card that grew under another thread.
The first simulator stalled before running tests. The prebuilt suite
passed after restarting only that simulator, which was then deleted.

The full hosted iOS suite on fd36b9dc passed 123 tests with no skips.
The Mac batch still missed a turn end on one run and a reversal on
another. Six isolated runs of the three motion tests all passed.

With main through bce5b31b the three checks require 300 ms of settling
with just the card screen open and no sample gap over 80 ms before the
event. They measure the first event, with the original assertions.
The focused run passed 38 tests. The original ten-suite batch passed
in 104.5 seconds. The reversal waited for the sidebar checks to finish.

On 56f19671 the hosted runner did settle, then sampled the first change
1,710 ms after the initial position. That is later than the entire
350 ms opening. Before sending an answer the reversal test now requires
a timely sample of the opening. It creates at most three fixtures to
obtain that precondition and fails with the traces if none qualify.
A missing opening fails and the first answer is always judged. All
three focused tests passed and the ten-suite group passed in 115.2 s.

Hosted 22350bb0 passed the reversal, but a sidebar fixture could still
start during the opening. New sidebar windows now wait while one of
the three card tests records. Already open windows can finish. Closing
the card releases the wait, including on a thrown error. These changes
are confined to the test harness. All 42 sidebar, grid and motion tests
passed together. The ten-suite run passed the three motion checks but
missed the scroll position in a separate transcript reveal case. An
unchanged repeat passed all ten suites in 109.7 seconds.

On d5332db9 the first change took 47 ms and the sampler kept up,
so a busy main actor alone does not explain the failures. Removed the
sidebar window coordination. The three animation fixtures now model a
visible window with Reduce Motion off, and ask AppKit to display pending
updates before reading positions. The real windows stay below the desktop.
The separate Reduce Motion test still sets it on. No system setting changed.
The focused 15 tests passed, as did the ten-suite run in 110.6 seconds.
