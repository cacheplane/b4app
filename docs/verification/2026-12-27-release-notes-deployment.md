## 2026-12-27: Local project packaging and hosted Release Notes recovery

**Packaging.** We tested a standalone Release Notes project and a second
project that also contains Hello. Both used Node 24.20.0, the published
B4 CLI, SDK and LangChain adapter 0.15.18, LangGraph SDK 1.11.2 and npm
lockfile v3. The CLI typecheck passed in each project.

The account coordinator invoked each project's own installed CLI. Its
output matched an independent `b4 pack` in a clean environment. We compared
the files and checked both outputs with the built Mac CLI. The local
inspection correctly returned `unverified`.

| Project | Files | Stage SHA-256 |
| --- | ---: | --- |
| Release Notes | 12 | `12809c00f0b52baf1c2c9a3f25f29d53a5d58594441091c70f639dfd3bb4aa1a` |
| Hello and Release Notes | 16 | `b574c33af5e9b86dc3ca1b01f8be1edfb39799064a4c7eb166a209192fed7d6e` |

Both routes were present in the second package. A synthetic dotenv entry
was absent. Only the single-agent build qualified for the Release Notes
hosted check. We generated both projects from the framework's synthetic
fixtures following the [operator guide](../langsmith-deployment.md).

**Local checks.** The focused Swift run discovered 163 tests across 18
suites. All 161 enabled tests passed. The two opt-in tests ran separately
to build both projects and render the Mac components. The checks cover
refusing untrusted code,
changed selection, new and nested paths, output collision, symlinks,
timeout, cancellation during a build, account changes, key isolation,
marker substitution, tool arguments, draft mismatch and access denials.
Strict Swift formatting passed. We rendered the Mac components using
synthetic data. The packaging and live tests use injected consent and a
temporary account. No interactive device-owner or signed Mac walkthrough
was performed.

**Live verification.** The opt-in Release Notes mode of
`LangSmithLiveTests` passed in 147.520 seconds. It ran in a dedicated,
empty US workspace and used the coordinator-built 12-file package. No
other workspace was a deployment target. The in-memory secret store
received authorized keys through a private pipe after building.

- The control plane acknowledged one creation (201), one upload grant,
  one signed PUT and one publication (200). The coordinator waited for
  the acknowledged revision to serve and resolved the assistant for
  `release-notes`, corresponding to `/release-notes#agent`.
- Anonymous read, update and invocation returned 401. The authenticated
  second user received 404. Owner reassignment returned 403.
- We deliberately dropped the successful owner response in the test
  transport. The coordinator recorded **unconfirmed**. A fresh service
  instance returned the existing receipt for a duplicate submission.
  Reconciliation read the original thread and found one successful run
  with the expected revision witness and assistant. The test also counted
  exactly one successful owner invocation at the transport boundary.
- The saved turn had one `changelog` call for `1.0.0`, its matching tool
  result with the unique build marker and both changes, and the exact draft
  below. The user prompt specified the format without supplying either change.

```text
Release 1.0.0
- Fixed import retries
- Added CSV export
```

**Cleanup.** Product removal returned 204, then confirmed the deployment
absent by ID and inventory. The operator removed the three companion
tracing projects after checking the workspace, name, creation time and
IDs. An independent inventory returned zero deployments and zero trace
projects. The dedicated workspace remains available.

**Cost and limits.** We allowed for a few cents plus model and tracing
usage. [Small Serverless billing](https://docs.langchain.com/langsmith/billing)
and the [standard unit price](https://www.langchain.com/pricing) imply
roughly $0.006 per five-minute running sample. We did not measure the
invoice. This check covered service recreation using the original database
and secret store. It did not simulate a full Mac reboot or test arbitrary
hosted projects. New profiles need explicit access and tool assertions.
