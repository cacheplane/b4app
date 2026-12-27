## 2026-12-27 (Mac deployment receipts)

- **D-384 Keep one local receipt per private Hello deployment.** Extends D-383.
  - Use the same account coordinator for the app and CLI. Accept the trusted,
    externally staged v2 Hello example first. Pin its three authentication
    files, review all bytes and executable flags and create the archive from
    the rechecked snapshot. Keep project execution outside the coordinator.
    Review is still necessary because the deployed program receives a model key.
  - Bind a fresh device-owner approval to the workspace, unique destination,
    stage digest and cost or deletion warning. A pending plan cannot use a
    different credential version. Generated probe identities and provider
    keys live in the account's secret store. No grant survives in a receipt.
  - Commit intent in account PostgreSQL before a provider mutation. Pin the
    server from creation and the revision from publication. Name matches,
    newer revisions, redirects and ambiguous outcomes grant no permissions.
    Only a matching server can be deleted after another owner approval.
    Reconciliation never repeats creation, upload, publication or deletion.
  - An interrupted job becomes unconfirmed on the next account open. A first
    invocation may proceed only after matching the serving revision. Once
    verification starts, recovery checks the same thread for a single run
    with the recorded revision, assistant and greeting evidence. If no proof
    exists, keep the uncertainty visible. A new deployment needs a new plan.
  - Keep the ledger and profiles local to the original Mac and account.
    Restoring an archive preserves them and imports neither. Deleting an
    account removes local keys without silently deleting hosted resources.
    Clean up externally billed resources first. See the
    [operator guide](../langsmith-deployment.md).
