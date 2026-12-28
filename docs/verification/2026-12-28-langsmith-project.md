## 2026-12-28: Three agents on one private LangSmith deployment

We deployed one reviewed v2 stage containing two reference agents and
a custom agent to an empty US workspace. The [operator guide](../langsmith-deployment.md)
describes the workflow and [D-390](../decisions/D-390-project-deployment-checks.md)
defines the evidence required for each graph.

| Route | Hosted graph ID | Result |
| --- | --- | --- |
| `/hello#agent` | `hello` | One greeting for Ada, with the expected tool call, saved marker and reply |
| `/ops/triage_today#agent` | `ops_striage_utoday` | Owner and peer discovered the same assistant, anonymous search failed, no invocation |
| `/release-notes#agent` | `release-notes` | One changelog lookup for 1.0.0, matching marker and both changes in order |

### Package and local checks

Node 24.20.0, the published B4 CLI, SDK and LangChain adapter 0.15.18,
LangGraph SDK 1.11.2 and the public npm v3 lock produced 18 files.
The project typechecked. The independent pack, coordinator build and
built CLI through a private socket fixture produced identical stages and
reports. The built CLI also inspected the coordinator output.
The stage SHA-256 was
`5ce3972a2ac6cf78192165f5a0d02de45ab0f32b908c08f0ecf4c0f228cf2c80`.

The ordinary Swift run passed 181 enabled tests in 18 suites.
The live trial, actual local project build and component renderer were
opt-in. We ran the first two separately and rendered the project
receipts with synthetic data. The socket fixture and coordinator
tests used test approval. We did not exercise a signed Mac owner prompt.

### Provider evidence and recovery

The opt-in `private-project-us-with-cleanup` mode of `LangSmithLiveTests`
passed in 178.024 seconds. The provider acknowledged one new server,
one signed upload and one publication. Both test users had to find
the same assistant for each reviewed graph. Three distinct assistant IDs
were required before either prompt. Anonymous search returned 401.

The two example threads denied anonymous read, update and invocation
with 401. The unrelated authenticated user received 404 and the owner's
attempted reassignment returned 403. The client deliberately lost the
second successful owner response. The receipt became **Unconfirmed**
with two completed graph checks.

A fresh service using the original account database and in-memory
secret store returned the same receipt on duplicate submission.
Reconciliation checked the original server, revision, graph mapping,
threads and saved tool results. It reached **Ready** with three distinct
assistants and exactly two successful owner invocations across the whole
trial. The triage route received no synthetic prompt. The restart used the same Mac and did not simulate a full reboot.

### Removal and cost

Removal returned 204 and the deployment lookup then returned 404.
The operator checked the workspace, names, IDs and creation times for
the three companion projects (staging, development and local) before
requesting their deletion. Two inventory checks found zero deployments
and zero tracing projects. The workspace remains available.

The [Small Serverless rate](https://docs.langchain.com/langsmith/billing)
and [unit pricing](https://www.langchain.com/pricing) implied $0.072
per running hour plus tracing and model use. We estimated a few cents
plus those additional costs. We did not measure the invoice.
