# Select the existing LangSmith key for one beta trial

Use Node 24 from the repository root on the trusted operator Mac. The
[adapter](trial-key.mjs) needs the physical absolute path of the existing
root `.env`. It has no default file lookup. Never source the file,
export its contents, pass the key on the command line or include it in a
build context. Disable shell tracing and recording.

**The selected key may be a personal access token.** A workspace check
confirms access to that workspace. It cannot prove the key is restricted
to it. Consider the full authority of the existing key when securing the
operator Mac, worker host and transfer channel. Keep it away from the web
task, project code, builder, Mac client and phone.

## Offline checks

Run the fixture tests without any credentials. They use temporary files
and a simulated provider.

```sh
node --test Preview/test/trial-key.test.mjs
```

To check the selected input locally, set `dotenv` to the absolute path of
the original checkout's `.env`. A separate worktree may lack this file.
Leave the original in place. No workspace ID is needed for this check.

```sh
node Preview/hosted/trial-key.mjs check "$dotenv"
```

This reads the file and checks syntax only. It writes nothing and makes
no provider request. Require `Local input checked. Workspace and inventory
unverified.` The regular file must be owned by the current user, mode
0400 or 0600, at most 64 KiB and free of symlinks and hard links.
Use one single-line `LANGSMITH_API_KEY` assignment. Duplicate definitions,
`LANGCHAIN_API_KEY`, a second control key file setting and inherited
control credentials cause refusal. Other dotenv settings stay local.

## Initial handoff during the authorized trial

This section contacts LangSmith and creates a temporary private copy.
Use it only for the first handoff. Set `workspace` to the independently
reviewed UUID of the dedicated US `b4run` workspace. Match that UUID to
both the grant and the worker settings. Prepare the reviewed worker and its
host-key-pinned private connection first. Never stage a key for an
unverified host. Do not run this step in CI or through a proxy.

The worker has no inbound rules. Match its instance ID to the reviewed
test stack and confirm that instance is online in Session Manager. Read
only the machine's public Ed25519 host key over authenticated SSM after
cloud-init and `/run/pilot-ready`. Pin it under that instance ID in a
private known-hosts file. Use `AWS-StartSSHSession` for that ID on port 22,
strict host checking and only the dedicated trial identity. See the
`connect` and `ssh` functions in [pilot.py](pilot.py) for the transport.
Do not run its stack launcher. Refuse a mismatched key or instance.

In an attended Bash session, prepare an empty private directory outside
the checkout and watched folders. Run the following only when ready to
transfer immediately.

```bash
set +x
umask 077
handoff=$(mktemp -d /private/tmp/b4-handoff.XXXXXXXX)
node Preview/hosted/trial-key.mjs stage "$dotenv" "$workspace" "$handoff" \
  --approved-initial-handoff
```

Require successful exit and the initial handoff confirmation. The adapter
uses [the inventory checks](provider-inventory.mjs) to identify the active
US workspace by ID and name and require empty deployment and tracing
inventories. It makes only GET requests and checks that the key stays
current. Only then does it create `$handoff/key` exclusively at mode 0400.
The adapter never sends that file to a host or starts a worker.

Use `< "$handoff/key"` as private stdin to the reviewed, noninteractive
SSH connection to the worker, with no TTY or agent forwarding. The remote
receiver is the installed [launcher](beta-worker.sh) invoked as
`sudo -n bash beta-worker.sh rotate "$grant_id"` for a general project,
or `sudo -n bash beta-worker.sh rotate` for the original starter. Match the
grant UUID to [the project window](SUPERVISOR.md#review-a-project-for-the-existing-beta).
The launcher verifies workspace identity again before replacing its key.
Require `Worker credential replaced.` on the pinned connection. Stop and
reconcile an uncertain result before proceeding.

On success or failure, remove only the temporary copy and its original
directory. Confirm the directory is gone. Keep the original root file
intact. If interrupted, check the exact directory from this run.

```sh
rm -f -- "${handoff:?}/key"
rmdir -- "$handoff"
```

For later rotation during a running window use the supervisor procedure.
Active deployments will block initial staging. Follow the
[close and drain procedure](INTEGRATION.md#activation-gates-for-a-later-approved-window)
before removing the worker copy.
