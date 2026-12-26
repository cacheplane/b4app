## 2026-12-25: Measure ordinary test database setup

A temporary debug probe warmed the cluster with a raw endpoint. On main, five raw creations took a median 265 ms plus 129 ms to open and migrate. The new path pays for one extra database and runs the 18 migrations once per process. Twelve serial fixtures including the first and a ledger check took 4.01 s on main and 12.47 s and 4.47 s on two subsequent runs. These unpaired totals regressed under changing host load.

For a concurrent-load control, each new run then alternated the original raw endpoint plus normal initializer with the template path, reversing order each pair. Across 24 warm pairs, median setup from entry to return was 472 → 402 ms, combined setup 15.36 → 11.39 s, with clones faster in 15 pairs. The median body (read the ledger and close) took 0.59 ms on both sides. Median client process CPU for setup plus body was 97 → 76 ms, excluding PostgreSQL. The first clone took 484 and 475 ms. The warm comparison excludes that first call. No full CI speedup is established.

The original setup failed the shared-ledger assertion. The new one passed 39 tests at width eight across TemporaryWorkspaceTests, ActivityQueryTests, EnvironmentHistoryMigrationTests, OrganisationSchemaTests and AgentProtocolMigrationTests. Separate fixture names, schema isolation after DDL and pending migration status on a raw endpoint are covered.
