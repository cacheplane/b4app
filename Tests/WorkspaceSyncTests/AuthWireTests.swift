import Foundation
import Testing
import WorkspaceProtocol

@testable import WorkspaceSync

/// `Tests/Fixtures/sync/auth.json` is read by the hub's Rust suite too (`auth_fixture.rs`): each
/// example is what the hub accepts or answers, so a renamed field breaks one suite or the other.
@Suite struct AuthWireTests {
  private func fixtureURL(file: StaticString = #filePath) -> URL {
    URL(fileURLWithPath: "\(file)")
      .deletingLastPathComponent().deletingLastPathComponent()
      .appendingPathComponent("Fixtures/sync/auth.json")
  }

  private func example(_ name: String) throws -> JSONValue {
    let all = try JSONCoding.decoder.decode([String: JSONValue].self, from: Data(contentsOf: fixtureURL()))
    return try #require(all[name], "auth.json has no \"\(name)\"")
  }

  /// Decodes the example into `T` and encodes it again: the result must be the example, key for key.
  @discardableResult
  private func roundTrips<T: Codable>(_ type: T.Type, _ name: String) throws -> T {
    let expected = try example(name)
    let typed = try JSONCoding.decoder.decode(T.self, from: JSONCoding.encoder.encode(expected))
    let encoded = try JSONCoding.decoder.decode(JSONValue.self, from: JSONCoding.encoder.encode(typed))
    #expect(encoded == expected, "\"\(name)\" does not round-trip through \(T.self)")
    return typed
  }

  @Test func configRoundTrips() throws {
    let config = try roundTrips(AuthConfig.self, "config")
    #expect(config.passkeys.rpId == "local.b4.run")
    #expect(config.apple == AuthConfig.Apple(native: false, web: false))
    #expect(config.signup == .open)
  }

  @Test func passkeyBeginRoundTrips() throws {
    let begun = try roundTrips(PasskeyBeginResponse.self, "passkeyBegin")
    #expect(begun.ceremonyId == "c2e88745-66c2-4506-be08-ca0fc040b6d1")
    #expect(begun.authentication["publicKey"]?["rpId"] == "local.b4.run")
    #expect(begun.registration?["publicKey"]?["rp"]?["name"] == "Agent Workspace")
  }

