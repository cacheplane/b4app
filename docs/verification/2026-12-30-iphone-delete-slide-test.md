## 2026-12-30: A thread deleted in the middle of a slide is tested at any speed

`testAThreadDeletedInTheMiddleOfASlideGoesToTheList` deletes the thread in front in three slides: Back tapped on its Background page, a swipe on that page let go of early, and a swipe from the thread to the list let go of early. It did not hold those slides open, as `testAThreadOpenedAsTheListSlidesInStaysOpen` does since `2026-12-29-iphone-slide-test.md`, so on a slow Mac the deletion could come after the slide, where there is nothing to test, and the test passed all the same. The app did what it should in every run here.

One Mac, iOS 26.5 Simulator. The deletion was made late by hand, and the rule the test is for, that the move to the list waits for a slide under way (`DetailStack.settled`), was taken out by hand. The three slides ran as tests of their own.

| Deletion | Before, with the rule | Before, without it | After, with the rule | After, without it |
|---|---|---|---|---|
| On time | passes, all three during the slide | the third fails | passes, twice | the second and third fail |
| 0.7 s late | passes, the first after its slide | the third fails | passes, twice | the second and third fail |
| 2.5 s late | not run | **passes**: the first and third after their slides, the second in a later one | passes, twice | the second and third fail |

- **The slide is held.** `delete-first-mid-slide` and its two siblings now use `DrawnScreens.holdNextSlide`: the slide is not over until the thread deleted is no longer the open one, and 0.1 s more for the shell to hear of it. The test fails if the deletion was not during a slide.
- **The first slide does not depend on the rule**: the tapped Back passes without it at every delay. It stays, since it was wrong before [#494](https://github.com/cacheplane/b4app/pull/494) for another reason (`2026-12-29-deleted-thread-to-the-list.md`).

### The helper that waits for a slide to end

In the first round of these runs two of the nine with the rule stopped before anything was deleted: "A slide does not end", with the launch's own slide just begun. `armForTheNextSlide` waited until no two screens were in the window, which is also so in the moment before that slide begins. It now waits until the screen it is to start from stands alone. The 18 with the rule and 9 without it after that all began as they should. The few logs of GitHub's runs looked at do not have this failure.

### Not looked at

A hosted Mac, and how late a deletion really is there.
