## 2026-12-27: Private Hello submission, verification, recovery and removal

**Result.** One product coordinator deployment passed in a dedicated empty
US workspace. We exercised the service under the Mac and CLI, with a
temporary account database, in-memory secret store and test approval bound
to the workspace, name prefix and stage digest. The signed app, interactive
Keychain prompts and device-owner dialog still need manual acceptance.
No Hub, phone or local project server was involved.

**Review.** Node 24.20.0 prepared a clean synthetic Hello project using
the [v2 packer](https://github.com/cacheplane/b4run/pull/1239),
B4 CLI, SDK and LangChain adapter 0.15.16 and LangGraph SDK 1.11.2.
The credential-free install and typecheck passed. The built Mac CLI
independently inspected all 12 files and reported `/hello#agent` and
`unverified`. The stage SHA-256 was
`a7b7f91f2173ab2ec2047975cfbab088302bca29f78d5642dfbd1382906a4334`.

**Live evidence.** The opt-in `LangSmithLiveTests` case passed in 169
seconds. Its conditional environment switch stays off in ordinary tests
and CI. The operator supplied the reviewed stage and report, workspace
and expected digest, and passed the authorized keys only via an owner-only
FIFO. Neither value entered build environments, command arguments or
deployment receipts.

- One private Small Serverless creation returned 201. One upload grant,
  storage PUT and revision PATCH returned 200. A server marked READY
  still had no active revision during rollout. We waited for the exact
  revision returned by publication, then checked it again after the run.
- The owner and an authenticated peer resolved the same Hello assistant.
  Unauthenticated read, update and run returned 401. The peer received
  404 on all three. Owner reassignment returned 403. The single successful
  run called `greet` with Ada. The response and saved state contained
  the matching tool call ID, fresh build marker and “Hello, Ada!”.
- A fresh service instance reused the local database and secret store.
  Submitting the same review returned its existing receipt. Explicit
  reconciliation verified the same revision, assistant and one saved run.
  No second model invocation, creation or upload occurred.
- Product cleanup returned 204 and confirmed the server absent by ID and
  inventory. The operator removed three separately confirmed companion
  trace projects. An independent workspace read showed zero deployments
  and zero trace projects. The dedicated workspace remains available.

**Cost.** At the [Small Serverless rate](https://docs.langchain.com/langsmith/billing)
and [standard unit price](https://www.langchain.com/pricing), one five-minute
running sample is about $0.006. The preflight estimate allowed a few cents
plus model and tracing charges. The provider invoice was not measured.

**Local coverage.** Strict Swift formatting and the deployment, protocol,
mirror, PostgreSQL migration and archive regression suites passed. We
rendered synthetic review, unconfirmed and verified receipts on macOS.
Run `./Scripts/test-swift.sh --filter 'Deployment|LangSmithCloud'` for the
offline path. The [guide](../langsmith-deployment.md) describes how to
review a trusted package and identify the resources to remove.

**Open work.** The effective hosted Node version, signed Mac walkthrough,
VoiceOver, Release Notes, repeated deployments and cross-device status
are separate checks. A missing creation or publication receipt can
require manual investigation. The pilot never adopts a name match or
deletes unrelated projects.
