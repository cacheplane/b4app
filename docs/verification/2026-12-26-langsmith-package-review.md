## 2026-12-26: Inspect a local LangSmith package

**Scope.** First offline slice of the [deployment plan](../superpowers/plans/2026-12-26-cloud-agents.md)
on app baseline `f8c07ce2`. The [framework rehearsal](https://github.com/cacheplane/b4run/pull/1229)
built a trusted Hello project with the published 0.15.16 packages. The
stage contained 11 files including the tool schema and auth adapter.
An isolated Swift check read the original stage and report together.
The framework exercised the reconstructed graph with a scripted model.
No live credentials, provider resources, model requests or charges were needed.

**Repeat.** Follow `test/agent-releases/README.md` in the framework
repository. Keep the stage unchanged and pass it and the separate report
to the app CLI from the app repository root.

```sh
Scripts/docs-index.sh --check
./Scripts/test-swift.sh --filter 'Deployment'
swift run agent-workspace deployment inspect --stage "$scratch/stage" --report "$scratch/report.json" --json
```

Expect `/hello#agent` and `unverified`. A renamed file, changed executable
bit, additional hidden file or mismatched graph mapping must fail review.
The fixture tests also cover stale observations, lost replies and missing
denials. See [the fixture pins](../../Tests/Fixtures/deployments/README.md).

**G0 remains open.** The prototype has no upload path or durable deployment
record. The live gate needs an approved workspace, region, credential
references and cost cap. Match a serving revision, test actual invocation
and denial behavior, record costs and remove the trial resources. No
Mac app submission, iOS or Hub rollout is implied.
