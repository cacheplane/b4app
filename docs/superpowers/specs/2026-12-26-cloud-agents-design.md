# Deploying to LangSmith from B4.run for Mac

**Technical strategy · 26 December 2026** · [Roadmap addendum](../../roadmaps/2026-12-26-B4run-projects.md) · [Work orders](../plans/2026-12-26-cloud-agents.md)

**Start with one private LangSmith deployment from a trusted Mac project.**
The user should know which files left their Mac, where the agent is running,
which revision answered and how to recover from a failed attempt. Keep the
entire first workflow inside the existing Mac app, its CLI and LangSmith.

## Private beta boundaries

A Mac manages workspace access and approved source. The authenticated Hub
serializes writer transitions. The worker independently checks source,
deployment scope, the estimated cost reservation and the serving revision.
The recovery operator can restore a missing project without enabling a writer
or deployment. [D-400](../../decisions/D-400-private-beta-projects.md) defines
these boundaries. The rollout target remains a disposable local stack until
hosted migration and credential management are authorized separately.

## Baseline and decisions to make

Reviewed the local app at `9f6b0a45` and the later main snapshot `f8c07ce2`.
Target the latter. B4.run at `3dfad5d0c` declares CLI 0.15.17. The
[app integration fixture](../../verification/2026-12-25-agent-protocol-01516.md)
exercises published 0.15.16 with a scripted model. Test both sides of any
upgrade. Record behavior against a matched client, server, lock and deployment.
Preserve the separate physical device, signed release and authenticated remote
checks in the [existing milestones](../../milestones.md).

