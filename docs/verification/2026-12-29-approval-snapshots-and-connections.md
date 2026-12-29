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

### Checks after integrating main

After integrating b593d95d, seven iPhone 17 Pro simulator checks passed
with no skips. They covered the inactive approval, foreground and reduced
motion, answering, returning to the list, and two notification journeys.
The first simulator stalled before testing. The prebuilt suite passed after
restarting that simulator, which was then deleted. Hosted iOS on fd36b9dc
passed 123 tests with no skips.

### Mac motion checks

The desktop motion fixtures run with other UI suites. The runner sometimes
observed only the endpoints. One recording missed 1,710 ms of a 350 ms
opening. Another jumped 42 points in 47 ms even with regular samples.
The main branch also showed failures. Deferring sidebar windows did not
solve this and was removed. No workflow or test batch changed.

- The sidebar pointer check reads the three fills from one bitmap. This
  avoids holding the main actor while drawing full images for unused ink.
- The animated cases model a visible window with Reduce Motion off, below
  the desktop. The separate Reduce Motion test sets it on. No system
  preference changes. The tests wait for the sampler to keep up for 300 ms
  before sending the event and display pending updates before reading.
- Opening and turn end each read one accessibility tree per sample.
  The reversal test monitors the live card and answers when the card has
  moved over five points. A missed opening can start a fresh fixture
  before any answer, up to three attempts. A missing opening fails.
  The first reversal is always judged. The original motion assertions
  and gap threshold remain in place.
- In a local negative control on 616c474d, setting Reduce Motion on for
  the three movement tests failed all three, while the dedicated Reduce
  Motion test passed. Restoring the source passed all four. Both approval
  tests then passed hosted, but the pre-line reply comparison failed.
  After switching the reply check to one traversal, 15 focused tests
  passed and the ten-suite batch passed in 99 seconds. The five opt-in
  menu and capture cases remained off.

A separate transcript reveal check missed its final scroll position once
during local investigation. It passed on the unchanged repeat and in the
subsequent ten-suite runs.

### Plan completion moved the reply by one row

The single traversal on b7262f9a showed the card growing from 158 to
184 points and both its top and the reply moving up 26 points. The
composer stayed put. Advancing from the third step to the fourth on
completion changed the command row's identity. The old command closed
as a new placeholder took another 20 points plus 6 points of padding.

The synchronous regression reproduced two command rows, six total
rows instead of five, and an unexpected closing deadline. Using one row
identity per plan turn with separate step-specific display state fixed
all three. The test also checks the final blank text and step change.
The 28 focused checks passed, including this regression, as did the
139-test group in 92.1 seconds.
