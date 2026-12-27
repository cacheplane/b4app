## 2026-12-27 (Project packaging and deployment profiles)

- **D-386 Separate local project execution from hosted verification.** Extends D-384.
  - A local account can ask the coordinator to run a selected project's
    installed B4 CLI. Identify the source and destination directories, show
    them in a fresh owner prompt and recheck the identities before executing.
    Never run project code during folder selection. A change of selection
    clears consent. Credentials are acquired separately for deployment.
  - Use Node 24 with a private temporary home and an explicit environment
    allowlist. Execute a fixed argument vector with a deadline and output
    limit. Keep raw process output out of the UI, CLI errors and receipts.
    The trusted code still has local user permissions. It can access files.
  - The CLI captures the supported files from the project and builds from
    its disposable copy. Check the v2 report and stage independently using
    the same file and graph checks as inspection. Publish the pair together
    by an exclusive rename. A new folder outside the project is required.
    Recheck the stage under a separate approval before any transfer.
  - Every compatible project can produce a local package. Grant hosted
    verification only to a single recognized route with the qualified files
    and identity policy. Derive the probe from the immutable B4 route so
    previous Hello receipts remain readable without another migration.
    Release Notes must prove its own assistant, versioned changelog call,
    build marker, two changes and exact saved draft.
  - When an owner response is lost, reconciliation can verify the unique
    successful run on the original thread with its revision witness. Never
    repeat an invocation after the verification intent was committed.
    See the [operator guide](../langsmith-deployment.md).
