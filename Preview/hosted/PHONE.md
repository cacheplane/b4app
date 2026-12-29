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
2. In B4 Status tap **Scan QR code**. If the camera is unavailable, reveal
   the code on the Mac and enter it in **Phone code**. Check that the
   displayed service matches the beta build on your Mac. Tap **View status**.
   Avoid putting the code in a link, a screenshot, logs or shell arguments.
3. Match the project ID and generation to the Mac. **No preview requested**
   means the current generation has no preview job. A failed or pending job
   can leave an earlier preview serving. **Preview ready** reports the recorded
   job result. The phone does not probe the provider.
4. Tap **Refresh** for a new observation. The view shows when the service
   checked the job and how old that observation is. A failed refresh leaves
   the last observation visible with a warning until access ends. If the
   first check fails, reconnect and enter the code again.
5. Tap **Forget code** to clear this phone immediately. A new code on the Mac
   replaces the earlier one. Online phones learn of revocation at the next
   check. Offline phones can retain a previously observed status until the
   original 15-minute window ends. Quitting the app discards its session.

## Build for the private beta

Use Xcode 26.6 and XcodeGen from the app repository root. Set `origin` to
the reviewed HTTPS origin of the same service used by the hosted Mac.
The only accepted forms are `https://preview.test.b4.run` and an HTTPS Ohio
API Gateway hostname with a ten-character lowercase alphanumeric API ID.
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
A Simulator build alone leaves signing, QR scanning, VoiceOver and device
lock and resume behavior unverified.

## What to verify

- Use a synthetic project. Refresh during a preview and compare the
  generation and job state with the service. Try a backup-only generation.
  Check large text and VoiceOver on both iPhone and iPad.
- After a successful read, disable connectivity and tap **Refresh**.
  Check the warning, unchanged timestamp and advancing age. Reconnect
  and check again. Replace the code on the Mac and confirm the next
  refresh clears the old view. Repeat while offline through expiry and
  after putting the app in the background.
- Confirm a regular pairing link and enrollment code are rejected locally.
  The only status request is `GET /v1/phone/status` with a bearer header.
  A scan cannot select the destination. The client refuses redirects,
  uses an ephemeral session and retains only the code and a typed summary
  in memory. The summary contains a project UUID, generation, preview state,
  observation time and expiration time. There is no deployment, source,
  account management or chat action on this screen.
