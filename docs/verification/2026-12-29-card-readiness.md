## 2026-12-29: Wait for the covered card fixture to publish each change

High potential reliability impact, medium risk.

Wait for the approval card to disappear, then wait for a per-attempt acknowledgment from the fake Mac before returning to the list. The accessibility probe reads the count on demand. No changes to app code, expected heights, spacing, post-return timing limits or answer routing. The existing retry and skip logic still applies if the app draws the brief too late.

With a temporary four-second delay before the fixture applied its change, the prior test skipped and the wrapper exited 1 in 119.66 seconds. With the acknowledgment it passed without a skip in 65.77 seconds. Removed the injected delay before the normal runs.

On the same iOS 26.5 Simulator, the covered-card case took 35.51 → 21.92 seconds. All four focused card cases passed in both runs with no skips. The other three include the accepted answer and both new-card growth cases fixed in #481. These are single local timings and the delayed case is the reliability check. Swift formatting and diff checks passed.
