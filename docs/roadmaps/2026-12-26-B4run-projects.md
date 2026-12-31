# Deploy B4.run projects to LangSmith from the Mac

**Owner priority · 26 December 2026.** This addendum advances the B4 deployment
recipe in [§15 of the original roadmap](Personal_Agent_Workspace_Technical_Spec_and_Roadmap.md#15-follow-on-roadmap-after-v0).
The [milestone checklist](../milestones.md#spec-section-15-follow-on-increments)
records the recipe as open. The existing iOS companion uses the Mac relay.
Keep those decisions and acceptance results intact.

[Technical strategy](../superpowers/specs/2026-12-26-cloud-agents-design.md) ·
[Agent work orders](../superpowers/plans/2026-12-26-cloud-agents.md) ·
Framework counterpart in `b4run/docs/next-iterations-roadmap.md`

A developer chooses a trusted folder in B4 Projects, selects their LangSmith
workspace, reviews files, privileges and cost, then confirms one private
deployment. They see the exact verified revision and can open it in LangSmith.
The CLI shows the same result. A broken edit gives them a file, reason and
remedy before upload. A lost response prompts a status check instead of
another submission.

| Gate | User outcome | Evidence to collect |
| --- | --- | --- |
| G0 | Know whether the starter works on LangSmith. | Clean package, exact serving revision, real authorized response, denied unrelated user, cost and cleanup. |
| G1 | Deploy Release Notes from the Mac app or CLI. | One account-scoped receipt after a coordinator restart. A read-only tool produces draft text. No Hub changes or paired phone required. |
| G2 | Check deployment status on iPhone or iPad. | Read-only, timestamped Hub summary. Offline views show their age. Older clients and Mac relay behavior remain intact. |
| G3 | Opt into cloud snapshots and restore. | One writer, handoff, crash recovery and verified sibling restore without uploading secrets or overwriting edits. |
| G4 | Opt into automatic private previews. | A burst creates bounded work with test-only privileges. A failed preview leaves the published deployment alone. |
| G5 | Trust repeat deployments. | Verify update and recovery limits, deletion, cost controls, signed builds and unaided repeat use. |

## 31 December 2026 · Existing projects and the Mac library

[Decision D-427](../decisions/D-427-project-library.md) ·
[Mac and CLI](../../Preview/PROJECTS.md) ·
[Offline verification](../verification/2026-12-31-project-library.md)

Prioritize the first backup of an existing project. Discovery stays local.
Keep one hosted beta, one production environment and the existing read-only
phone boundary. Live tests start only after a specific budget is agreed.

| P0 | Implemented for offline qualification | Next evidence |
| --- | --- | --- |
| General projects | Inspect a standalone npm project without executing it. Discover routes, tool files and locked dependencies. Verify the operator's pack report before previewing a saved tree. | Try independent projects under the supported profile. Record incompatibilities before adding package managers or other route forms. |
| Mac | Discover folders in B4 Projects, review a folder in place, reveal in Finder and check menu-bar status. Recover a new copy or resume backup after turning previews off. | Observe a clean installation and unaided edit, offline restart and recovery. Keep the second physical Mac deferred. |
| Deployments | Review permitted files, expiry and spend per project. Supervise separate workers, recover interrupted replies, replace or roll back within the original allowance. | After approval, confirm the serving revision, charges, retirement and trace cleanup for each project. Keep promotion separate. |
| Hub | Limit retained source and project count, expose owner usage and cleanup, block suspended accounts, fence stale writers and preserve receipts through revocation. | Verify recovery, retention and deletion with independent backups before wider access. |

The next live decision covers the existing beta only. Review the
[cost estimate and activation gates](../../Preview/hosted/INTEGRATION.md)
before provisioning or storing credentials. Defer always-on agent runners
and new execution providers.

## 30 December 2026 · One shared beta

[Decision D-422](../decisions/D-422-existing-beta.md) ·
[Integration and costs](../../Preview/hosted/INTEGRATION.md) ·
[Verification](../verification/2026-12-30-existing-beta.md)

Use `hub.test.b4.run` for the only beta. Keep production unchanged. Work
on the four P0 tracks in parallel. The shared service and recovery checks
come first at activation. Obtain separate approval for paid resources and
credential handling. Use two synthetic registrations on one Mac for now.

| P0 | Prepared | Next evidence |
| --- | --- | --- |
| Services | Reuse the test listener, accounts, network and database. Render disabled project storage, API and worker resources. Check beta health, backups and cleanup deadlines. | Validate the images, retention and independent recovery before opening a window. Exercise removal of just the new routes. |
| Mac | Invite, save the reviewed starter, review costs, approve the saved project and use a phone code. Keep backup and deployment choices separate. | Observe a signed clean install and unaided recovery. Defer a second physical Mac. |
| Deployment | Bind one offer to the invited writer and first saved tree. Recheck consent on edits, bound spending, rotate a temporary worker key and reconcile interrupted submissions. | After approval only, verify one initial private deployment and one replacement, then close, drain and verify empty inventory. |
| iOS | Read only the selected project's status. Enter a short-lived code by camera or hand. Hide data when inactive and recheck on return. Four simulator checks passed. | Check camera, lock, offline expiry, revocation, VoiceOver and iPad on hardware. |

## 29 December 2026 · Self-service private beta

[Decision D-416](../decisions/D-416-self-service-beta.md) ·
[Operator guide](../../Preview/hosted/BETA.md) ·
[Verification](../verification/2026-12-29-self-service-beta.md)

An invited tester should be able to open the Mac build, redeem a single-use
code, save a folder, opt into previews and observe the revision without a
terminal. The operator controls the project grant, eligible workspace,
cost and availability window. Each rehearsal uses one synthetic owner.

| Parallel P0 workstream | This increment | Release gate |
| --- | --- | --- |
| Mac | Build a separate Developer ID app and CLI with a pinned HTTPS service. Check enrollment and recovery from a second registration. | Observe an unassisted tester install a quarantined download, enroll two physical Macs, hand off writing and recover edits. |
| Services | Separate the web and worker hosts. Move the ledger to private PostgreSQL. Restore a pinned database and source backup without either app identity. | Agree retention and deletion policy, schedule recovery drills, alert an operator on missed backups and test regional loss. |
| Deployment | Supervise one authorized project. Bound the preview lifetime and spend. Reconcile receipts and confirm an empty dedicated workspace before deleting the stack. | Automate grant issuance after informed consent, exercise credential rotation under interruption and alert on overdue cleanup. |
| iOS | Let an invited Mac share a short-lived status code. Verify generation, freshness, failure states, rotation and session revocation. | Observe physical camera, lock, offline and VoiceOver behavior and measure unaided completion. |

Record tester friction, time to first saved revision and time to preview.
Keep always-on AWS agent runners and Mac-asleep execution deferred.

## 29 December 2026 · Isolated hosted private beta

[Decision D-408](../decisions/D-408-isolated-hosted-beta.md) ·
[Operator guide](../../Preview/hosted/README.md) ·
[Verification](../verification/2026-12-29-hosted-beta.md)

| Parallel P0 workstream | Acceptance for this drill | Still required before inviting external testers |
| --- | --- | --- |
| Services | One test-only AWS stack with a private versioned source bucket, separate vault, migrated Hub and project tables, isolated builder, health alarm and scheduled host termination. | Separate service identities, durable Postgres, independent backups, operational alerts and a reviewed cost ceiling. |
| Mac | A separate app identity, loopback tunnel and explicit enrollment. Exercise watcher, restore, stale-writer rejection and transfer using two Mac identities. | Notarized distribution, real account prompts and an unaided handoff on two physical Macs. |
| Private previews | Consume a committed edit, recover an interrupted status check, skip a superseded edit, replace, roll back, refuse another attempt, pause and remove. | Durable worker supervision, per-project control credentials and billing reconciliation. Keep the worker off until explicitly authorized. |
| Recovery | Delete and recover the synthetic source using the vault, retry interruption, refuse early expiry and verify complete erasure. | Restore after instance and database loss in an independent failure domain, rehearse natural expiry and measure recovery time. |

Build and review all four paths independently. At integration, first prove isolation
and readiness. Next back up and edit on the Mac, then reconcile and remove the
previews. Only then transfer the writer and exercise disaster recovery. Keep
the ledger until the provider is empty. The phone, AWS runners and deployments
while the Mac sleeps remain deferred.

## 28 December 2026 · Local private beta

[Decision D-400](../decisions/D-400-private-beta-projects.md) ·
[Verification](../verification/2026-12-28-private-beta-projects.md)

| P0 workstream | Local implementation | Remaining hosted or device gate |
| --- | --- | --- |
| Connect | [Choose a workspace](../langsmith-deployment.md#2-configure-this-mac) in a secure Mac prompt, check read access, replace or forget keys. The CLI uses the same coordinator. | Check a signed build with a real dedicated account and no operator assistance. |
| Transfer | [Move writing to a second Mac](../../Preview/README.md#move-a-project-to-another-mac) after a confirmed pause or revocation. Check the exact tree and resume separately. | Exercise real device loss, sign-out, access revocation and offline edits on two physical Macs. |
| Preview | [Roll back](../../Preview/README.md#roll-back-a-private-preview) a private preview using a verified source, request ID, reserved cost estimate and retirement deadline. | Validate prices and alerts against billing. Verify provider rollback and explicit promotion independently of source sync. |
| Services | [Checkpoint and recover](../../Preview/RECOVERY.md) project records and source objects using separate versioned buckets. Fence restored writers and verify retained deployment records. | Isolate roles, vault and worker on separate infrastructure. Drill disaster recovery, retention and account deletion before hosted rollout. |

No recurring worker permission follows from a Mac connection. The product keeps
the last local source copy, server backup and serving preview separate.
The single writer must be awake to notice edits. iOS status remains G2.
Independent runners and deployment while the Mac sleeps stay deferred.

## 28 December 2026 · Private beta work

The [local recovery workflow](../../Preview/README.md#recover-a-saved-project)
advances the source restore portion of G3 alongside G4. Keep the next four
workstreams independent until a hosted rehearsal.

| Workstream | Local capability | Before a hosted beta |
| --- | --- | --- |
| Services | Separate upload and restore credentials. The Mac requests a committed revision. Storage verifies the contents. | Provision a private versioned bucket, migration, worker isolation, access monitoring and a tested retention policy after separate rollout approval. |
| Mac | Browse account backups from a second Mac, inspect revision history with preview results and save a verified copy to a new folder. | Exercise signed approval prompts, improve project identification and test onboarding without operator help. |
| Recovery | One writer per project. Restore never grants permission to upload, execute or deploy. | Test disaster recovery across database and object versions, then add deliberate writer handoff, conflict handling and cleanup. |
| Previews | Count submission attempts and outstanding servers. Rotate a mounted control credential between worker passes. | Connect LangSmith through a self-service workflow. Enforce spending limits, test provider rollback and keep publishing behind explicit approval. |

A successful restore proves the source tree can be recovered. It leaves the
current preview in place. A Mac must still be awake to detect new edits.
Phone visibility remains G2. Independent runners and while-asleep behavior
remain future design work.

## 28 December 2026 · Project sync and private previews

The [three-agent trial](../verification/2026-12-28-langsmith-project.md) shipped
manual deployment from the Mac. Advance G3 and the private preview portion
of G4 in parallel. Keep the existing manual workflow available. A developer
can enroll one trusted folder, edit a prompt and see a new private preview
without pushing a branch. B4 coordinates the deployment. LangSmith runs the
agents. The project is the unit of revision, even when it contains many agents.

| Priority | Parallel work | Acceptance |
| --- | --- | --- |
| P0 Mac | Watch approved source, record pending changes and retry. | An editor save uploads a stable revision. Offline edits survive restart. Neither secrets nor agent workspace output belong in the project tree. |
| P0 Hub | Authenticate one writer, transfer missing objects to private storage and commit the inventory with a durable preview job. | A retry returns the same revision. A partial upload, stale base or revoked writer cannot advance it. Backup alone queues nothing. |
| P0 Build | Recreate a revision in an isolated build with pinned dependencies. | The build sees no deployment keys or network. A change outside the approved inputs pauses automatic deployment. |
| P0 Deploy | Check the sealed package, submit a fresh private preview and verify the serving revision and assistants. | Coalesce pending saves. Preserve the previous preview on failure. Reconcile ambiguous submissions and remove only proven preview resources. |

The first pilot uses disposable services with an optional Hub companion and
its own database schema. Rollout to a hosted environment needs separate
approval and migration, restore, retention, secret rotation and cost drills.
G2 phone summaries, multi-writer conflict handling, custom behavior checks
and automatic production updates remain outside the local pilot.
A preview requires Mac opt-in and a scoped, expiring operator grant.
Publication still requires owner confirmation.

**First local prototype.** [Inspect a package](../verification/2026-12-26-langsmith-package-review.md)
in Settings → B4 Projects or with the CLI. It compares staged files to the framework report without
running project code. A successful comparison leaves G0 open.

**Lower priority, future design only.** Revisit independent conversations
while the Mac sleeps and B4-operated agent runners on AWS separately.
Neither is required for LangSmith deployment. A LangSmith compatibility
problem remains a visible blocker for that project. No alternate hosting
or automatic rerouting. Browser sessions, teams and auto-Live are deferred.
