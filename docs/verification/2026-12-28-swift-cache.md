## 2026-12-28: Publish the clean Swift test build before the full suite

Save SwiftPM output on clean main pushes after linking the test bundle and passing the database smoke check. A later failure still fails CI. PRs and merge groups remain read-only, and a cache upload error cannot skip tests. The Xcode caches keep their existing gates.

The [main job at 5fc518a3](https://github.com/cacheplane/b4app/actions/runs/52189260231/job/161411241447) passed both build stages and failed during the 940 s test batch. That prevented publication. Fourteen sampled PR jobs reused f4c15713. The incremental driver traced recompilation to changed module dependencies. Content-derived file times were stable on an unchanged repeat.

| Local incremental build to 55e0014b | Older f4c15713 | Newer 5fc518a3 |
| --- | ---: | ---: |
| Distinct source compilation records | 511 | 297 |
| CPU | 664.38 s | 306.51 s |
| Elapsed | 317.06 s | 224.66 s |
| Peak RSS | 1298.67 MiB | 1244.47 MiB |
| Unchanged repeat source compilations | 0 | 0 |
| Sidebar tests passed | 11 | 11 |

Each replay started in a separate local checkout with a clean seed build. Restored file times before each build and ran swift build --build-tests -j 2 -Xswiftc -driver-show-incremental. Excluded plugins and seed cost. This measures the same target from two cache ages, without network transfer. The 54% CPU reduction applies to this pair only. Disabling indexing separately did not reduce recompilation and is omitted.

Medium risk. A clean build can be available even when its later tests fail. Consumers still compile and run their own gates. The workflow test checks ordering and cache boundaries. Roll back by moving the save step after the suite.
