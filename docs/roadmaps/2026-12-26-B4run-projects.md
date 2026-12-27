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

**First local prototype.** [Inspect a package](../verification/2026-12-26-langsmith-package-review.md)
in Settings → B4 Projects or with the CLI. It compares staged files to the framework report without
running project code. A successful comparison leaves G0 open.

**Lower priority, future design only.** Revisit independent conversations
while the Mac sleeps and B4-operated agent runners on AWS separately.
Neither is required for LangSmith deployment. A LangSmith compatibility
problem remains a visible blocker for that project. No alternate hosting
or automatic rerouting. Browser sessions, teams and auto-Live are deferred.
