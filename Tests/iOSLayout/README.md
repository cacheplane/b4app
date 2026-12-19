# iOS navigation and banner regression tests

Run `./Scripts/test-ios-layout.sh` from the repository root. It requires Xcode, XcodeGen, and an iOS 26 iPhone Simulator. It generates its project under `.build/iOSLayout` and keeps an `.xcresult` bundle with screenshots. CI runs it in one job, "iOS layout tests", reported under the required check "iOS navigation and banner regression tests".

The fixture app renders the shipped `WorkspaceRootView` and `SyncBanner` over an in-memory mirror and fake relay. It never accesses the owner's account, Keychain, hub, mirror, or installed app. These are fixture UI checks, not physical-device or live-hub checks.

Three journeys, five app launches (D-244), the glass composer's checks, the tab strip's, the tab swipes' (D-288), the thread rows' and the Background page's:

| Journey | What it drives |
| --- | --- |
| `testWorkspaceNavigationJourney` | The list with a sync notice, into a thread and Back, the Search sheet; a scrolling list's large and collapsed titles |
| `testHealthyComposerJourney` | No notice when healthy; the home composer's 16 pt gutters; the thread and new-thread glass composers' ＋, draft and Send insets; the "Start in" sheet from the ＋ menu |
| `GlassComposerTests` | The glass ＋ and capsule on a thread and a new thread, no picker row, the ＋ menu's items, the ＋ and Send hittable at the largest text size |
| `TabStripTests` | The tab strip under the thread's composer: the active tab expands, a notification reveals the leading approval, a tap switches, a long press closes a tab or the others (then the one tab left neither pages nor has a tab to its left), hidden while the keyboard is up |
| `TabSwipeTests` | Swiping between tabs on the thread and on the capsule, Back by a swipe only from the first tab, a wide code block keeping its own swipe, no paging while writing; the same swipes under Reduce Motion (`LAYOUT_REDUCE_MOTION=1`) |
| `ThreadRowLayoutTests` | A thread that is not quiet at 60 pt on two lines and a quiet one at 44 pt, on the same margins; the row growing, still hittable, at the largest text size |
| `BackgroundPageTests` | The thread's Background capsule before its ⋯ menu ("A task failed" first, none on a thread without tasks) pushing the Background page; two square tiles a column inside 16 pt margins with an 8 pt gap, Ended below, one column at the largest text size; Stop all's confirmation and a tile's Stop showing `stopping`, Stop all disabled while the Mac is offline (the tiles still drawn), the app's sync notice on the page under its bar; Back and the edge swipe returning to the thread from the first and the second tab, a swipe on the page not paging tabs; the page clearing the failure marker; a task notification opening the page; the same under Reduce Motion |
| `testNotificationOpenJourneys` | Opening a notified thread cold and warm, waiting for its sync |

Every layout check confirms the screen's title is drawn (from its own screenshot), that a notice does not cover the title or the navigation buttons, and that the list's controls can be hit. The banner's copy, precedence and timestamps are checked by `SyncBannerContentTests` in the Swift package.

The `tab-alert` screen uses the in-memory mirror with a pending approval on thread-1, a question on thread-2 and ten more tabs. Hide the question to see its leading capsule. Set `LAYOUT_OPEN_ALERT=1` for a button that opens the approval through the notification route. `LAYOUT_TABS` overrides which threads to open in order.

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

For a manual tab timing run, launch the harness with `LAYOUT_SCREEN=tab-alert`, `LAYOUT_NOTICE=healthy` and `LAYOUT_TAB_FRAMES=1` using the default tab list. After opening the tabs, the harness moves through eight neighboring threads using the same model action as a tap. It prints display-link intervals overlapping the first 320 ms of each switch. Compare runs on the same simulator and build configuration. These timings include loading the thread and draft and do not measure physical GPU presentation.
