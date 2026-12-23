# iOS navigation and banner regression tests

Run `./Scripts/test-ios-layout.sh` from the repository root. It requires Xcode, XcodeGen, and an iOS 26 iPhone Simulator. It generates its project under `.build/iOSLayout` and keeps an `.xcresult` bundle with screenshots. CI runs it in one job, "iOS layout tests", reported under the required check "iOS navigation and banner regression tests".

The fixture app renders the shipped `WorkspaceRootView` and `SyncBanner` over an in-memory mirror and fake relay. It never accesses the owner's account, Keychain, hub, mirror, or installed app. These are fixture UI checks, not physical-device or live-hub checks.

Three journeys, five app launches (D-244), the glass composer's checks, the tab strip's, the tab swipes' (D-288), the thread list's (D-347), its cards' answers' and the Background page's:

| Journey | What it drives |
| --- | --- |
| `testWorkspaceNavigationJourney` | The list with a sync notice, into a thread and Back, the Search sheet; a scrolling list |
| `testHealthyComposerJourney` | No notice when healthy; the home composer's 16 pt gutters; the thread and new-thread glass composers' ＋, draft and Send insets; the "Start in" sheet from the ＋ menu |
| `GlassComposerTests` | The glass ＋ and capsule on a thread and a new thread, no picker row, the ＋ menu's items, the ＋ and Send hittable at the largest text size |
| `TabStripTests` | The tab strip under the thread's composer: the active tab expands, a notification reveals the leading approval, a tap switches, a long press closes a tab or the others (then the one tab left neither pages nor has a tab to its left), hidden while the keyboard is up, back after a drag or a tap on the thread puts the keyboard away |
| `TabSwipeTests` | Swiping between tabs on the thread and on the capsule, Back by a swipe only from the first tab, a wide code block keeping its own swipe, no paging while writing; the same swipes under Reduce Motion (`LAYOUT_REDUCE_MOTION=1`) |
| `ThreadListLayoutTests` | The thread list on the `states` screen: no title drawn; tiles, cards and rows on shared edges; a row opening from its edges; the counts filtering, and a filter staying on through a thread; a card hidden by a short and a full left swipe and from its menu, with nothing sliding under Reduce Motion; a project folding; an opened approval still a card and a read failure a row after Back; the largest text size |
| `CardAnswerLayoutTests` | Answering from a card on the `states` screen: what the approval's card says and its two buttons; Allow once waiting for the Mac, then the card leaving; an accepted answer that never syncs staying closed until Open takes its place; a refusal's words and the buttons back; the answers waiting for the link, with "Connecting to the hub…" after five seconds and no card changing its height; an offline Mac leaving Open; a change to the list, or a narrower one, holding the answers for a second; Review over Deny at the largest text size; a full line of a command drawn whole at every text size and width; a card growing and shrinking a little at every frame with what is under it, a new card only once the rows have moved, both before any answer can be pressed, and at once under Reduce Motion, in a narrower list and when Back shows the list again; no brief read while a thread covers the list |
| `BackgroundPageTests` | The thread's Background capsule before its ⋯ menu ("A task failed" first, none on a thread without tasks) pushing the Background page; two square tiles a column inside 16 pt margins with an 8 pt gap, Ended below, one column at the largest text size; Stop all's confirmation and a tile's Stop showing `stopping`, Stop all disabled while the Mac is offline (the tiles still drawn), the app's sync notice on the page under its bar; Back and the edge swipe returning to the thread from the first and the second tab, a swipe on the page not paging tabs; the page clearing the failure marker; a task notification opening the page; the same under Reduce Motion |
| `testNotificationOpenJourneys` | Opening a notified thread cold and warm, waiting for its sync |

Every layout check of a thread or a new thread confirms the screen's title is drawn (from its own screenshot); the list draws none, and is known by its count tiles, or by the "New thread" field once it is scrolled. Each also confirms that a notice does not cover the title, the tiles or the navigation buttons, and that the list's controls can be hit. The banner's copy, precedence and timestamps are checked by `SyncBannerContentTests` in the Swift package.

The `tab-alert` screen uses the in-memory mirror with a pending approval on thread-1, a question on thread-2 and ten more tabs. Hide the question to see its leading capsule. Set `LAYOUT_OPEN_ALERT=1` for a button that opens the approval through the notification route. `LAYOUT_TABS` overrides which threads to open in order.

On the list, `LAYOUT_ARRANGEMENT=byEnvironment` stores that arrangement, and `LAYOUT_ARRIVE_AFTER=<seconds>` raises an approval on the `states` screen after that long, to record a card's hairline.

The `states` screen's approval can be answered, and `LAYOUT_ANSWER` says how the fake Mac takes it: `accept` (the default: it replies, and the thread's rows follow a second later), `accept-only` (they never do), `refuse`, or `hold` (it never replies). `LAYOUT_NOTICE=connecting` leaves the phone's link down. Darwin notifications change the screen while a test runs, each named `com.cacheplane.b4app.layout.` and then `raise-approval` (another thread asks), `raise-long-approval` (the same, with a command and a reason three lines long), `grow-ask` and `shrink-ask` (the approval gives its reason in three lines, or in one again), `link-up` (the link's hub greets it) or `narrow` (the window is 240 pt wide); outside a test, `xcrun simctl spawn <device> notifyutil -p <name>` posts one.

