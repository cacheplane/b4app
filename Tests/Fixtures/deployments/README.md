# LangSmith package fixtures

Copy the three files from `test/agent-releases/` at
[framework commit 034d5f29c](https://github.com/cacheplane/b4run/tree/034d5f29cd7c20958cb801f0230d464e43c44dcf/test/agent-releases).
Update the producer and consumer together. Check the raw bytes from this
repository root with `shasum -a 256 Tests/Fixtures/deployments/*.json`.

| File | SHA-256 |
| --- | --- |
| `tree-v1.json` | `c15fb9ab8c194be9742f49177c1e42d3ac6bb7ac03e16479e5d5aab9acf14d0e` |
| `qualification-v1.json` | `a63364402001a0b9ec14e886206ab2bc5213242d12d3b5155f27329c9692407b` |
| `langgraph-v1.json` | `989b7d1dfbffc0cdf0c6313e7e34ff11cf262c6e62b8094e8e1bc685b78c9df8` |

The tree vector specifies canonical path, raw contents and executable bit.
For the synthetic inventory each file contains its path, except for
`langgraph.json` which uses `langgraph-v1.json` verbatim. The fixture
auth and graph files are intentionally inert. Never submit this inventory.