The framework's package and acceptance contract lives in
`b4run/docs/superpowers/specs/2026-12-26-agent-releases-design.md`.
[Original §15](../../roadmaps/Personal_Agent_Workspace_Technical_Spec_and_Roadmap.md#15-follow-on-roadmap-after-v0)
calls for a verified target-specific recipe and GUI/CLI parity. Keep Swift,
the existing coordinator and Mac execution ownership. Preserve
[D-055](../../decisions/D-055-relayed-commands-are-never-stored-carry-a.md)
and [D-349](../../decisions/D-349-iphone-production-agent-protocol.md).
Keep the existing app sign-in. No new Hub process, account model, phone
execution mode or hosted build fleet is required to ship G1.

## Deployment flow

```mermaid
sequenceDiagram
  participant U as Mac app or CLI
  participant C as Account coordinator
  participant P as Project packager
  participant L as LangSmith
  U->>C: Plan for trusted project and profile
  C->>P: Build in a clean copy without deployment credentials
  P-->>C: Staged files, digests, capabilities and refusals
  C-->>U: Review destination, privileges, files and cost
  U->>C: Confirm the reviewed plan
  C->>C: Verify inputs and persist intent
  C-->>U: Accepted operation ID
  C->>L: Submit this private stage once
  L-->>C: Provider receipt
  C->>L: Resolve revision, assistant and authenticated smoke
  C->>C: Persist result and observed time
  U->>C: Look up status by operation ID
  C-->>U: Verified destination or next recovery action
```

### Project and destination

Start from B4 Projects. Show existing trusted registrations and allow a new
folder to be selected. A proposed `~/b4run` root is optional. Read package
and config names only until trust is explicit. The existing
`B4ProjectInspector.projectRoutes` executes project-installed code.
Keep local start/stop in `LocalServerService`. Deployment has a separate
account-scoped service and can proceed with the local server stopped.

Choose one private workspace, region and new deployment name. Show
the provider account, endpoint scope, selected public routes, binding names,
expected costs and limitations. Require owner authorization before transfer.
For the first pilot accept one standalone project, one npm lock and supported
routes. Reject custom policies that the target cannot preserve, unsupported
permissions or memory, outside dependencies, Mac-only tools and missing
bindings. Present a concrete file and remedy. Never weaken the project.

A deployment profile stores the project UUID, destination and credential
reference. Do not treat a folder name or a Mac server ID as a provider ID.
A rename preserves a verified project association. A copy requires a new
association. Recheck the current account instance and permissions before every
submission and status lookup. Account changes must not expose prior receipts.

### Packing and credentials

1. Capture the approved source once. Apply the framework's reviewed include
   set and hard exclusions. Refuse unsafe paths, links, secrets and unstable
   captures. Verify the canonical tree digest. Build from a disposable copy,
   never from a directory that the editor can change during submission.
2. Invoke the qualified project CLI for validation and packaging under
   explicit local trust. Use an environment without deployment credentials.
   Project code and package scripts are executable. The pilot accepts trusted
   local projects only. It offers no isolation for hostile code on the Mac.
3. Independently enumerate the stage. Match its paths, modes, lengths and
   hashes to the report and the actual upload. Refuse unexpected files,
   missing imports, inherited upload config, symlinks or dotenv data.
   Bind owner confirmation to account, destination, source, stage, recipe,
   capability report, binding versions and cost limit. Changes invalidate it.
4. Use a pinned trusted LangSmith client outside the project. Keep control
   credentials in Keychain via `SecretStore`, scoped to approved endpoints.
   Never pass them in arguments, project environments, logs, UI state, sync
   rows or CLI JSON. Separate model/runtime bindings from deployment access.
   Stop if submission requires executing project code with deployment secrets.

### Durable commands and observations

The following commands are proposed for `agent-workspace`. Both clients
use the same typed coordinator methods. A caller can request a reviewed
operation. A background process with socket access cannot silently confirm it.

| Proposed action | Durable input | User-visible outcome |
| --- | --- | --- |
| `deploy plan` | Project, profile, immutable inventory and report | Review ID, destination, files, capabilities, cost and blockers. No transfer. |
| `deploy submit` | Review ID, operation UUID and fresh owner confirmation | Immediate acceptance receipt or a refusal. No blocking wait for the remote build. |
| `deploy status` | Account and operation ID | Last verified release and latest attempt separately, timestamps and sanitized next step. |
| `deploy reconcile` | Existing attempt and expected destination | Read provider inventory and verification evidence without creating another deployment. |

Use the local PostgreSQL database. Store the reviewed plan, unique
`(account, operationId)`, action and payload digest, destination, prior
inventory, attempt state and timestamps. Add the correlated deployment,
provider revision, assistant mapping, build marker and smoke verdict as they
become available. Reject a changed payload under an existing ID. Serialize
submissions per destination. Resolve a matching receipt before new work.
Keep a source reference and any pending private stage outside the watched
root. An archive restore must never submit a pending action.

| Observation | State and next action |
| --- | --- |
| Validation or confirmation failed | Refused. Nothing has been sent. |
| Intent recorded and dispatch may have started | Submitting. A lost reply triggers lookup of that attempt. |
| Exact deployment and revision correlated | Deploying. Observe with bounded backoff and a deadline. |
| Active revision matches | Verifying. Resolve the actual assistant, invoke and check marker and policy evidence. |
| All required observations pass | Verified at the recorded time. Offer a validated LangSmith console link. |
| Definitive provider rejection or failed smoke | Failed. Display the phase, sanitized reason, any allocated resources and cleanup action. |
| Ambiguous receipt, drift, access loss or expired observation deadline | Unconfirmed. Stop automatic mutation and require reconciliation. Never guess from the latest revision. |

A coordinator restart, Mac wake or canceled local observer resumes **lookup**.
It never resubmits a possibly accepted request. A canceled local observation
leaves the remote resource intact. Record any ongoing charges until provider
cleanup is confirmed. A project can keep its last verified receipt while
current provider health remains unknown.

## What counts as successful deployment

G0 qualifies the private starter against a real authorized LangSmith workspace.
Capture actual Node version, effective dependencies, matched assistant for
`/hello#agent`, serving marker, expected tool activity, model reply and
denial for anonymous and unrelated principals. Verify the supported API
paths directly. Check that the scoped identity cannot read another user's
test thread. Record cost and remove only disposable resources created for
the trial. Refuse an unsupported profile with a precise cause.

G1 deploys **Release Notes** with a prepared changelog and a read-only
tool. Resolve its reviewed `/release-notes#agent` key independently of the starter. The Mac verifies the deployed revision and renders the draft as smoke
evidence. The full negative access matrix belongs to target qualification.
Each real deployment still needs private access checks and an authenticated
smoke before a verified badge. Do not pretend a provider graph is a B4
Agent Protocol server. Keep `ProtocolConversation` and `ProtocolChat`
capability checks intact. Opening LangSmith is distinct from attaching a
compatible conversation endpoint.

## Later product increments

- **G2, visibility.** After explicit account linking, synchronize only an
  allowlisted summary through an additive Hub capability. Identify the owner,
  project, opaque deployment reference, revision label, status, source revision,
  observation sequence and timestamp. Never include source, absolute paths,
  provider URLs, tools, prompts, keys or mutations. Reject stale updates.
  Use an isolated read model and cursor. A phone shows freshness and can
  refresh the summary. Existing chat controls still use the paired Mac.
  Hide unsupported views on older clients. On revocation stop updates and
  clear private caches according to account policy.
- **G3, source recovery.** Enroll backup separately from deploying. Scope
  the project and writer epoch to account and device. Lease missing objects,
  verify exact versions and checksums, then compare parent and epoch and
  commit a complete revision and receipt atomically. Watch before scanning,
  rescan on gaps and wake, and pause on a missing or empty root. Handoff
  fences the former writer. Restore into a sibling folder, verify bytes and
  modes, and require fresh local trust. Preserve the existing Hub's hosting
  and self-hosting boundaries.
- **G4, preview.** The owner may authorize recurring previews separately
  from publication. Store consent outside the tree, scoped to this account,
  project, workspace, include rules, test bindings, expiry and spend cap.
  Pause on scope change, revocation or uncertainty. Coalesce saves into one
  active build and one latest pending tree. Create a fresh private preview
  only when capacity permits. Verify it before switching the preview link.
  Retire only confirmed, unheld preview resources owned by this profile.
  Track failed cleanup and charges. Keep Saved, Preview and Published
  independent. Each publication still requires fresh owner confirmation.
- **G5, repeat deployment.** Start with new destinations and cost disclosure.
  Before allowing updates, verify exact revision selection, binding rotation,
  failure, retention and provider recovery behavior. A prior receipt does
  not prove a deployment still serves or an existing thread uses old code.
  Distinguish source restore, provider rollback, revocation and deletion.
  Test signed Mac builds, CLI parity, accessible iOS status and cleanup.

## 28 December 2026 · P0 server design

The opt-in path extends G3 and G4. The coordinator polls a registered
root and hashes a stable input set. A trusted Mac sends a manifest to the
Hub project API and supplies only missing content on commit. The companion
authenticates against the Hub database. It delegates blob writes to a
loopback service, leaving AWS and provider credentials off the Hub. Start
with a bounded payload instead of direct object signing on the Mac.

The server compares the parent generation under lock. A single PostgreSQL
transaction records the immutable revision, advances the project, stores
the retry receipt and replaces any queued preview. Only this commit can
schedule work. A separate operator authorizes a project, a reviewed set
of editable files, an image, a private workspace, a deadline and a limit
on deployments. The server checks both that grant and current device
authority before submission. Build code runs offline outside the trusted
process. Recheck the exact bytes against the approved inventory before
transferring a package. Credentials never enter the build.

There are three independent outcomes. A stored source revision can exist
without a preview. Discovery and private access checks can establish preview
readiness without an invocation. Neither grants permission to publish.
A failed preview leaves the last ready target intact. The provider receipt
is the recovery record. A lost response cannot authorize a fresh submission.

See the [pilot runbook](../../../Preview/README.md) for process boundaries,
local verification, limitations and removal.

### Recovery and deployment limits

For the G3 recovery path, the Mac can lose its entire local journal.
Discover committed projects by the owner of a new, authenticated Mac
registration. Use UUID cursors for the backup list and generation cursors
for history. A restore pins a generation and the full source digest.
The companion returns the checked inventory and bounded contents only
after another session check. The coordinator privately stages the validated
tree, verifies access again and publishes it to a new folder after owner
approval. Writer authority and stored secrets stay with the original setup.

For G4, count unresolved create intents across grants for the same project.
Allow one serving preview and one candidate by default. Stop new work at
capacity while permitting receipt recovery and cleanup. The operator can
inspect the ledger without credentials and rotate a mounted control key.
Recheck approval after writing intent, before dispatching a provider change.
See [D-398](../../decisions/D-398-project-recovery.md) for scope and limits.

## Future design only

Independent conversations while the Mac is asleep and B4-hosted runners on
AWS are separate low-priority questions. Neither is a fallback for a failed
LangSmith qualification. Defer Threadplane sessions, team controls and
automatic Live updates. Keep the current [deployment architecture](../../deployment-architecture.md)
in force.
