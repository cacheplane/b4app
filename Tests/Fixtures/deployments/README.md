# LangSmith package fixtures

Copy the three files from `test/agent-releases/` at
[framework commit 5c92da65b](https://github.com/cacheplane/b4run/tree/5c92da65bfe4594d507bdb8b55362b9a13a94944/test/agent-releases).
Update the producer and consumer together. Check the raw bytes from this
repository root with `shasum -a 256 Tests/Fixtures/deployments/*.json`.

| File | SHA-256 |
| --- | --- |
| `tree-v1.json` | `294ddc986ea6e74f47144053c1398f13d77586d3dbaec490e2604d069f446a94` |
| `qualification-v1.json` | `6ddbe308e751b38a6ca8e5fc5eadd0294783d6516db155bbb98584c3e4519a2b` |
| `langgraph-v1.json` | `a9dc450a0906fbe438ca35824d1279ec3d3e47fc78799edfad24f9812546f30d` |

The tree vector specifies canonical path, raw contents and executable bit.
For the synthetic inventory each file contains its path, except for
`langgraph.json` which uses `langgraph-v1.json` verbatim. The fixture
auth and graph files are intentionally inert. Never submit this inventory.
