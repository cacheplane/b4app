# Isolated hosted project drill

For invitation-only HTTPS, a separate worker and PostgreSQL, see the
[self-service rehearsal](BETA.md). Keep each private run directory paired
with its own stack and matching operator command.

**One beta only.** If the test Hub already exists, use its
[read-only checks](BACKUP.md#check-the-existing-hub). Both launchers
refuse to create a stack while the test cluster, database or a current
preview stack is present. Never replace a running service for this drill.
An inventory failure also blocks creation. The launchers share the
`b4-preview-beta` CloudFormation name to prevent simultaneous launches
and use a random prefix for every run's resources.

This is a temporary, single-operator rehearsal in the B4 test account in
Ohio. It uses synthetic project data only. It is unsuitable for customers,
untrusted projects, production use or unattended operation.

## Data path

1. A Mac backs up the reviewed three-agent example. The watcher sends only
   missing content and a new manifest after an edit. A separate preview
   choice authorizes a job for that project.
2. SSH over Session Manager connects the Mac loopback socket to a loopback
   proxy. The Hub and project companion share a newly migrated PostgreSQL
   database. The companion commits only verified S3 content and records the
   job in the same transaction as the generation.
3. The operator starts a bounded worker exercise. The worker reads the
   committed queue, checks the approved file list and builds with the B4 CLI
   in a new offline container. A superseded edit gets no new server. A lost
   observation is reconciled against the recorded revision.
4. After the provider is empty, the second Mac identity takes the writer
   lease. The recovery exercise verifies the vault and erases the synthetic
   account, source versions and checkpoints. Finally the operator destroys
   the stack.

The app never holds the worker's control credential in this drill. The
administrative runtime has Docker socket access, a test database with
loopback trust and a single IAM role for both buckets. Treat it as root
on a dedicated disposable machine. The project container has no network,
socket, credential mount or host privileges. A vault in the same account
and a test DB on an encrypted root volume do not provide regional recovery.
Loss of this host loses the ledger. Keep the operator present throughout.

## Estimate before starting

One Linux t4g.medium at the Ohio on-demand list price of $0.0336/hour
(AWS Price List API), one [public IPv4](https://aws.amazon.com/vpc/pricing/)
at $0.005/hour and 20 GiB of [gp3](https://aws.amazon.com/ebs/pricing/)
at $0.08/GiB-month give about $0.041/hour or $30/month at 730 hours.
Allow for one standard metric alarm, [S3](https://aws.amazon.com/s3/pricing/)
versions and requests, data transfer and applicable taxes. A small drill
uses under a few GiB and typically under a thousand requests. No NAT
gateway, load balancer, hosted zone, persistent database or new subscription.

[Serverless Small](https://docs.langchain.com/langsmith/billing) is 0.072
[LSU per running hour](https://www.langchain.com/pricing) at $1/LSU.
Three attempts reserve $0.30 in the admission ledger. The exercise makes
no model calls. Allow under $1 for a short run within four hours at these
rates, including modest transfer and traces. Confirm rates before each run.
Neither the ledger nor instance shutdown is a provider billing cap. Stop
if the eligible workspace, scope, estimate or cleanup authority changes.

## Before creating resources

Use the operator's trusted Apple silicon Mac. Install Python 3.11+ with
boto3, AWS CLI v2, session-manager-plugin, OpenSSH, jq, Node 24, Docker,
Xcode and the package prerequisites in [MAC.md](MAC.md). Sign in to the
`b4hub-test` profile. Clear AWS environment overrides. This tool pins
the account and region and has no production mode. It never uses shared
Hub stacks, DNS names, registries or deployment pipelines. Start with
a reviewed checkout. Keep the full private run directory until teardown.

```bash
umask 077
base=$(mktemp -d /private/tmp/b4host.XXXXXXXX)
run="$base/run"
mkdir -m 700 "$run"
python3 -B -m unittest discover -s Preview/hosted -p 'test_*.py'
bash Preview/hosted/test-mac.sh
npm --prefix Preview ci --ignore-scripts
npm --prefix Preview test
B4APP_TEST_JOBS=2 ./Scripts/test-swift.sh --filter 'ProjectSync|ProjectWatcher|ProjectRestore|[Hh]osted'
B4_PREVIEW_DOCKER_SOCKET="$HOME/.docker/run/docker.sock" bash Preview/hosted/package.sh "$base"
```

The filtered build context uses the committed Hub, project schema and
example, plus the reviewed working-tree Preview runtime. Check the
diff before building. Only image IDs, the two images and their dependencies
go to the test machine. No dotenv files, local checkouts, SSH private
keys or AWS client settings belong in the archive.

## One run

Start a clock before `up`. Allow four hours at most. The host schedules
poweroff after 210 minutes and terminates on shutdown. This backstop
does **not** remove the buckets, stack or provider resources. Use
`destroy` explicitly. There is no reuse or update of a running stack.

```bash
python3 -B Preview/hosted/pilot.py "$run" up
python3 -B Preview/hosted/pilot.py "$run" connect
python3 -B Preview/hosted/pilot.py "$run" stage
python3 -B Preview/hosted/pilot.py "$run" health
python3 -B Preview/hosted/pilot.py "$run" tunnel
```

Leave the tunnel open. In another terminal set `run` to the same
absolute path. Use **one** of the following tracks per fixture.

- For interactive operator enrollment use [MAC.md](MAC.md). Do not
  enroll a third device in the automated recovery fixture.
- For the automated drill use the commands below. The two device
  identities are separate sessions on one physical Mac.

```bash
python3 -B Preview/hosted/pilot.py "$run" fixture
```

Choose one provider mode. For simulated LangSmith with real AWS storage
use `python3 -B Preview/hosted/pilot.py "$run" simulate`. For an approved
live exercise follow [PROVIDER.md](PROVIDER.md). Supply absolute paths
to a private file containing the verified US b4run workspace UUID and a
private dotenv file containing LANGSMITH_API_KEY. Only this key and the
workspace UUID travel over the pinned SSH connection to the worker. The key
is mounted in memory for this pass. Never put its value in command arguments.

```bash
node Preview/hosted/trial.mjs "$run" provider "$workspace_file" "$control_file"
```

When the worker prints `provider waiting`, use a third terminal with the
same run path and run the next command within six minutes. It copies the
example, opts into previews and makes the one approved source edit.
There is no deploy command on the Mac. The worker detects the new
generation, validates the approval and handles the provider lifecycle.

```bash
bash Preview/hosted/accept.sh "$run" sync
```

Wait for the worker to exit. Require successful confirmation of removal
and empty tracing inventory.
The next steps include intentional deletion of synthetic data. Read the
[recovery procedure](RECOVERY.md) before running them.

```bash
bash Preview/hosted/accept.sh "$run" transfer
python3 -B Preview/hosted/pilot.py "$run" recover
```

## Interrupted run and cleanup

- `status` reports the stack and elapsed time. Check the CloudWatch
  instance alarm, SSM registration, `health` and the stage of the last
  provider message. If SSH fails, retry `connect` for the original
  stack and reopen `tunnel`. Never bypass host key validation.
- Never repeat submission after a lost reply. Confirm the old worker
  has stopped. For live cleanup run
  `node Preview/hosted/trial.mjs "$run" cleanup "$workspace_file" "$control_file"`.
  Reconcile the recorded IDs, private servers and tracing projects.
  Ambiguous ownership requires manual review. Do not delete by prefix.
- A pending file blocks destruction during a live operation. If the
  worker never acquired a grant or the instance was lost, independently
  verify the exact workspace twice, confirm no active worker or pending
  publication and preserve evidence before clearing a stale marker.
  Do not treat a command timeout as proof of provider deletion.
- If the stack create reply was lost, match the random prefix in
  `intent` to the `Name` tag of `b4-preview-beta` in the test account.
  Check CloudFormation events and the unique stack ARN. Older stacks
  used that prefix as the stack name too. Never repeat
  `up` in the same directory. Creation failures request stack deletion.
- Close the tunnel, then run
  `python3 -B Preview/hosted/pilot.py "$run" destroy`. This checks stack
  ownership of all buckets, clears versions and delete markers and waits
  for DELETE_COMPLETE. It also removes local SSH keys and fixture tokens.
  Run `python3 -B Preview/hosted/audit.py "$run"` to check the deleted stack,
  attached disks, named buckets, alarm, role and instance independently.
  Remove the private temporary build directory and workspace
  scratch file. Keep the original operator credential file unchanged.

For the next release, separate service identities and storage failure
domains, replace the synthetic bootstrap, add durable worker supervision,
test two physical Macs and measure full service restoration. The shared
test and production Hubs remain independent of this drill.
