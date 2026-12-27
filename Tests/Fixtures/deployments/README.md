# LangSmith package fixtures

Copy the three v1 files from `test/agent-releases/` at
[framework commit 034d5f29c](https://github.com/cacheplane/b4run/tree/034d5f29cd7c20958cb801f0230d464e43c44dcf/test/agent-releases).
Copy the two v2 files from
[framework commit 81b3a0953](https://github.com/cacheplane/b4run/tree/81b3a0953b2e564a5eabceda2939fd8ce56d39a8/test/agent-releases).
Update the producer and consumer together. Check the raw bytes from this
repository root with `shasum -a 256 Tests/Fixtures/deployments/*.json`.

| File | SHA-256 |
| --- | --- |
| `tree-v1.json` | `c15fb9ab8c194be9742f49177c1e42d3ac6bb7ac03e16479e5d5aab9acf14d0e` |
| `qualification-v1.json` | `a63364402001a0b9ec14e886206ab2bc5213242d12d3b5155f27329c9692407b` |
| `langgraph-v1.json` | `989b7d1dfbffc0cdf0c6313e7e34ff11cf262c6e62b8094e8e1bc685b78c9df8` |
| `qualification-v2.json` | `1a83087adc3ef510bb972ed733ac859414c2d7968285f19dac7140e20e5d5ea8` |
| `langgraph-v2.json` | `fc085083201ce71cfa0300a7c348d641fda7588b140ee8da609642c321b9b377` |

The tree vector specifies canonical path, raw contents and executable bit.
For the synthetic inventory each file contains its path, except for
`langgraph.json` which uses the corresponding `langgraph-v1.json` or `langgraph-v2.json` verbatim. The fixture
auth and graph files are intentionally inert. Never submit this inventory.
