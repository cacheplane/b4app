## 2026-12-26: Inspect a local LangSmith package

**Scope.** First offline slice of the [deployment plan](../superpowers/plans/2026-12-26-cloud-agents.md)
on app baseline `f8c07ce2`. The [framework rehearsal](https://github.com/cacheplane/b4run/pull/1229)
built a trusted Hello project with the published 0.15.16 packages. The
first stage contained 11 files including the tool schema and auth adapter.
The standalone typecheck adds a project compiler config to later stages.
An isolated Swift check read the original stage and report together.
The framework exercised the reconstructed graph with a scripted model.
No live credentials, provider resources, model requests or charges were needed.

**Repeat.** Follow `test/agent-releases/README.md` in the framework
repository. Keep the stage unchanged and pass it and the separate report
to the app CLI from the app repository root.

```sh
Scripts/docs-index.sh --check
./Scripts/test-swift.sh --filter 'Deployment|deploymentInspection|storeCommandsSignedOut|ConversationCommandTests|B4ProjectCardTests|SettingsPageTests'
swift run agent-workspace deployment inspect --stage "$scratch/stage" --report "$scratch/report.json" --json
```

Expect `/hello#agent` and `unverified`. A renamed file, changed executable
bit, additional hidden file or mismatched graph mapping must fail review.
The fixture tests also cover stale observations, lost replies and missing
denials. See [the fixture pins](../../Tests/Fixtures/deployments/README.md).

**Mac settings.** Open Settings → B4 Projects → Inspect LangSmith package.
Choose the stage folder and the separate report. Confirm that a successful
inspection shows the same graphs and digests as the CLI and leaves hosted
status unverified. Inspect again after changing a file. The previous success
must disappear. Replacing an account or closing the sheet discards the
selection. The phone cannot request this inspection or relay local paths.
To render the summary without opening a window, set `B4APP_SNAPSHOT_DIR`
to a disposable directory and run `./Scripts/test-swift.sh --filter renderDeploymentReview`.

**Local result.** The combined filter above passed 53 tests in 13 suites
with the offscreen render enabled. This includes the coordinator socket
test that changes a file between calls with the same operation ID, signed-out
admission, and the mirror's refusal to serve or relay the request. The CLI
matched the 12-file, independently typechecked Hello and Release Notes
examples. Crossing the two reports returned `protocol_invalid` and exit 4.
The light and dark renders use synthetic data. Live file pickers and a
signed app have not been exercised.

**G0 remains open.** The prototype has no upload path or durable deployment
record. The live gate needs an approved workspace, region, credential
references and cost cap. Match a serving revision, test actual invocation
and denial behavior, record costs and remove the trial resources. No
Mac app submission, iOS or Hub rollout is implied.
