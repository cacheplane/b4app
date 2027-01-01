## 2027-01-01 (parallel iOS layout tests)

- **D-440 Share layout tests between the two Macs that build the apps and run the iOS fixture (amends D-348 and D-414).** In [13 recent full PR runs](../verification/2027-01-01-test-audit.md) the iOS layout worker finished last every time. The app worker took under ten minutes at the median. Use that spare time without requesting a fourth Mac.
  - **Selection.** On a full parallel run the app Mac takes Background, glass composer and tab swipe tests after desktop recovery. One class list in `Scripts/test-ios-layout.sh` gives the app Mac its selection and the layout Mac its exclusions. A new class goes to the layout Mac. A layout-only run, the queue and local runs execute the full bundle.
  - **Evidence.** Both Macs use the same workflow steps and publish distinct results. The required layout check verifies both workers and both layout outcomes whenever split. Runner-loss classification follows both dependencies. Keep one cache writer for the layout build on main.
  - **Cost.** Two simulator boots and two harness builds consume extra runner minutes. Recheck the balance against class durations and assignment waits as the suites grow.
