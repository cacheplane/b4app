# Deploy and recover Hello on LangSmith

Use a Mac to try **one private Hello agent in a US LangSmith workspace**. Every deployment gets a new name and its own local review ID. Start in Terminal and finish in Settings, or switch between them on the same Mac and account. Keep the coordinator running and the Mac awake through verification and cleanup.

The pilot supports the synthetic v2 Hello example. General projects, updates to existing servers, iPhone controls and deployment recovery through the hub are outside this pilot.

**Before you approve**, check your [LangSmith billing terms](https://docs.langchain.com/langsmith/billing) and model budget. The review estimates US Small Serverless at $0.072 per running hour, about $0.006 for five running minutes, plus model and tracing costs. This estimate sets no spending limit. Closing the window leaves the hosted server in place. [Remove it](#remove-the-server) when you finish.

## 1. Prepare the package

If you already have a trusted v2 Hello folder and its original JSON report, skip to step 2. Otherwise, in a trusted **B4.run framework checkout** with Node 24 and pnpm dependencies installed, run the following from the repository root. The example needs access to the public npm registry or a populated cache. Use a shell without provider credentials. Packing executes project code.

```sh
pnpm build
scratch=$(mktemp -d)
scratch=$(cd "$scratch" && pwd -P)
env -i PATH="$PATH" HOME="$scratch" node test/agent-releases/create-project.mjs "$scratch/project" hello
env -i PATH="$PATH" HOME="$scratch" npm ci --prefix "$scratch/project" --ignore-scripts --no-audit --no-fund
env -i PATH="$PATH" HOME="$scratch" npm --prefix "$scratch/project" run typecheck
env -i PATH="$PATH" HOME="$scratch" node packages/cli/dist/index.js pack \
  --target langsmith --cwd "$scratch/project" --output "$scratch/stage" --json > "$scratch/report.json"
printf 'Folder  %s\nReport  %s\n' "$scratch/stage" "$scratch/report.json"
```

The last Node command runs the built `b4 pack` CLI. Keep the original 12 files in `stage` unchanged and leave `report.json` outside it. Review the source, generated code, authentication rules and dependencies. The v2 report checks for changes to the package. Anyone who can change both files and report can produce matching hashes.

For an offline comparison, use **Settings → B4 projects → Inspect LangSmith package…** or run the command below. This step leaves hosted execution unverified.

```sh
agent-workspace deploy inspect --stage "$scratch/stage" --report "$scratch/report.json"
```

## 2. Configure this Mac

Choose a dedicated US workspace where you can create **and delete** deployments. Replace the placeholder with its workspace UUID and run this once for your active Mac account.

```sh
workspace='YOUR-WORKSPACE-UUID'
agent-workspace deploy configure --workspace "$workspace"
```

Enter the LangSmith API key at the first hidden prompt, then the OpenAI key at the second. Keep both out of shell arguments, the project and the report. The Mac coordinator stores the keys in its local secret store. When you approve a deployment, LangSmith receives the model key as a runtime secret along with two generated test credentials. The management key stays out of the agent. Changing keys requires a fresh plan for any pending deployment.

## 3. Review and deploy

**On the Mac**, choose **Settings → B4 projects → LangSmith deployments… → New deployment…**. Pick the stage folder and JSON report. Enter the workspace UUID and a name prefix such as `hello`, then choose **Review package**. Use **Deploy…** only after checking the review.

**In Terminal**, use the same two paths from step 1.

```sh
agent-workspace deploy plan --workspace "$workspace" --name hello \
  --stage "$scratch/stage" --report "$scratch/report.json"
```

Planning stays local. Check the workspace, unique name, included files, bindings, estimate and stage SHA-256. Record the **review** UUID. If the plan says keys are missing, configure them and create a new plan. To approve from Terminal, use the exact submit command printed on the plan, or fill in both values below.

```sh
review='REVIEW-UUID'
digest='FULL-LOWERCASE-STAGE-SHA256'
agent-workspace deploy submit "$review" --confirm-stage "$digest"
agent-workspace deploy status "$review"
```

Both paths prompt for Mac owner authentication. The coordinator checks the package again, creates a private server, uploads the reviewed files and waits for the submitted revision. Submission starts work in the background. Open the receipt or repeat `status` to track progress.

**Verified** means the coordinator matched the serving revision, checked the authenticated owner’s saved greeting and the `greet` tool result with this package’s marker, and checked that a second user and an anonymous caller could neither read, change nor run on the owner’s thread. The expected reply is `Hello, Ada!`.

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
| Verified | Review the receipt, then remove the test server. |
| Removing | Refresh to confirm deletion. If interrupted, reconcile to check whether the server is gone. |

Reconciliation never creates another server, uploads again or retries a deletion. It can finish verification on the original revision. Once verification has started, recovery checks for saved evidence without repeating the model run. Incomplete evidence can leave the receipt unconfirmed.

## Remove the server

On the receipt, choose **Remove…**, check the exact deployment, then confirm. In Terminal, use the same review ID.

```sh
agent-workspace deploy cleanup "$review" --confirm
agent-workspace deploy status "$review"
```

Approve the separate Mac owner prompt. Cleanup requests deletion of the identified server and its linked tracing project. Wait for **Removed** to confirm the server is gone. If the provider identity changed or an ID is missing, investigate in LangSmith before deleting anything manually.

Clean up before permanently deleting your B4 account. Account deletion removes local access to the receipts and credentials. It leaves hosted resources running.

Check for separate tracing projects in that workspace and remove only those you can attribute to this test. The Mac keeps the local receipt and configured workspace keys. Revoke dedicated test keys at their providers if you no longer need them. After cleanup, discard your temporary package folder and report.
