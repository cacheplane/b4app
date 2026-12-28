## 2026-12-28 (Swift build cache)

- **D-388 Save a clean main Swift build after the test bundle links and its database check passes (amends D-244).** A later test failure prevented a clean main build from replacing an older cache. Fourteen PR jobs kept using that older module graph. The [replay](../verification/2026-12-28-swift-cache.md) measured the cost of rebuilding dependents.
  - Only a push to main saves. Main restores no build cache. A failure up to and including the database check prevents publication. The cluster is outside the cached paths. A cache write error is nonfatal so the suite still runs.
  - A cached build may now come from a commit with a failing test. Every consumer still builds and runs its required tests. The package gate, cache keys, Xcode cache rules and rollback by version bump are unchanged.
