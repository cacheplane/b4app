## 2026-12-29: A plan's progress in the thread list

- **Tests:** `PlanProgressTests`, `PlanStripTests`, `ActivityQueryTests.planProgressFollowsTheFixture`, `MirrorActivityTests.planProgressFollowsTheFixture`, `aChangedPlanTouchesItsThread`, `SessionTests.theListHearsOfAStepOnce`, and the strip's in `SidebarViewsTests` and `PhoneListViewsTests`. Each was seen to fail first, but for `aStepFinishingHoldsNothing`, which guards what the list already did.
- **What reading the list costs,** with 500 quiet threads and one of 20,000 items, before and after; the least of 25 to 40 reads on a busy Mac:

  | | Before | After |
  | --- | --- | --- |
  | Mac's store, nothing running (server time) | 3.95 ms | 4.37 ms |
  | Mac's store, the long thread running with no plan | 3.93 ms | 10.92 ms |
  | Mac's store, the long thread running, plan written late | 3.87 ms | 9.14 ms |
  | Mac's store, the long thread running, plan written first | 3.93 ms | 8.41 ms |
  | Phone's mirror, nothing running (processor time) | 23.6 ms | 24.6 ms |
  | Phone's mirror, the long thread running | 24.7 ms | 25.0 ms |

  At rest the Mac reads the same pages as before. The phone's medians do not differ.
- **Streaming:** the review found that each piece of streamed text read the plan too. That read now leaves it out (`threadForEvent`): 0.53 ms for the 20,000-item thread, against 3.94 ms with it.
- **How long plans are:** the owner's own store held no plan when it was counted, so eight as the most segments rests on the width alone.
- **Pictures** of 0, 2, 5, 6, 8, 9 and 30 steps, a long title and a task marker, light and dark, for the Mac and for the phone's numbers drawn on the Mac, the phone's also at an accessibility size: `B4APP_SNAPSHOT_DIR=<dir> swift test --filter planPictures`.
- **Not checked:** a real runtime's plan moving in the running app's list, and VoiceOver on a device.
