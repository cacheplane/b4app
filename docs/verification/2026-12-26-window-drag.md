## 2026-12-26: Keep the desktop drag within the screen

The [failed smoke job](https://github.com/cacheplane/b4app/actions/runs/51943452717/job/160599112911) timed out waiting for x=92. The 1,000 pt window had started at 12, so that destination was 68 pt off the runner's 1,024 pt display. The assertion that the window would fit failed on this geometry. A separate 820 pt fixture now leaves 22 pt after a centered 80 pt drag. Choosing the roomier side kept the targets on-screen in a geometry sweep of all 205 integral starting x positions.

The new test runs independently of the sheet cancellations, three-column layout and double-click preference. It checks both destinations, the original 3 pt position tolerance, height, width and return to origin with no retry. An extra fixture launch is the cost. The fit check demonstrates geometry only. The hosted smoke test is the real mouse-event check.
