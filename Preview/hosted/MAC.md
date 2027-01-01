# Private hosted beta on a Mac

Use a trusted Apple silicon Mac with macOS 26 and a fresh test profile.
Keep real conversations, production projects and credentials out of this
private beta. Only use synthetic data. The hosted build has its own bundle
ID, data directory, socket and login Keychain service. Both hosted modes
share that profile, so quit the other hosted app before opening this one.

## Join from an invited Mac

The steps below use the original starter. For an existing standalone npm
project, follow [the library and review guide](../PROJECTS.md) after
joining. A general project needs its own [reviewed preview offer](#accept-a-project-offer-on-the-shared-beta).

1. Get the **notarized private beta zip** and **B4-Release-Team.zip**.
   Confirm the expected HTTPS address and both SHA-256 digests through
   a trusted channel. Compare the files with a trusted checksum utility.
   Stop on any mismatch. In Finder, double-click both archives. Keep the
   **Release Team** folder unchanged. Move **Agent Workspace (Hosted).app**
   to Applications and open it. Stop if Gatekeeper refuses the app or you
   see another build. Leave the app open. You can complete this trial
   without Terminal, a source checkout, an AWS account, SSH or a tunnel.
2. Request a fresh one-time invite for this Mac. It expires after ten
   minutes. Under **Connect this Mac**, look for **Private hosted beta**.
   Enter the eight characters in the masked field and click
   **Review and connect…**. Compare the exact HTTPS address to the one
   from the operator before clicking **Connect and sync**. Cancel on a
   mismatch. A prompt about an SSH tunnel identifies the operator build.
3. Confirming sends a random device label and the code, then starts sync
   of existing and future conversations in this beta profile. The device
   token stays in the login Keychain. If prompted, choose a synthetic
   display name. After a lost reply, reopen the app to check enrollment
   before requesting another invite. Never put a code in arguments or logs.
4. Choose **Project sync…** above the conversations or in **Settings →
   B4 projects**. Click **Choose folder…** and select the extracted
   **Release Team** folder. Review the files and service, then click
   **Start backup…** and approve the Mac prompt. Wait for **Saved** at
   generation 1. **History…** shows the saved files' digest. You can stop
   here and keep backups only.
5. For a private preview, choose **Review previews…** on the unchanged
   first backup. Check the folder, project ID, digest and service. The
   beta offers one project in the US `b4run` LangSmith workspace. It
   allows two submissions including a replacement, up to 30 minutes per
   preview. The 45-minute window starts when the trial is prepared. The US$0.30
   reservation limits submissions and cannot cap actual charges.
   No model calls or publishing are included. Check **Allow automatic
   private previews for this project**, click **Request previews…** and
   approve on the Mac. The service checks eligibility automatically.
6. Wait for **ready** on generation 2. To try one replacement, edit only
   the Release Notes prompt in `src/app/release-notes/index.ts` and save.
   Keep this Mac awake. Check generation 3 in **History…**. If approval
   or deployment is uncertain, **Refresh** and check history before trying
   again. A failed preview leaves the backup available. To recover a copy
   use **History… → Restore…** and choose a new folder outside the project.
7. For [read-only phone status](PHONE.md), choose **Show phone code…**
   on a saved project. Verify the project and service, then **Create code**.
   Confirm that **B4 Status** shows the same service. Use **Scan QR code**
   or **Reveal for manual entry** and enter all 47 characters. Tap
   **View status** and compare the project ID and generation. The
   code grants 15 minutes of access to this project's status. A new code
   replaces it. Closing the sheet or switching apps hides it on the Mac.
   Never share a screenshot. Phone status cannot access source or chat.
8. When finished, pause each watcher and wait for the Hub to confirm.
   Pausing ends preview eligibility for that project in this trial.
   Existing previews can remain online until cleanup.
   Coordinate handoff and provider cleanup with the operator before
   signing out. Signing out can fence the original writer. A session,
   a backup, a preview and the local project each have separate lifetimes.

The bundled CLI is optional. Read the consent flag before joining. It
accepts only a hidden prompt or one line on standard input for the invite.
It uses the app's fixed destination. Skip `hub join` if already connected.

```sh
cli='/Applications/Agent Workspace (Hosted).app/Contents/Helpers/agent-workspace'
"$cli" hub join --help
"$cli" hub join --confirm-conversation-sync
"$cli" hub status
"$cli" project-sync backups
```

## Build the HTTPS app as the operator

Use the offline prerequisites below and work from the repository root.
For the existing beta use `https://hub.test.b4.run` as the pinned service.
Confirm the beta marker and preview routes are available there before
inviting testers. The hosted build also accepts the earlier rehearsal
origins `https://preview.test.b4.run` and an Ohio API Gateway origin
with ten lowercase ASCII letters or digits as the API ID. Omit paths,
ports, queries and trailing slashes. Both executables use the same signed
plist. Rotating the origin requires a new build.

```sh
Preview/hosted/test-mac.sh
origin=https://hub.test.b4.run
Preview/hosted/build-mac.sh --origin "$origin"
```

The isolated Xcode project uses the Release-Local configuration with
the private hosted profile. Its ad hoc app is for local verification in
`dist/private-beta/Agent Workspace (Hosted).app`. The app requires
platform TLS, refuses redirects, checks the beta marker on every Hub
request and requires active protocol 2 before sending an invite.
No Apple submission or external release occurs during a build.

The HTTPS build also writes `dist/private-beta/B4-Release-Team.zip` and
prints its SHA-256 digest. The archive contains only the reviewed Git tree
at `HEAD:Preview/example/project`. The build refuses a changed source tree
or an existing archive. Move both old outputs aside before rebuilding.
To test the starter on its own without building or signing the app, run
`Preview/hosted/build-mac.sh --starter-only "$(mktemp -d)"`. Supply the
starter alongside the notarized app archive after release approval.

### Explicit Developer ID and notarization step

After release approval, provide a full Developer ID Application identity
including the team ID and a configured notarytool Keychain profile
(default `b4app`). This command uses that identity, contacts Apple's
timestamp service and **submits a copy of the app to Apple**.

```sh
Preview/hosted/notarize-mac.sh --submit "$origin" "${identity:?Set the approved Developer ID Application identity}" b4app
```

The script verifies the hosted origin and release configuration, signs
nested binaries and the app with hardened runtime, checks the signing
team, waits for an accepted submission, staples the ticket and requires
Gatekeeper acceptance. It writes only a verified
`dist/private-beta/B4-Hosted-Beta-<version>.zip` and prints the digest.
It leaves the input ad hoc app untouched. No provisioning profile, shared
Keychain entitlement or Login Item is installed. Keep the submission ID.
After a lost submission reply, check notarytool history before retrying.
Verify the downloaded zip on a clean Mac before inviting testers.

## Rehearse project approval offline

On a Mac, use Xcode 26.6, Node 24, the installed Preview dependencies
and cached Swift, Rust and PostgreSQL prerequisites. The Node driver runs
the compiled debug bundle with the selected Xcode's SwiftPM test helper.
Run at the repository root with a disposable test cluster dedicated to this
checkout. Leave CI flags unset. No invites, cloud keys or hosted app are needed.

```bash
(
  set -eu
  swift build --build-tests --disable-automatic-resolution -j 2
  CARGO_TARGET_DIR="$PWD/Hub/target" cargo build --locked --offline \
    --manifest-path Preview/hub/Cargo.toml --example fixture
  db=$(./Hub/scripts/test-db.sh)
  trap './Hub/scripts/test-db.sh --stop' EXIT
  export DATABASE_URL="${db#export DATABASE_URL=}"
  [[ "$DATABASE_URL" == postgres://postgres@127.0.0.1:*/postgres ]] || exit 1
  B4_SUPERVISOR_TEST=local-only B4_MAC_TEST=shared-loopback \
    node --test --test-name-pattern='Swift Mac' Preview/test/supervisor.test.mjs
)
```

Check that the Swift `sharedBetaLoopback` test and the Node **Swift Mac**
test both ran and passed. A skipped test provides no evidence. The Swift
client uses a test-only transport that intercepts the beta address and
simulates the marker. It sends requests only to the local Rust service.
The test uses two synthetic Mac registrations, the coordinator watcher,
PostgreSQL, the object gateway and the supervisor. Storage is in memory.
By default, generated build files come from fixtures. The test simulates
owner choices and the provider in both modes.

For a second pass with Docker, first verify the local [offline builder
image](../build/README.md) for the exact Release Team lock. Set these two
variables inside the same subshell before the Node command. Use the builder
ID from the second field of the worker package's `images` file. Adjust the
socket for your local engine.

```bash
export B4_MAC_BUILDER="${builder_id:?Set the reviewed local sha256 image ID}"
export B4_PREVIEW_DOCKER_SOCKET="$HOME/.docker/run/docker.sock"
```

Check for **Offline Docker builder, simulated provider** in the output.
This mode builds the operator's independent pack, then rebuilds both saved
revisions from object storage. Each container runs without network access
or credentials. A missing image or failed build stops the trial. Leave
`B4_MAC_BUILDER` unset for the fixture pass.

The first backup already differs from the starter. The test checks the
operator's reviewed tree against that backup, declines once, then accepts
the project-specific offer. It waits for two ready revisions, checks the
phone client, restores the first backup from the second registration,
pauses and verifies cleanup. Installation, real Mac prompts, TLS, invites,
provider access, physical handoff and camera scans need separate checks.

## Accept a project offer on the shared beta

Only after the [activation checks](INTEGRATION.md) and operator approval,
use the signed hosted app pinned to `https://hub.test.b4.run`. For the
two-submission exercise, join as above and use a fresh synthetic project.
Use [Review Team](INTEGRATION.md#rehearse-locally) exactly as prepared.
Keep all files unchanged through the first ready preview. The automated
loopback fixture uses a different first tree. The unchanged starter's
first save uses its separate fixed terms.

1. Approve **Start backup…** on the Mac. After **Saved**, expand **Project
   and snapshot IDs** and compare the UUID and digest with **History…**.
   Keep the source unchanged while the operator [reviews this exact
   backup](SUPERVISOR.md#review-a-project-for-the-existing-beta) and opens
   its window. Never copy worker credentials to the Mac.
2. Choose **Review previews…**. Check the folder, service, project ID,
   generation, digest, approved files, US workspace, expiry and cost against
   the operator's review. Stop if the offer is missing, expired or different.
   A backup can continue without previews. For two submissions expect a
   US$0.30 estimate and a 45-minute window starting at preparation.
3. Check **Allow automatic private previews for this project**, choose
   **Request previews…** and confirm the Mac prompt. Enabling saves a new
   revision of the same tree. Wait for **ready** and have the operator
   match the receipt before editing. For a one-submission offer, skip the
   edit. For two submissions in Review Team, edit only the prompt in
   `src/app/ops/review_queue/index.ts` if listed. Verify the replacement's
   digest and **ready** status. The [phone view](PHONE.md) is optional.
   A rollback also uses a submission.
4. Use **History… → Restore…** on the writer Mac. Select the first saved
   revision and a fresh folder outside the watched project.
   Confirm the original digest, no watcher on the copy and the newer head
   still serving. Choose **Pause…** on the writer and wait for a confirmed
   pause and disabled phone status. Ask the operator to close and drain
   this window, check the receipts and verify provider cleanup before logout.

The [legacy isolated HTTPS test](BETA.md#automated-acceptance)
`HostedBetaAcceptanceTests/twoMacsAndPhone` uses a preassigned project
and an edited generation 2. It refuses the shared Hub before reading an
invite. Never use its enrollment files or activation steps for this beta.

## Operator SSH rehearsal

The remaining instructions cover only the separate ad hoc Debug build
on the operator’s Mac. Its loopback listener needs the SSH tunnel.

### Build and verify offline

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

### Connect and enroll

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

### Try a backup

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

### Future two-Mac validation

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

### Diagnose and finish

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

Keep this operator rehearsal bundle local. Only the separately signed,
notarized HTTPS build above is intended for invited testers.
