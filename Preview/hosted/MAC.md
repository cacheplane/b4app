# Private hosted beta on a Mac

Use a trusted Apple silicon Mac with macOS 26 and a fresh test profile.
Run the commands from the app repository on the operator’s Mac.
This is an ad hoc signed Debug app for a controlled trial. It has no
Developer ID signature, notarization ticket or distribution entitlement.

## Build and verify offline

Use Xcode 26.6 and XcodeGen. The builder expects the Swift package checkouts
and pinned PostgreSQL already cached. For a fresh checkout, prepare those
dependencies with `swift package --only-use-versions-from-resolved-file resolve`
and `./Scripts/fetch-postgres.sh` before the offline build.

```sh
Preview/hosted/test-mac.sh
Preview/hosted/build-mac.sh
Preview/hosted/mac.sh verify
```

The builder creates `dist/Agent Workspace (Hosted).app`. It refuses to
overwrite an existing copy. Quit the hosted app and move its previous
bundle aside before rebuilding. The script builds the app and CLI with
a temporary Xcode project, signs nested binaries locally and verifies
the result. It installs no login item, helper on PATH or provisioning
profile. Keep this bundle intact. Use the wrapper below for every command.

| Property | Private beta value |
| --- | --- |
| Mac bundle and scheme | `com.cacheplane.b4app.hosted`, `b4app-hosted` |
| Hub | `http://127.0.0.1:18083` through the pilot's SSH tunnel over AWS Session Manager |
| Data, cluster and logs | `~/Library/Application Support/b4app-hosted` |
| Coordinator socket | `$TMPDIR/b4app-hosted/coordinator.sock` |
| Login Keychain service | `b4app-hosted` |
| Thread folders | `~/.b4app/projects-hosted` |

The app runs the coordinator in its own process. The bundled CLI requires
that open app. Other flavors, their data, installed helpers and phone
pairing are outside this trial. Use only synthetic content. Joining starts
Hub sync for this profile's conversations. Project source needs separate
approval. Keep real credentials and private projects out of the test.

## Connect and enroll

Use a **separate pilot from the automated provider and recovery drill**.
That drill depends on exactly two synthetic devices. Finish its teardown
before enrolling an interactive Mac on a fresh pilot.

Only the operator’s Mac holds the per-run SSH key for this pilot. Never
share or copy that key, the run directory or an enrolled profile. On that
Mac, set `$run` to the private pilot directory used during connection
setup and staging. Keep this command running in a dedicated terminal.

```sh
python3 Preview/hosted/pilot.py "$run" tunnel
```

In a second terminal, set `$run` to the same private directory. Check the
tunnel, then open the verified bundle. Wait for **Connect this Mac** and
the **Private hosted beta** badge. The sign-in screen uses enrollment
only. Apple sign-in, passkeys and phone relay are outside this pilot.

```sh
Preview/hosted/mac.sh check
Preview/hosted/mac.sh open
```

For first enrollment, pipe one fresh code directly to the CLI. The
wrapper uses a random device label such as `Pilot Mac CCBBAADD`. The
coordinator stores the resulting device token in the login Keychain.
Never save the code, copy it into arguments or print the output of
`pilot.py enroll`. The automated pilot's two fixture tokens stay separate.

```sh
set -o pipefail
python3 Preview/hosted/pilot.py "$run" enroll | Preview/hosted/mac.sh join
Preview/hosted/mac.sh status
Preview/hosted/mac.sh project-sync backups
```

The operator can also run `Preview/hosted/mac.sh join` and use the hidden
prompt when a code is available privately. Codes expire after ten minutes
and work once. If a name prompt appears, use a synthetic display name.
The name prompt still needs validation in a live Mac session. For an
existing enrollment, run `open` and `status` without issuing another code.

## Try a backup

Use **Settings → B4 projects → Project sync… → Choose folder…** with
a fresh copy of the sample. Leave automatic previews off. Review the
folder, files and destination before approving. The CLI equivalent is

```sh
project="$(mktemp -d)/release-team"
cp -R Preview/example/project "$project"
Preview/hosted/mac.sh project-sync start --project "$project"
Preview/hosted/mac.sh status
```

Wait for a saved generation, edit the Release Notes prompt and verify a
new saved generation in **History…**. Record the project UUID, generation
and full tree digest. Enabling previews requires another approval and
an operator grant for this exact project. The automated [provider
trial](PROVIDER.md) uses its own fixture project. A Mac backup does
not grant that worker permission to deploy it.

## Future two-Mac validation

A physical handoff still needs validation. This single-operator pilot
does not provision a second Mac. First arrange independent authorized
tunnel access for each Mac and a separate one-time enrollment for each
device on the same synthetic account. Then verify the following steps.

1. On the original Mac stop sync, wait for a confirmed pause and use
   **History… → Check writer → Release this Mac…**. Keep its registration.
2. On the receiving Mac use **Browse backups → History…**. Match the UUID
   and digest, then restore the most recent saved generation to a new
   local folder. Leave its contents unchanged.
3. Recheck the writer and select **Claim on this Mac…** with that exact
   folder. A claim leaves sync and previews off. Start sync separately,
   edit a file and confirm the next saved generation on both Macs.

The [handoff instructions](../README.md#move-a-project-to-another-mac)
also give the CLI sequence. Replace every `agent-workspace` there with
`Preview/hosted/mac.sh`. Use each Mac's latest writer head for a transfer
and its **saved** generation for a restore. A pause or handoff advances
the head without creating a saved generation.

## Diagnose and finish

- `verify` checks the bundle identity and signature offline. `check` also
  checks the SSH listener, the proxy marker and a healthy, writable Hub
  with protocol 2 active. Use `project-sync backups` after enrollment
  to check authenticated access to the project service.
- If port 18083 is unavailable or owned by another program, stop and
  check the operator's tunnel. Never redirect the app to an ordinary
  Hub. For a missing socket, open the hosted app and wait for its window.
- A lost tunnel blocks network work. The coordinator checks the marker
  again before each Hub request and refuses redirects. The marker detects
  the wrong service. SSH authenticates the remote host. Use a trusted
  local computer and quit the app before closing the tunnel. Pending
  changes may retry when the tunnel returns.
- Stop each watcher and wait for a confirmed pause. Complete any writer
  handoff and operator cleanup first. `Preview/hosted/mac.sh logout`
  ends the session while retaining the registration. Use `leave` only
  to revoke a disposable registration after checking the affected
  projects. Quit the app, then stop the tunnel. Local copies, the test
  profile and remote backups have independent lifetimes.

For a distributable build, arrange separate release approval, a Developer
ID identity and signing review for this bundle and all nested code, then
notarize and verify Gatekeeper acceptance. The offline builder never
submits an artifact. Do not ship a regular Beta package to these testers.
