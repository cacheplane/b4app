## 2026-12-26 (local LangSmith package inspection)

- **D-374 Review a LangSmith package on the Mac before introducing submission.**
  - The framework packages a trusted project in a separate build step.
    `agent-workspace deployment inspect` compares a supplied directory
    and report locally. It calls the coordinator library directly, runs no
    project code, opens no socket and uses no account credentials.
  - The app checks the closed report shape, file names, sizes, executable
    bits, hashes, source and stage digests and the actual host config. It
    displays the recipe digest supplied by the builder. A match means the
    supplied files agree with that report. A different builder or an
    untrusted author can produce another consistent pair.
  - Settings → B4 Projects offers the same inspection. The Mac picker
    supplies paths to an account-scoped, read-only `deployment.inspect`
    command. The coordinator rechecks the files on every call, even if
    the operation ID repeats, and returns only a summary. The phone mirror
    refuses the operation. The selected paths stay on the Mac.
  - The result always says `unverified`. A future provider client must
    independently correlate the specific attempt, workspace, deployment,
    revision and assistants. It must verify authenticated tool behavior and
    private access. The in-memory transition tests supply synthetic evidence
    only. No client submits an attempt in this change.
  - Preserve the existing B4 local runtime and paired-device behavior.
    LangSmith is the first deployment target. Hub status, optional backup
    and private previews follow manual deployment. Independent execution
    while the Mac sleeps and B4-operated AWS runners are separate future
    decisions.
