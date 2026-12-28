## 2026-12-28: Project sync and private preview recovery

The [operator guide](../../Preview/README.md) describes the four parts of the
[pilot](../decisions/D-395-project-sync-private-previews.md). The Mac coordinator
used a temporary copy of the three-agent Release Team example. A local Hub
companion authenticated a synthetic Mac against disposable PostgreSQL. A
private versioned bucket in a loopback S3 emulator received the source.

| Check | Evidence |
| --- | --- |
| Backup | Generation 1 stored 11 files with previews disabled. |
| Edit | A change to the Release Notes prompt and separate preview consent produced generation 2. Only one new file transferred (186 bytes). |
| Build | The pinned Linux container ran the existing B4 CLI offline. The worker checked all 18 staged files against the stored revision and operator approval. |
| Submit | One private server in the dedicated US b4run workspace. Create, package upload and revision submission returned 201, 200 and 200. The worker recorded the provider receipt before an injected interruption. |
| Recover | The first observation found deployment in progress. A fresh worker reconciled the original server and revision without another submission. |
| Ready | Owner and peer found the same assistant for each graph. Anonymous searches returned 401. The three IDs were distinct. Nine searches ran and no model prompt was sent. |
| Remove | Deletion returned 204. Lookup returned 404 and the named server was absent. The linked trace project disappeared and three associated trace projects were identified by workspace, name, creation time and ID and deleted. Two subsequent inventory checks found zero servers and zero projects. |

The hosted graph names were `hello`, `ops_striage_utoday` and `release-notes`.
The provider shortened the server name in its hostname. The client now
checks the control-plane identity and the observed US hostname format.
The following SHA-256 values tie the source snapshots to the reviewed stages.

| Revision | Source tree | Stage |
| --- | --- | --- |
| Original example | `b48f73e0e181bcc2ec4961b79753b50c2ca4a7d25b40cd7a16068f5fe23e74b4` | `5ce3972a2ac6cf78192165f5a0d02de45ab0f32b908c08f0ecf4c0f228cf2c80` |
| Edited prompt | `6b49dd1e25769714cd6a496d6cbde12da43d89e0e6f5e72b63d5d0ecf64c98aa` | `55efba9d5d8718ce547bde4f475fc97fd5fed557edf3357fc966f328b7dbe832` |

## Local regression checks

After the trial, targeted Swift tests covered replacement sessions, late
receipts, retries and pause. Rust tests exercised writer fencing and atomic
revision commits. Node tests covered grant enforcement, storage, provider
responses and recovery. Docker rebuilt the example and edited prompt and
rejected dependency drift.

The [local rehearsal](../../Preview/test/rehearse.py) uses the real watcher,
registry, storage client and isolated builder with a simulated provider.
It lost one observation, recovered the receipt, superseded generation 3,
verified generation 4 before removing generation 2, replayed a pause and
removed the replacement. Only the earlier single preview used LangSmith.

Consent was injected in the acceptance test. Signed Mac prompts, the local
reverse proxy, hosted B4 services, cloud storage, phone status and source
restore were outside this trial. Discovery does not establish agent behavior.
