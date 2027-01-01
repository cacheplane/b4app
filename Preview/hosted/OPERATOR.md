# Database access for one existing-beta project

Use this procedure only for the first v2 trial in the existing Ohio test
Hub. It requires a fresh project install and a synthetic organization. It
cannot renew an offer, share a worker between projects, replace an existing
install or retire a starter role. Follow the [activation gates](INTEGRATION.md#activation-gates-for-a-later-approved-window)
before any cloud or database operation.

## Prepare offline

Use the owner-only review directory, resource prefix, inventory and
shared-web digest from the [existing beta integration](INTEGRATION.md).
Use new absolute output directories outside the checkout. Neither command
needs passwords, an AWS session or access to the database.

**Before any backup**, prepare just the disabled transport and the guarded
installation for the reviewed synthetic organization and user. This creates
`operator.json` and `install.sql`. It neither generates an offer nor starts
the 45-minute clock. No project ID is needed.

```sh
python3 -B Preview/hosted/infra/operator_access.py prepare "$prefix" \
  "$review/inventory.json" "$projects_digest_uri" \
  "$org" "$owner" "$review/operator"
```

**After saving the first backup**, follow the [v2 project review](INTEGRATION.md#general-project-review)
with its exact project ID. Only then generate access scripts bound to that
grant. In a dry run, use synthetic inputs and discard that window afterward.

```sh
python3 -B Preview/hosted/infra/operator_access.py access "$prefix" \
  "$review/inventory.json" "$projects_digest_uri" \
  "$review/first/grant.json" "$review/access"
cmp "$review/operator/operator.json" "$review/access/operator.json"
cmp "$review/operator/install.sql" "$review/first/install.sql"
```

Both comparisons must pass. Review `login.sql`, `revoke.sql` and `verify.sql`
in the access directory. The copy of `operator.json` checks the original
transport. Keep the original stack and database schema. Never reapply
`install.sql`. The 45 minutes start when [window.py](window.py) renders
`grant.json`.

For an offline rehearsal use Node 24, the installed Preview dependencies
and the checkout's [PostgreSQL 17 server](../../Scripts/fetch-postgres.sh).
To exercise the actual psql scripts, also set `B4_BETA_PG_BIN` to the
absolute directory containing a PostgreSQL 17 `psql` client. The app
server bundle contains no psql client.

```sh
B4_OPERATOR_TEST=local-only python3 -B -m unittest discover \
  -s Preview/hosted -p 'test_operator*.py' -v
```

The rehearsal creates its own temporary cluster with TCP disabled. It uses
the Hub SQL migrations, a synthetic account, both pinned project migrations,
SCRAM authentication and a session held across revocation. With psql, the
fixture runs the files through the client and answers its password prompts
through a private pipe. Without psql, the Node driver substitutes that
command. Both modes simulate the host variable, TCP port and TLS checks
on a private Unix socket. The remote transport, TLS, image and IAM
permissions still require separate qualification.

## Review the transport before activation

**Stop here until approved.** Budget for a separate short Fargate task
and public IPv4 during each attended session. Verify the current IAM
boundary, account `355069727528`, region `us-east-2`, cluster `b4hub-test`,
subnets and database security group against the approved inventory. The
operator stack defaults to disabled. Review additions only. The task
definition has no service or schedule.

- Use the digest-pinned ARM64 shared-web image with its entrypoint
  overridden to `/usr/bin/sleep 900`. Confirm the image has that executable,
  starts without running the web service and exits after 15 minutes.
  Require a writable filesystem for the managed ECS Exec agent. No
  application ports, secrets or volumes are configured.
- Check that the execution role can only authenticate to ECR and pull
  from the Hub repository. The task role has four Session Manager message
  channel actions. Neither role can read Secrets Manager. Do not use
  `admin-shell.sh`, the existing Hub execution role or the worker host.
- Allow only an authorized test operator to pass these two roles and run
  the reviewed revision on this cluster. The existing [deploy role](../../Infra/bootstrap/roles.tf)
  excludes them. Keep its permissions unchanged. Restrict sessions to the dedicated
  task and the remote port-forwarding document. Review session start/stop
  audit events. The task security group has no inbound rules. Its outbound
  rules allow HTTPS and PostgreSQL to the database group. The document
  accepts a host parameter, so independently check the exact RDS host and
  port. Do not grant general shell or arbitrary tunnel access.
- Verify AWS CLI, Session Manager plugin and Fargate ECS Exec support for
  this forwarding mode. On the trusted operator Mac use PostgreSQL 17
  `psql` from an absolute `B4_BETA_PG_BIN` and an independently verified
  local `ca.pem` matching the RDS bundle pinned in [Dockerfile](Dockerfile).
  The bundled app server does not include psql. Verify password-based SCRAM
  and TLS channel binding. If any prerequisite fails, stop.

## Attend the approved window

1. Enable only the reviewed operator change set. Use its `Task` revision
   and `OperatorGroup` for one Fargate RunTask with ECS Exec enabled, the
   reviewed test subnets, outbound public IP and no overrides. Confirm the
   image digest, roles and security group on the running task. Require
   `ExecuteCommandAgent` to be running. Record the task ID and the runtime
   ID of its sole `tunnel` container. Verify the stop time independently.
2. In the test profile use Session Manager document
   `AWS-StartPortForwardingSessionToRemoteHost` on target
   `ecs:b4hub-test_<task-id>_<container-runtime-id>`. Set `host` to
   the exact inventory `databaseHost`, `portNumber` to `5432` and
   `localPortNumber` to an unused high port on loopback. Confirm no
   other local interface is listening. Only encrypted database traffic
   should traverse this session.
3. Connect from the Mac with the database owner's password at the
   hidden prompt. Use a fresh psql process for **one reviewed file at a
   time**. Keep `db_host` set to the verified test RDS hostname and
   `local_port` to the forwarded port. The TCP destination is loopback,
   while TLS and psql's host variable use the RDS name. Never pass an
   owner URL or password to a command or task.

   ```sh
   env -i PGHOST="$db_host" PGHOSTADDR=127.0.0.1 PGPORT="$local_port" \
     PGDATABASE=b4hub PGUSER=b4hub_owner PGSSLMODE=verify-full \
     PGSSLROOTCERT="$review/ca.pem" PGCHANNELBINDING=require PGCONNECT_TIMEOUT=10 \
     "$B4_BETA_PG_BIN/psql" -X -W -v ON_ERROR_STOP=1 -P pager=off -f "$script"
   ```

4. Use the pre-backup `install.sql` once on a database with no project
   schema. Stop this task after installation. In a new session after
   review of the saved project, apply its `open.sql` and then the matching
   `login.sql`. Opening alone leaves the role unable to log in. The login
   script checks the original role OID, v2 grant, active
   owner, row policies and relation privileges in the public and project
   schemas. Unexpected privileges, including PUBLIC access, require review.
   At the two `\password` prompts enter a fresh independent random 64-digit
   hex password from approved private storage. Keep tracing and session
   recording off. The idle transaction times out after 90 seconds.
5. Stage only this worker password in the protected [supervisor files](SUPERVISOR.md#review-a-project-for-the-existing-beta)
   with the exact RDS host, port 5432 and `/b4hub?sslmode=verify-full`.
   The trusted supervisor may open up to three sessions. Restrictive
   policies confine direct projects, revisions and jobs access to this
   owner and project. Two more policies on the underlying tables limit
   the jobs and binding views for worker sessions, including after a
   tenant setting change. Keep the worker credential away from project
   code, builds and clients.
6. End the forwarding session, stop its exact task and verify `STOPPED`.
   Use a fresh attended task for each subsequent database session. Check
   the remaining worker lifetime and cleanup budget before submissions.

## Close and verify

1. Apply the matching `close.sql` before the explicit [drain](SUPERVISOR.md#confirm-teardown).
   Confirm empty provider inventories and final receipt export, including
   unused windows. The login password expires one hour after the offer
   deadline to allow cleanup. This does not extend preview authorization
   or disconnect existing sessions. If cleanup is uncertain or exceeds
   that time, retain the grant, receipts, keys and ledger for incident
   review. Do not reopen the offer or retry creation.
2. Stop the worker. Apply `revoke.sql` only after reconciliation. It
   refuses an open offer, a busy worker or pending deployment receipts.
   It checks the ledger after taking the project and grant locks. It commits
   `NOLOGIN`, clears the password, sets the connection limit to zero and
   revokes project grants. SQL alone cannot confirm the provider inventory.
3. Run `verify.sql` in a new connection to check login state, grants and
   live sessions. If a session survives, keep
   the revocation in place, isolate the worker, close that session through
   its owner and repeat verification. Escalate any unknown session to
   the database operator. Never give the role global backend termination
   privileges. Retain the disabled role, restrictive policies, closed
   offer and receipts. A new trial requires separate retirement review.
4. Remove temporary credentials after verified cleanup. End all forwarding
   sessions, verify all operator tasks stopped, remove the dedicated
   operator stack and check that its database ingress rule is gone.
   Verify normal Hub health and access independently.