  @Test func passkeyBeginWithoutRegistrationWhenSignupIsClosed() throws {
    let json = Data(#"{"ceremonyId":"c","authentication":{"publicKey":{}}}"#.utf8)
    let begun = try JSONCoding.decoder.decode(PasskeyBeginResponse.self, from: json)
    #expect(begun.registration == nil)
    let encoded = try JSONCoding.decoder.decode(JSONValue.self, from: JSONCoding.encoder.encode(begun))
    #expect(encoded["registration"] == nil)
  }

  @Test func passkeyFinishVariantsRoundTrip() throws {
    let assertion = try roundTrips(PasskeyFinishRequest.self, "passkeyFinishAssertion")
    #expect(assertion.assertion != nil && assertion.attestation == nil)
    #expect(assertion.device.deviceId == "01a19a2b-bbc9-744f-9b64-011001ab330e")
    // A Mac sends the devices of every account it knows; the hub reuses the first that is the user's.
    #expect(assertion.device.candidateDeviceIds?.count == 2)

    let attestation = try roundTrips(PasskeyFinishRequest.self, "passkeyFinishAttestation")
    #expect(attestation.attestation != nil && attestation.assertion == nil)
    #expect(attestation.device == DeviceSpec(deviceName: "Brian's iPhone", platform: "ios"))
  }

  @Test func authSessionRoundTrips() throws {
    let session = try roundTrips(AuthSession.self, "authSession")
    #expect(session.needsOnboarding)
    #expect(session.org == OrgInfo(slug: "o-tv5nbqu3", name: "My Org"))
    #expect(session.user == UserInfo(username: "u-afbtapky", displayName: ""))
    #expect(session.userId == "01a19a2b-bbb0-7c2e-8d1f-3a4b5c6d7e8f")
    #expect(!session.description.contains(session.token))
  }

  @Test func profileRequestRoundTrips() throws {
    #expect(try roundTrips(ProfileRequest.self, "profileRequest").fullName == "Brian Love")
  }

  @Test func meRoundTripsWithIdentities() throws {
    let me = try roundTrips(MeResponse.self, "me")
    #expect(me.user.displayName == "Brian Love" && me.fullName == "Brian Love")
    #expect(me.onboarded)
    #expect(me.userId == "01a19a2b-bbb0-7c2e-8d1f-3a4b5c6d7e8f")
    #expect(me.orgId == "01a19a2b-bba0-7c2e-8d1f-3a4b5c6d7e8f")
    #expect(me.identities.map(\.kind) == ["passkey", "apple"])
    #expect(me.identities[0].lastUsedAt == "2026-11-01T10:00:00.000000Z")
    #expect(me.identities[1].lastUsedAt == nil && me.identities[1].name == "x7k2@privaterelay.appleid.com")
  }

  @Test func meKeepsExplicitNullsTheHubSends() throws {
    // Before onboarding the hub answers `fullName: null`; an identity never used has `lastUsedAt: null`
    // and an unnamed one `name: null`. The encoder writes them back as null, not as missing keys.
    let json = Data(
      #"""
      {"deviceId":"d","deviceName":"Mac","platform":"macos","org":{"slug":"o","name":"O"},
       "user":{"username":"u","displayName":"","fullName":null},"createdAt":"2026-11-01T09:00:00.000000Z",
       "onboarded":false,
       "identities":[{"id":"i","kind":"passkey","name":null,"createdAt":"2026-11-01T09:00:00.000000Z","lastUsedAt":null}]}
      """#.utf8)
    let me = try JSONCoding.decoder.decode(MeResponse.self, from: json)
    #expect(me.fullName == nil && !me.onboarded)
    let expected = try JSONCoding.decoder.decode(JSONValue.self, from: json)
    let encoded = try JSONCoding.decoder.decode(JSONValue.self, from: JSONCoding.encoder.encode(me))
    #expect(encoded == expected)
  }

  @Test func meFromAHubBeforeSignInStillDecodes() throws {
    // The enrollment-era answer has none of the account fields; the user counts as onboarded.
    let json = Data(
      #"""
      {"deviceId":"d","deviceName":"Mac","platform":"macos","org":{"slug":"o","name":"O"},
       "user":{"username":"u","displayName":"U"},"createdAt":"2026-10-31T12:00:00.000000Z"}
      """#.utf8)
    let me = try JSONCoding.decoder.decode(MeResponse.self, from: json)
    #expect(me.onboarded && me.fullName == nil && me.identities.isEmpty)
    #expect(me.orgId == nil && me.userId == nil)
  }

  @Test func meDecodesWithAndWithoutEntitlementsAndUsage() throws {
    let account = #"""
      "deviceId":"d","deviceName":"Mac","platform":"macos","org":{"slug":"o","name":"O"},
      "user":{"username":"u","displayName":"U"},"createdAt":"2026-12-30T12:00:00.000000Z"
      """#
    let older = try JSONCoding.decoder.decode(MeResponse.self, from: Data("{\(account)}".utf8))
    #expect(older.entitlements == nil && older.usage == nil)

    let json = Data(
      """
      {\(account),
       "entitlements":{"storage.retainedBytes":26843545600,"history.servedDays":null},
       "usage":{"storedBytes":1234,"recountedAt":"2026-12-30T11:00:00.000000Z"}}
      """.utf8)
    let me = try JSONCoding.decoder.decode(MeResponse.self, from: json)
    #expect(me.entitlements?["storage.retainedBytes"] == .some(.some(26_843_545_600)))
    // Present and null (no limit), which is not the same as absent.
    #expect(me.entitlements?["history.servedDays"] == .some(.none))
    #expect(me.entitlements?.keys.contains("history.servedDays") == true)
    #expect(me.usage?.storedBytes == 1234)
    #expect(me.usage?.recountedAt == "2026-12-30T11:00:00.000000Z")
    #expect(try JSONCoding.decoder.decode(MeResponse.self, from: JSONCoding.encoder.encode(me)) == me)

    let neverRecounted = Data(#"{\#(account),"usage":{"storedBytes":0,"recountedAt":null}}"#.utf8)
    let fresh = try JSONCoding.decoder.decode(MeResponse.self, from: neverRecounted)
    #expect(fresh.usage == MeResponse.Usage(storedBytes: 0, recountedAt: nil))
  }

  /// `me()` admits the Mac's sync, so a value this build cannot read must not fail the answer.
  @Test(
    arguments: [
      // A value that is neither an integer nor null is dropped; the others stay, null included.
      (#""entitlements":{"a":1.5,"b":2,"c":null}"#, ["b": 2, "c": nil], nil),
      (#""entitlements":{"a":9223372036854775808,"b":9223372036854775807}"#, ["b": Int.max], nil),
      (#""entitlements":{"a":"12","b":2,"d":{},"e":true}"#, ["b": 2], nil),
      (#""entitlements":[1,2],"usage":{"storedBytes":7}"#, nil, MeResponse.Usage(storedBytes: 7)),
      (#""entitlements":{"b":2},"usage":{"storedBytes":"7"}"#, ["b": 2], nil),
      (#""entitlements":null,"usage":[]"#, nil, nil),
      // Drift can take the number below zero.
      (#""usage":{"storedBytes":-5}"#, nil, MeResponse.Usage(storedBytes: -5)),
    ] as [(String, [String: Int?]?, MeResponse.Usage?)])
  func meDecodesWhateverEntitlementsAndUsageHold(
    fields: String, entitlements: [String: Int?]?, usage: MeResponse.Usage?
  ) throws {
    let json = Data(
      """
      {\(fields),"deviceId":"d","userId":"id-1","orgId":"org-1","deviceName":"Mac","platform":"macos",
       "org":{"slug":"o","name":"O"},"user":{"username":"u","displayName":"U","fullName":"Una"},
       "createdAt":"2026-12-30T12:00:00.000000Z","onboarded":false,
       "identities":[{"id":"i","kind":"passkey","name":null,
         "createdAt":"2026-12-30T12:00:00.000000Z","lastUsedAt":null}]}
      """.utf8)
    let me = try JSONCoding.decoder.decode(MeResponse.self, from: json)
    #expect(me.entitlements == entitlements)
    #expect(me.usage == usage)
    #expect(me.deviceId == "d" && me.userId == "id-1" && me.orgId == "org-1")
    #expect(me.deviceName == "Mac" && me.platform == "macos" && me.org.slug == "o")
    #expect(me.user.username == "u" && me.fullName == "Una" && !me.onboarded)
    #expect(me.identities.map(\.id) == ["i"])
  }

  @Test func identityRoundTrips() throws {
    let identity = try roundTrips(Identity.self, "identity")
    #expect(identity.kind == "passkey" && identity.lastUsedAt == nil)
  }

  @Test func addPasskeyRoundTrips() throws {
    let begun = try roundTrips(AddPasskeyBeginResponse.self, "addPasskeyBegin")
    #expect(begun.registration["publicKey"]?["excludeCredentials"]?.arrayValue?.count == 1)
    let finish = try roundTrips(AddPasskeyFinishRequest.self, "addPasskeyFinish")
    #expect(finish.ceremonyId == begun.ceremonyId)
  }

  @Test func enrollRoundTrips() throws {
    let request = try roundTrips(EnrollRequest.self, "enrollRequest")
    #expect(request.platform == "ios")
    // An enrollment offers the devices this client has, as a sign-in does.
    #expect(request.deviceId == "01a19a2b-bbc9-744f-9b64-011001ab330e")
    #expect(request.candidateDeviceIds == ["01a19a2b-bbc9-744f-9b64-011001ab3310"])
    #expect(try roundTrips(EnrollResponse.self, "enrollResponse").user.username == "blove")
  }

  @Test func appleRoundTrips() throws {
    let begin = try roundTrips(AppleBeginRequest.self, "appleBeginRequest")
    #expect(begin.scheme == "b4app-local" && begin.verifierHash?.count == 64)
    #expect(begin.httpsCallback == true)
    let begun = try roundTrips(AppleBeginResponse.self, "appleBeginResponse")
    #expect(begun.ceremonyId == "5b0f1f3e-2d0c-4f6a-9a51-6c2d8e7f4b10")
    #expect(begun.callback == "https://local.b4.run/app/auth/apple")
    let native = try roundTrips(AppleNativeRequest.self, "appleNativeRequest")
    #expect(native.fullName == "Brian Love" && native.device.platform == "ios")
    let link = try roundTrips(AppleLinkNativeRequest.self, "appleLinkNativeRequest")
    #expect(link.ceremonyId == begun.ceremonyId)
    let linkHandoff = try roundTrips(AppleLinkHandoffRequest.self, "appleLinkHandoffRequest")
    #expect(!"\(linkHandoff)".contains(linkHandoff.verifier))
    let handoff = try roundTrips(HandoffRequest.self, "handoffRequest")
    #expect(handoff.device.deviceId == "01a19a2b-bbc9-744f-9b64-011001ab330e")
    #expect(handoff.device.candidateDeviceIds?.count == 2)
  }

  @Test func mergeRefusedRoundTripsWithItsReason() throws {
    let body = try roundTrips(HubErrorBody.self, "mergeRefused")
    #expect(body.error.details?.code == "merge_refused")
    #expect(body.error.details?.reason == "same_account")
  }

  @Test func anUnknownPasskeyRoundTripsWithItsReason() throws {
    let body = try roundTrips(HubErrorBody.self, "credentialUnknown")
    #expect(body.error.details?.code == "credential_rejected")
    #expect(body.error.details?.reason == HubError.unknownCredential)
  }

  /// D-150's routes: the passkey step-up's begin and finish, the native Apple step-up, the grant, and
  /// the refusal of a change that lacks one.
  @Test func stepUpTypesRoundTrip() throws {
    let begun = try roundTrips(StepUpBeginResponse.self, "stepUpBegin")
    #expect(begun.authentication["publicKey"]?["userVerification"] == "required")
    let allowed = try WebAuthnJSONProbe.allowCredentials(begun.authentication)
    #expect(allowed == ["eclhATwh80g_tlpqAfIW55BFNYxFT4gumxfiBNbXvzM"])

    let finish = try roundTrips(StepUpFinishRequest.self, "stepUpFinish")
    #expect(finish.ceremonyId == begun.ceremonyId)
    #expect(!finish.description.contains("signature"))

    let native = try roundTrips(StepUpAppleNativeRequest.self, "stepUpAppleNative")
    #expect(!native.description.contains(native.identityToken))

    let grant = try roundTrips(StepUpResponse.self, "stepUpResponse")
    #expect(!grant.description.contains(grant.stepUp))
    #expect(grant.expiresAt.hasSuffix("Z"))

    let refused = try roundTrips(HubErrorBody.self, "stepUpRequired")
    #expect(refused.error.details?.code == "step_up_required")
    #expect(refused.error.details?.methods == ["passkey"])
  }

  /// D-151: an operator's enrollment code confirms it's you. Neither the wire body nor the protocol's
  /// confirmation ever describes the code.
  @Test func stepUpCodeRoundTripsAndNeverDescribesTheCode() throws {
    let request = try roundTrips(StepUpCodeRequest.self, "stepUpCode")
    #expect(!request.code.isEmpty)
    #expect(!request.description.contains(request.code))
    #expect(!String(reflecting: request).contains(request.code))
    let proof = AccountStepUp.enrollmentCode(" \(request.code)\n")
    #expect(proof.enrollmentCode == request.code)
    #expect(proof.description == "AccountStepUp(enrollmentCode, <redacted>)")
    #expect(!String(reflecting: proof).contains(request.code))
  }

  /// D-170: a paired phone asks whether a pairing link's code is its own account's before offering to
  /// pair. The request never describes the code.
  @Test func pairingCodeCheckRoundTripsAndNeverDescribesTheCode() throws {
    let request = try roundTrips(PairingCodeCheckRequest.self, "pairingCodeCheck")
    #expect(request.code.count == 8)
    #expect(!request.description.contains(request.code))
    #expect(!String(reflecting: request).contains(request.code))
    let answer = try roundTrips(PairingCodeCheckResponse.self, "pairingCodeCheckResponse")
    #expect(answer.sameAccount)
  }

  @Test func deviceSpecLeavesOutAbsentCandidates() throws {
    let spec = DeviceSpec(deviceName: "Mac", platform: "macos", deviceId: "d")
    let encoded = try JSONCoding.decoder.decode(JSONValue.self, from: JSONCoding.encoder.encode(spec))
    #expect(encoded == ["deviceName": "Mac", "platform": "macos", "deviceId": "d"])
  }

  // The native flow's begin body is empty, and an absent `fullName` is left out.
  @Test func appleTypesOmitWhatIsAbsent() throws {
    let empty = try JSONCoding.decoder.decode(
      JSONValue.self, from: JSONCoding.encoder.encode(AppleBeginRequest()))
    #expect(empty == [:])

    let native = AppleNativeRequest(
      ceremonyId: "c", identityToken: "jwt", authorizationCode: "code", fullName: nil,
      device: DeviceSpec(deviceName: "iPhone", platform: "ios"))
    let nativeJSON = try JSONCoding.decoder.decode(
      JSONValue.self, from: JSONCoding.encoder.encode(native))
    #expect(
      nativeJSON == [
        "ceremonyId": "c", "identityToken": "jwt", "authorizationCode": "code",
        "device": ["deviceName": "iPhone", "platform": "ios"],
      ])

    let handoff = HandoffRequest(
      handoff: "h", verifier: "v", device: DeviceSpec(deviceName: "Mac", platform: "macos"))
    let handoffJSON = try JSONCoding.decoder.decode(
      JSONValue.self, from: JSONCoding.encoder.encode(handoff))
    #expect(
      handoffJSON == [
        "handoff": "h", "verifier": "v", "device": ["deviceName": "Mac", "platform": "macos"],
      ])
  }

  @Test func secretsNeverReachADescription() throws {
    let session = try roundTrips(AuthSession.self, "authSession")
    let assertion = try roundTrips(PasskeyFinishRequest.self, "passkeyFinishAssertion")
    let add = try roundTrips(AddPasskeyFinishRequest.self, "addPasskeyFinish")
    let native = AppleNativeRequest(
      ceremonyId: "c", identityToken: "jwt-secret", authorizationCode: "code-secret", fullName: nil,
      device: DeviceSpec(deviceName: "iPhone", platform: "ios"))
    let handoff = HandoffRequest(
      handoff: "handoff-secret", verifier: "verifier-secret",
      device: DeviceSpec(deviceName: "Mac", platform: "macos"))
    let link = AppleLinkNativeRequest(
      ceremonyId: "c", identityToken: "jwt-secret", authorizationCode: "code-secret")
    let renderings: [String] = [
      "\(link)", String(reflecting: link),
      "\(session)", String(reflecting: session), "\(assertion)", String(reflecting: assertion),
      "\(add)", String(reflecting: add), "\(native)", String(reflecting: native), "\(handoff)",
      String(reflecting: handoff),
      "\(EnrollResponse(deviceId: "d", token: "enroll-secret", org: OrgInfo(slug: "o", name: "O"), user: UserInfo(username: "u", displayName: "U")))",
    ]
    for text in renderings {
      for secret in [
        session.token, "jwt-secret", "code-secret", "handoff-secret", "verifier-secret", "enroll-secret",
        "MEQCIGklL9n40zPU8qpmqh87qoiM38rhhWZcTMTtaPB", "o2NmbXRkbm9uZWdhdHRTdG10oGhh",
      ] {
        #expect(!text.contains(secret), "\(text) leaks \(secret)")
      }
    }
  }

  @Test func errorCodesCoverTheSignInRefusals() {
    let names = [
      "signup_closed", "ceremony_expired", "credential_rejected", "last_identity", "merge_refused",
      "shared_org", "signed_out", "work_running", "rate_limited",
    ]
    for name in names {
      #expect(ErrorCode(rawValue: name) != nil, "ErrorCode has no \(name)")
    }
  }
}

/// The ids in WebAuthn options' `allowCredentials` (WorkspaceSync does not link WorkspaceUI's reader).
private enum WebAuthnJSONProbe {
  static func allowCredentials(_ options: JSONValue) throws -> [String] {
    guard case .array(let descriptors)? = options["publicKey"]?["allowCredentials"] else { return [] }
    return descriptors.compactMap { $0["id"]?.stringValue }
  }
}
