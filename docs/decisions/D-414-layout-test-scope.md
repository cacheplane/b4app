## 2026-12-29 (CI for the layout harness)

- **D-414 Build the layout project for its own inputs (amends D-358).** Changes confined to `Tests/iOSLayout/` keep the package job, including recursive Swift format lint, and the iOS layout job. The standalone XcodeGen project owns those sources. The shipped apps and Mac smoke project do not consume them, so omit their build job for that scope. XcodeGen and SwiftPM cache setup run for either project, including on the Queue Mac. Mixed changes still take the union of inputs. Keep the protected gates, main coverage and fallback for unknown roots.