A card is one accessibility element, so the harness marks its buttons itself (`Harness/CardFixture.swift`): the cards report each button through `\.cardButtonFrames`, which the app never sets, and a clear `fixture.card-button` element that takes no touch stands over it, labelled with the button's and the thread's titles and valued `enabled` or `disabled`. `fixture.card-button-log` holds every change to them with the app's own time, since a look from a test can take longer than the second a change holds the answers, and `fixture.brief-reads` counts the `thread.brief` reads. `fixture.card-motion` holds where every card was drawn, read from its layer at each frame of the app's own display link in which one moved (`Harness/CardMotionProbe.swift`). `UITests/CardMotion.swift` tells an eased change from a jump by the time that passed between those frames, so a frame the app was late with may go as far as the easing does in that long and no further; where a frame came so late that both would look the same it says so, and the test makes the change again, up to five times, and is then skipped, neither passed nor failed. The `chip-fit` screen (`Harness/ChipFit.swift`) draws a card with a full line of a command at the twelve text sizes and five widths, and says which are cut.

The Background screens (`LAYOUT_SCREEN=background`, thread-1 open among three tabs, or `LAYOUT_TABS` naming the tabs to open in order; `background-notification`, at the list with a "fixture.open-task-notification" button) give thread-1 three task rows: "npm run dev" running with its URL, "npx tsc --watch --noEmit" running, and "npm test -- --watch" failed. The rows reach the page through the mirror, as synced rows do: `Harness/LayoutApp.swift` applies them to the in-memory `MirrorStore` as `backgroundTasks` `StoredChange`s, so the thread's read, its running and unseen failed counts, and the seen stamp the page writes (`threads.tasksSeenAt`, written locally and forward only) are the mirror's own. Stop goes through the mirror's relay: the fake hub link answers a relayed `backgroundTask.stop` command as the Mac would, with a reply naming the open rows it stopped as `stopping`, which the mirror shows until a synced row is as new.

The fixture app logs when its main thread stalls for more than a quarter of a second and where it was (`main stack`), when each touch reaches it, and how long each context menu took to make (`menu made`, with `menu stack` every 20 ms while it is made) (`Harness/FixtureTrace.swift`, lines starting `LAYOUT-TRACE` in the Simulator's log); CI saves them as `layout-trace.log` beside the results, to read a failed gesture test by. A swipe that must end in the system's Back is `swipeBack` (`UITests/Waits.swift`): Back finishes only once the page is past the middle of the screen.

The script fails when xcodebuild fails or when the run executed no test. To run one journey:

```sh
./Scripts/test-ios-layout.sh \
  '-only-testing:WorkspaceLayoutTests/BannerLayoutTests/testWorkspaceNavigationJourney()'
```

To choose a device and result location:

```sh
B4APP_LAYOUT_DESTINATION='platform=iOS Simulator,id=<device UUID>' \
B4APP_LAYOUT_RESULTS=/tmp/banner-layout.xcresult \
  ./Scripts/test-ios-layout.sh
```

For a manual tab timing run, launch the harness with `LAYOUT_SCREEN=tab-alert`, `LAYOUT_NOTICE=healthy` and `LAYOUT_TAB_FRAMES=1` using the default tab list. After opening the tabs, the harness moves through eight neighboring threads using the same model action as a tap. Compare runs on the same simulator and build configuration. The display link measures main-thread scheduling. Measuring actual GPU presentation requires a device trace.

Add `LAYOUT_TAB_LARGE=1` to put 100 more turns (201 display items total) in each of threads 8–12. Each switch prints the destination, item count, time until the destination detail is observed (polled every 10 ms), and display-link gaps over 16.7 ms through the following 650 ms settle period. Each gap gives the start offset from the open and its duration in milliseconds. A negative offset marks a frame already underway. The summaries cover the 300 ms strip motion, the original 320 ms comparison window, the handoff through 150 ms after the destination detail appears and an extended window through 600 ms after it appears. These start at the tap. The separate landing window starts 300 ms after the tap and ends 150 ms after observing the detail. Each window includes intervals crossing its boundaries and reports counts above 16.7 ms and above the previous 20 ms threshold. Check the extended window for deferred work. Observing the model does not measure when the editor becomes interactive or when the display presents the live page.

Combine this with `LAYOUT_TAB_SYNC=1` to give threads 4–7 large histories too. The probe applies and publishes a batch of three title changes to threads 4–6 about 65 ms after each tap. None is visible or adjacent during the measured switches. The fixture checks that the mirror accepted all three changes. This exercises the local sync and refresh paths without a live provider or network latency.

With `LAYOUT_TAB_LARGE=1`, add `LAYOUT_TAB_DRAFTS=1` to restore a different saved draft on each switch between threads 8–12. This can run with or without the sync burst.

The frame probe stops if the selected thread, large item count or seeded draft is wrong after settling. For the layout test only, `LAYOUT_TAB_DRAFTS=multiline` with `LAYOUT_TAB_LARGE=1` puts a three-line draft on thread 11 and a one-line draft on thread 12.
