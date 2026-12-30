## 2026-12-29: Run the Mac thread card motion tests apart from discovery

High reliability impact, low risk. The first 20 CI runs after #486 had 12 Swift jobs with motion failures out of 19. Concurrent UI tests ran during the failed 42-point transitions in jobs 162310459435 and 162391209630. Serializing the suite alone still lets other suites use its main thread.

Run ThreadCardViewTests in its own process at width one, reuse the existing build, and exclude it from the other batches. CI still reports failure even when later batches pass. Local focused runs and motion assertions are unchanged.

In one paired local run on the same test bundle, the three affected cases took 35.50 → 6.58 seconds combined. The whole affected batch took 215.92 → 188.69 seconds including startup. CPU increased from 94.36 to 111.34 seconds and peak process RSS rose from 396.09 to 436.94 MiB. Host load varies. Both runs passed and the 139 test names and skip states matched exactly, split into 85 and 54 after isolation.

Four driver tests failed before the change. All seven passed after, including failure propagation. ShellCheck and Swift format lint passed.

The first hosted run of this change [still missed intermediate frames in two cases](https://github.com/cacheplane/b4app/actions/runs/52557111762/job/162614669497). Isolation alone cannot force a hidden window to animate. Integrated main's #490, which simulates a visible window, selects motion explicitly, waits for the sampler to keep up before sending an event and reads related positions from the same traversal. All 85 discovery and 54 card tests passed together locally in 206.23 seconds (90.79 CPU seconds, 491.53 MiB peak RSS). The new process has a startup cost and is intended to protect frame sampling under load. No assertion was relaxed.

A later sample with #490 still caught the closing reply moving up 44 points before moving down. Main's #503 aligns the system motion setting inside the test process with the motion-enabled view. The dedicated process keeps that setting out of unrelated suites. The Swift checks passed on that combination. The subsequent failures were in the iOS Back transition, so the final branch includes the fix from #501 through main.

In [the combined run](https://github.com/cacheplane/b4app/actions/runs/52658159934/job/162959663708)
the requested command initially appeared in the card but failed containment
700 ms later. The original case passed six times locally. It opened a hidden
window. It now uses the same simulated visible window and 300 ms readiness
check as the other motion tests. Both containment checks and the 700 ms wait
remain, with the final frames reported on failure. All 58 card tests passed
in one local process in 65.196 seconds. This does not establish a cause for
the hosted failure.

[Another hosted run](https://github.com/cacheplane/b4app/actions/runs/52665936054/job/162985527094) saw command 15 pass through the card as it opened, then fail the single check 700 ms later. That test now uses the same visible window and readiness check as the animation tests. It samples the card and command from the same tree, requiring a full 700 ms of sampled containment. The focused test took 1.37 seconds locally before and 1.25 seconds after within a passing run of all 58 card tests. Temporarily requesting command 1 instead of 15 failed the visibility check as intended. The correct request was restored.
