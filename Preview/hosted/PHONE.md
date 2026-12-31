# Check a private preview on iPhone or iPad

**B4 Status** is a separate iOS 26 app for the hosted private beta. It reads
the latest project generation and its preview job from the beta service, even
when the Mac is asleep. A sleeping Mac cannot upload more edits. The existing
Agent Workspace app still uses its normal pairing and chat relay.

## Check a project

1. Open the hosted Mac app with a project already saved to the beta service.
   Go to **Settings → B4 projects → Project sync…**. Choose **Show phone code…**
   for that project, check the service and tap **Create code**. Keep the code
   private. Anyone with it can read that project's status until it expires or the service revokes it.
2. In B4 Status check that the displayed service matches your Mac. Tap
   **Scan QR code** and point the camera at that Mac. If there is no camera
   or permission is denied, dismiss the scanner, choose **Reveal for manual
   entry** on the Mac and enter all 47 characters in **Phone code**,
   starting with `b4s_`. A valid scan fills the secure field. Tap **View
   status** to send the first request. An invitation or pairing link will not work.
   Avoid putting the code in a link, a screenshot, logs or shell arguments.
3. Match the project ID and generation to the Mac. **No preview requested**
   means the current generation has no preview job. A failed or pending job
   can leave an earlier preview serving. **Preview ready** reports the recorded
   job result. The phone does not probe the provider.
4. Tap **Refresh** for a new observation. The view shows the service's
   observation time, its age and the access deadline. After a minute it
   suggests refreshing. Returning from the background checks access again
   before revealing the summary. A connection failure keeps the last
   observation visible with a warning until access ends. If the first
   check fails, reconnect and enter the code again.
5. Tap **Forget code** to clear this phone immediately. A new code on the Mac
   replaces the earlier one. Online phones learn of revocation at the next
   check. Offline phones can retain a previously observed status until the
   original 15-minute window ends. The phone hides the scanner and summary
   when inactive. Backgrounding clears unfinished entries and cancels
   pending checks. Quitting or a protected-data lock notification discards
   the session. If prompted after unlocking, enter a current code again.

## Build for the private beta

Use Xcode 26.6 and XcodeGen from the app repository root. Set `origin` to
the reviewed HTTPS origin of the same service used by the hosted Mac.
The shared allowlist accepts `https://hub.test.b4.run`,
`https://preview.test.b4.run` and an HTTPS Ohio API Gateway hostname with a
ten-character lowercase alphanumeric API ID. Confirm the operator has
enabled project status on that service before issuing a build.
Omit paths, ports, query strings and trailing slashes. An unconfigured or
invalid build disables all requests.

```sh
B4APP_TEST_JOBS=2 ./Scripts/test-swift.sh --filter PhonePreviewStatus
xcodegen generate --spec Preview/hosted/phone/project.yml
project=Preview/hosted/phone/B4Status.xcodeproj
pins="$project/project.xcworkspace/xcshareddata/swiftpm"
mkdir -p "$pins"
cp Package.resolved "$pins/"
xcodebuild build -project "$project" -scheme B4Status -configuration Debug \
  -destination 'generic/platform=iOS Simulator' -jobs 2 \
  -onlyUsePackageVersionsFromResolvedFile B4_HOSTED_ORIGIN="${origin:?Set the private beta origin}"
```

For an authorized physical test, open the generated project and select the
B4Status target. Set the `B4_HOSTED_ORIGIN` build setting to that same
origin and select the approved signing team before running on the device.
This target has its own bundle ID, `com.cacheplane.b4app.hosted.status`.
It has no app group, push entitlement, background refresh or URL scheme.
A Simulator build alone leaves signing, camera behavior, spoken VoiceOver
output and physical lock and resume behavior unverified.

## Run the isolated UI checks

Generate the project and copy the package pins as above. Use a disposable
simulator, supplying an available device type and runtime if yours differ.
This test scheme builds a separate Simulator-only app. It runs the same
screen, secure field and HTTP client against an in-memory URL protocol.
Two buttons supply QR payloads instead of a camera. No service, account,
camera permission, live code or signing profile is required.

```sh
(
  set -eu
  device=$(xcrun simctl create "B4 Status check $$" \
    com.apple.CoreSimulator.SimDeviceType.iPhone-17-Pro \
    com.apple.CoreSimulator.SimRuntime.iOS-26-5)
  trap 'xcrun simctl shutdown "$device" || true; xcrun simctl delete "$device"' EXIT
  python3 Scripts/wait_layout_boot.py "$device"
  xcodebuild test -project Preview/hosted/phone/B4Status.xcodeproj \
    -scheme B4StatusHarness -configuration Debug -jobs 2 \
    -destination "platform=iOS Simulator,id=$device" -parallel-testing-enabled NO \
    -onlyUsePackageVersionsFromResolvedFile
)
```

The UI suite exercises invalid and valid QR handoffs, explicit consent,
manual entry, clearing a draft on background, a foreground check, an offline
observation, a failure, a newer generation, access denial, the largest text
size and simulated loss of protected data. It checks the accessibility tree.
The physical checks below still require an authorized tester.

## What to verify

- Use a synthetic project. Refresh during a preview and compare the
  generation and job state with the service. Try a backup-only generation.
  Check large text and VoiceOver on both iPhone and iPad. Confirm the reader
  announces invalid scans, the state with its generation, a failed refresh
  and ended access. Check that the code itself is never announced.
- Deny camera permission and try manual entry. Restore permission and scan
  from the Mac screen. Open the app switcher during a scan and again while
  viewing status. Confirm neither the camera nor status appears in the
  snapshot. Lock during a read, then unlock after protected data becomes
  unavailable. Verify that no previous status or draft returns.
- After a successful read, disable connectivity and tap **Refresh**.
  Check the warning, unchanged timestamp and advancing age. Reconnect
  and check again. Replace the code on the Mac and confirm the next
  refresh clears the old view. Repeat after revoking the issuing Mac session,
  while offline through expiry and after putting the app in the background.
- Confirm a regular pairing link and enrollment code are rejected locally.
  The only status request is `GET /v1/phone/status` with a bearer header.
  A scan cannot select the destination. The client refuses redirects,
  uses an ephemeral session and retains only the code and a typed summary
  in memory. The summary contains a project UUID, generation, preview state,
  observation time and expiration time. There is no deployment, source,
  account management or chat action on this screen.
- Record elapsed time from opening B4 Status to the first correct generation,
  whether the tester finished unaided, the fallback used and any help they
  needed. Keep credentials, QR images and project identifiers out of notes.
