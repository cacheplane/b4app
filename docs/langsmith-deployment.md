# Package a B4 project and deploy on LangSmith

Use **Settings → B4 projects → LangSmith deployments…** or `agent-workspace deploy` on a signed-in Mac. You can switch between them on the same Mac and account.

**Deploy one project to one private US server.** Choose a supported standalone B4 project with one or more static agents. The Mac builds a local package for review. All its agents share the same runtime credentials and deployment lifecycle. You approve an upload separately. You can also keep the package locally.

**Before deploying**, check your [LangSmith billing terms](https://docs.langchain.com/langsmith/billing) and model budget. The review estimates US Small Serverless at $0.072 per running hour plus model and tracing costs. This estimate sets no spending limit. Keep the coordinator running and the Mac awake through verification and cleanup. Closing the window leaves the hosted server in place. [Remove it](#remove-the-server) when you finish.

## 1. Pack a trusted project

Use a standalone npm project with Node 24, one `package-lock.json`, installed dependencies, `b4.config.ts`, static agent routes under `src/app`, approved authentication and `ownedThreads()`. The project must have its own `@b4run/cli` with v2 LangSmith packaging. Version 0.15.18 was tested. A project that restricts its build targets must include LangSmith.

**Only approve code you trust.** Packing runs the project’s CLI and imports code on your Mac with your permissions. The coordinator gives the process a temporary home and a limited environment without deployment keys. The process can still read files accessible to your user. Keep credentials out of your source. Review the entire package before uploading.

**On the Mac**, choose **New deployment… → Project folder**. Select the project, a save location outside it and a new folder name. Confirm that you trust the project and dependencies, select **Pack project…** and approve the Mac prompt. The result lists the included files, routes and digests. Eligible projects can continue to review in the same sheet.

**In Terminal**, choose a new output folder outside your project. The parent folder must exist.

```sh
project="$HOME/Projects/my-agent"
package="$HOME/Desktop/my-agent-package"
agent-workspace deploy pack --project "$project" --output "$package" --trust-project
agent-workspace deploy inspect --stage "$package/stage" --report "$package/report.json"
```

Add `--json` for automation. Check `result.canPlan` before proceeding. Each entry in `result.graphs` maps a canonical B4 route to the exact hosted graph ID. A null `probe` means no prompt will be sent. Repacking needs a new folder. A missing CLI or rejected build leaves deployment credentials untouched. Check Node, install dependencies with `npm ci --ignore-scripts`, and check the project’s build targets and authentication. Run the trusted project’s own `b4 pack` locally to see its full diagnostics.

Already packed? Choose **Existing package** and select the unchanged `stage` folder and the separate `report.json`. **Inspect LangSmith package…** also supports earlier v1 inputs for local inspection.

### Prepare a project for private hosting

Keep the supported `src/auth.ts` and `src/thread-access.ts` from the example below unchanged. The Mac currently supports the generated two-user policy. Use the project’s own static routes, tools and source under `src/`. A route can use nested folders, the root or route groups. The generated graph IDs escape slashes and underscores. For example, `/ops/triage_today#agent` maps to `ops_striage_utoday`.

Use a single npm v3 lock with public npm registry dependencies, ESM and the B4 CLI, SDK, LangChain adapter and LangGraph SDK as direct runtime dependencies. Linked packages, executable files, secret files, installation scripts and custom authentication are outside this deployment profile. The package must contain the corresponding v2 graph wrappers and no extra staged files. A project that can only be exported needs a new package after these issues are resolved.

### Try three agents

In a trusted B4.run framework checkout, run these commands from the repository root with Node 24. They create two examples with fresh markers and a custom triage agent. For just Release Notes, omit the Hello and triage additions.

```sh
scratch=$(mktemp -d)
scratch=$(cd "$scratch" && pwd -P)
project="$scratch/project"
package="$scratch/package"
env -i PATH="$PATH" HOME="$scratch" node test/agent-releases/create-project.mjs "$project" release-notes
env -i PATH="$PATH" HOME="$scratch" node test/agent-releases/create-project.mjs "$scratch/hello" hello
cp -R "$scratch/hello/src/app/hello" "$project/src/app/"
mkdir -p "$project/src/app/ops/triage_today"
cat > "$project/src/app/ops/triage_today/index.ts" <<'TS'
import { agent } from "@b4run/sdk"

export default agent({
  model: "gpt-5.4-mini",
  systemPrompt: "Group the supplied release issues by urgency. List the blockers first, then the follow-ups. Use only facts provided by the user.",
})
TS
env -i PATH="$PATH" HOME="$scratch" npm install --prefix "$project" --ignore-scripts --no-audit --no-fund \
  --save-exact @b4run/cli@0.15.18 @b4run/sdk@0.15.18 @b4run/langchain@0.15.18
env -i PATH="$PATH" HOME="$scratch" npm --prefix "$project" run typecheck
agent-workspace deploy pack --project "$project" --output "$package" --trust-project
```

## 2. Configure this Mac

Use a dedicated US workspace where you can create and delete deployments.
Open **Settings → B4 projects → LangSmith deployments… → Connect workspace…**
or start the same workflow from Terminal on this Mac.

```sh
agent-workspace deploy connect
agent-workspace deploy workspaces
workspace='YOUR-WORKSPACE-UUID'
agent-workspace deploy verify --workspace "$workspace"
```

Enter the LangSmith key in the secure Mac prompt. Pick an active workspace
and enter your OpenAI key. Approve the exact account and workspace to save
the keys in Keychain. **Check access** checks membership and deployment reads.
It cannot confirm creation, deletion or model access. Connecting never deploys
or gives a server access to these keys. The private preview worker requires
an [independent grant](../Preview/README.md#authorize-one-worker).

Use **Replace keys…** or `deploy connect --workspace "$workspace"` to rotate.
Make fresh plans after a key change. The earlier `deploy configure --workspace
"$workspace"` path still accepts hidden terminal input without verifying
provider access. Keep secrets out of shell arguments, source and reports.
An approved deployment sends the model key and two generated test credentials
to LangSmith. The control key stays out of the agent.

Clean up billable deployments before disconnecting. **Disconnect…** or
`agent-workspace deploy disconnect --workspace "$workspace" --confirm`
removes local access after approval. It leaves remote resources, charges and
provider keys in place.

## 3. Review and deploy

**On the Mac**, choose **Settings → B4 projects → LangSmith deployments… → New deployment…**. Continue from **Pack project…** or use **Existing package** to pick the stage folder and JSON report. Enter the workspace UUID and a name prefix such as `release-notes`, then choose **Review package**. Use **Deploy…** only after checking the review.

**In Terminal**, use the same two paths from step 1.

```sh
agent-workspace deploy plan --workspace "$workspace" --name release-notes \
  --stage "$package/stage" --report "$package/report.json"
```

Planning stays local. Check the workspace, unique name, included files, bindings, estimate, stage SHA-256 and every route’s intended check. Only approve a project if you trust all its code and dependencies with the model key. Record the **review** UUID. If the plan says keys are missing, configure them and create a new plan. To approve from Terminal, use the exact submit command printed on the plan, or fill in both values below.

```sh
review='REVIEW-UUID'
digest='FULL-LOWERCASE-STAGE-SHA256'
agent-workspace deploy submit "$review" --confirm-stage "$digest"
agent-workspace deploy status "$review"
```

Both paths prompt for Mac owner authentication. The coordinator checks the package again, creates a private server, uploads the reviewed files and waits for the submitted revision. Submission starts work in the background. Open the receipt or repeat `status` to track progress.

**Ready** means the reviewed revision is serving, all assistants were found and the planned checks passed. For custom agents the coordinator checks that both authenticated users discover the same assistant and anonymous search fails. It sends no prompt to those agents. This checks access to discovery. It does not test a custom tool, a model reply or thread permissions for those routes.

**Verified** requires an authenticated run on every route. Only the two matching examples have these automatic tests. The coordinator verifies the tool call, build marker, saved result and reply. Anonymous and unrelated users must be unable to read, change or run on the owner's thread. Changing example code can make it eligible for discovery only or invalidate the marker check.

- **Hello** calls `greet` for Ada and replies “Hello, Ada!”.
- **Release Notes** calls `changelog` once for version 1.0.0. The draft must contain the heading “Release 1.0.0” and the two changes “Fixed import retries” and “Added CSV export” in that order.

The three-agent example finishes **Ready** with three different assistant IDs. Hello and Release Notes have saved runs. Triage has a discovery check. A project containing only the two exact examples can finish **Verified**. Review `result.graphs` in status JSON for the route, hosted ID, planned probe and last successful assistant ID. Partial results can survive an interruption. Use the overall phase for the current verdict.

## Recover an interrupted attempt

Open **LangSmith deployments…** and select the existing receipt. **Refresh** reads the latest local status. **Reconcile** checks LangSmith for that attempt. The corresponding CLI commands use the original review ID, distinct from LangSmith’s deployment, revision and assistant IDs.

```sh
agent-workspace deploy list
agent-workspace deploy status "$review"
agent-workspace deploy reconcile "$review"
agent-workspace deploy status "$review" --json
```

| Receipt | What to do |
| --- | --- |
| Pending approval | Approve this plan if it still matches. Make a new plan if the package or keys changed. |
| Submitting, Uploading, Deploying or Verifying | While work continues, wait and refresh. After a coordinator interruption, reconcile this review. |
| Unconfirmed | Reconcile before starting another deployment. A missing receipt or changed revision can require manual review. Use **Open in LangSmith** and match workspace, name and available IDs. A name alone cannot authorize deletion. |
| Failed | Read the reason and check for an allocated server. Remove it before trying a new plan. |
| Ready | Check the graph list for agents with discovery-only results. Remove the test server when finished. |
| Verified | Review the receipt, then remove the test server. |
| Removing | Refresh to confirm deletion. If interrupted, reconcile to check whether the server is gone. |

Reconciliation never creates another server, uploads again or retries a deletion. It can finish verification on the original revision. Once verification has started, recovery checks for saved evidence without repeating the model run. Incomplete evidence can leave the receipt unconfirmed.

## Remove the server

Removing a project takes every agent on its server offline. On the receipt, choose **Remove…**, check the exact deployment, then confirm. In Terminal, use the same review ID.

```sh
agent-workspace deploy cleanup "$review" --confirm
agent-workspace deploy status "$review"
```

Approve the separate Mac owner prompt. Cleanup requests deletion of the identified server and its linked tracing project. Wait for **Removed** to confirm the server is gone. If the provider identity changed or an ID is missing, investigate in LangSmith before deleting anything manually.

Clean up before permanently deleting your B4 account. Account deletion removes local access to the receipts and credentials. It leaves hosted resources running.

Check for separate tracing projects in that workspace and remove only those you can attribute to this test. The Mac keeps the local receipt and configured workspace keys. Revoke dedicated test keys at their providers if you no longer need them. After cleanup, discard your temporary package folder and report.
