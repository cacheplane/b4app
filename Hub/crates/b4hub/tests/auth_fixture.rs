//! The contract `Tests/Fixtures/sync/auth.json` holds with the Swift client (`AuthWireTests`).
//! Each request example must deserialise into the hub's own request type, and each response
//! example must be what the hub's response type serialises, or (for the answers the routes build
//! as JSON) have the shape the running route answers. A renamed field breaks this suite or the
//! Swift one.
//!
//! The typed checks need no database. The last test runs the routes, so it needs
//! `source <(../scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use axum::http::StatusCode;
use b4hub::config::Signup;
use b4hub::routes::apple::{
    AppleBeginRequest, AppleBeginResponse, AppleLinkHandoffRequest, AppleLinkNativeRequest,
    AppleNativeRequest, AppleStepUpNativeRequest, HandoffRequest, SCHEMES,
};
use b4hub::routes::auth::{
    AuthConfigResponse, AuthSession, PasskeyBeginResponse, PasskeyFinishRequest,
};
use b4hub::routes::enroll::EnrollRequest;
use b4hub::routes::me::{AddPasskeyBeginResponse, AddPasskeyFinishRequest, ProfileRequest};
use b4hub::routes::pairing::{PairingCodeCheckRequest, PairingCodeCheckResponse};
use b4hub::routes::step_up::{
    StepUpBeginResponse, StepUpCodeRequest, StepUpFinishRequest, StepUpResponse,
};
use b4hub_db::accounts::{self, Identity, Principal};
use b4hub_db::{devices, orgs};
use common::authenticator::Authenticator;
use common::{config, Hub, ORIGIN};
use serde::de::DeserializeOwned;
use serde::Serialize;
use serde_json::{json, Value};
use sqlx::PgPool;
use webauthn_rs::prelude::{PublicKeyCredential, RegisterPublicKeyCredential};

const FIXTURE: &str = include_str!("../../../../Tests/Fixtures/sync/auth.json");

fn example(name: &str) -> Value {
    let fixture: Value = serde_json::from_str(FIXTURE).expect("auth.json is JSON");
    fixture
        .get(name)
        .unwrap_or_else(|| panic!("auth.json has no \"{name}\""))
        .clone()
}

/// Deserialises `name` into `T`, then serialises it back: what the hub would send is what the
/// fixture holds, key for key.
fn round_trips<T: DeserializeOwned + Serialize>(name: &str) -> T {
    let expected = example(name);
    let typed: T = serde_json::from_value(expected.clone())
        .unwrap_or_else(|error| panic!("\"{name}\" is not the hub's type: {error}"));
    assert_eq!(
        serde_json::to_value(&typed).unwrap(),
        expected,
        "\"{name}\" does not round-trip through the hub's type"
    );
    typed
}

#[test]
fn config_matches_the_hub_type() {
    let config: AuthConfigResponse = round_trips("config");
    assert_eq!(config.passkeys.rp_id, "local.b4.run");
    assert_eq!(config.signup, Signup::Open);
}

#[test]
fn passkey_begin_matches_the_hub_type() {
    let begun: PasskeyBeginResponse = round_trips("passkeyBegin");
    assert!(begun.registration.is_some());
}

#[test]
fn passkey_finish_variants_match_the_hub_type() {
    let assertion: PasskeyFinishRequest = round_trips("passkeyFinishAssertion");
    assert!(assertion.assertion.is_some() && assertion.attestation.is_none());
    assert!(assertion.device.device_id.is_some());
    assert_eq!(
        assertion.device.candidate_device_ids.as_ref().map(Vec::len),
        Some(2),
        "a Mac sends the devices of every account it knows"
    );
    // The opaque payload is a real WebAuthn response, not just any JSON.
    serde_json::from_value::<PublicKeyCredential>(assertion.assertion.unwrap())
        .expect("the assertion example is a PublicKeyCredential");

    let attestation: PasskeyFinishRequest = round_trips("passkeyFinishAttestation");
    assert!(attestation.attestation.is_some() && attestation.assertion.is_none());
    assert!(attestation.device.device_id.is_none());
    assert!(attestation.device.candidate_device_ids.is_none());
    serde_json::from_value::<RegisterPublicKeyCredential>(attestation.attestation.unwrap())
        .expect("the attestation example is a RegisterPublicKeyCredential");
}

#[test]
fn auth_session_matches_the_hub_type() {
    let session: AuthSession = round_trips("authSession");
    assert!(session.needs_onboarding);
    assert_eq!(
        session.user_id.to_string(),
        example("me")["userId"].as_str().unwrap(),
        "the session and `me` name the same user"
    );
}

#[test]
fn profile_request_matches_the_hub_type() {
    let request: ProfileRequest = round_trips("profileRequest");
    assert_eq!(request.full_name, "Brian Love");
}

#[test]
fn add_passkey_matches_the_hub_types() {
    let begun: AddPasskeyBeginResponse = round_trips("addPasskeyBegin");
    assert_eq!(
        serde_json::to_value(&begun.registration).unwrap()["publicKey"]["rp"]["id"],
        "local.b4.run"
    );
    let finish: AddPasskeyFinishRequest = round_trips("addPasskeyFinish");
    serde_json::from_value::<RegisterPublicKeyCredential>(finish.attestation)
        .expect("the attestation example is a RegisterPublicKeyCredential");
}

#[test]
fn enroll_request_matches_the_hub_type() {
    // `EnrollRequest` only deserialises, and denies unknown fields.
    let request: EnrollRequest = serde_json::from_value(example("enrollRequest")).unwrap();
    assert_eq!(request.code, "ABCD2345");
    assert_eq!(request.device_name, "Brian's iPhone");
    assert_eq!(request.platform, "ios");
    // An enrollment offers the devices this client has, as a sign-in does.
    assert!(request.device_id.is_some());
    assert_eq!(request.candidate_device_ids.as_ref().map(Vec::len), Some(1));
}

#[test]
fn apple_types_match_the_hub_types() {
    let begin: AppleBeginRequest = round_trips("appleBeginRequest");
    assert!(SCHEMES.contains(&begin.scheme.as_deref().unwrap()));
    assert_eq!(begin.verifier_hash.unwrap().len(), 64);
    assert_eq!(begin.https_callback, Some(true));
    // The native flow's begin body is empty, which is the default.
    assert_eq!(
        serde_json::to_value(AppleBeginRequest::default()).unwrap(),
        json!({})
    );

    let begun: AppleBeginResponse = round_trips("appleBeginResponse");
    assert!(!begun.nonce.is_empty());
    assert_eq!(
        begun.callback.as_deref(),
        Some("https://local.b4.run/app/auth/apple")
    );

    let native: AppleNativeRequest = round_trips("appleNativeRequest");
    assert_eq!(native.full_name.as_deref(), Some("Brian Love"));
    assert_eq!(native.device.platform, "ios");
    assert!(!format!("{native:?}").contains(&native.identity_token));

    let link: AppleLinkNativeRequest = round_trips("appleLinkNativeRequest");
    assert_eq!(link.ceremony_id, native.ceremony_id);

    let handoff: HandoffRequest = round_trips("handoffRequest");
    assert!(handoff.device.device_id.is_some());
    assert!(handoff.device.candidate_device_ids.is_some());
    assert!(!format!("{handoff:?}").contains(&handoff.verifier));

    // A link's handoff goes to `POST /v1/me/apple/handoff`, which answers an `identity`.
    let link_handoff: AppleLinkHandoffRequest = round_trips("appleLinkHandoffRequest");
    assert!(!format!("{link_handoff:?}").contains(&link_handoff.verifier));
}

#[test]
fn step_up_types_match_the_hub_types() {
    let begun: StepUpBeginResponse = round_trips("stepUpBegin");
    let options = serde_json::to_value(&begun.authentication).unwrap();
    assert_eq!(options["publicKey"]["userVerification"], "required");
    assert_eq!(
        options["publicKey"]["allowCredentials"][0]["type"],
        "public-key"
    );

    let finish: StepUpFinishRequest = round_trips("stepUpFinish");
    assert_eq!(finish.ceremony_id, begun.ceremony_id);
    serde_json::from_value::<PublicKeyCredential>(finish.assertion.clone())
        .expect("the assertion example is a PublicKeyCredential");
    assert!(!format!("{finish:?}").contains("signature"));

    let native: AppleStepUpNativeRequest = round_trips("stepUpAppleNative");
    assert!(!format!("{native:?}").contains(&native.identity_token));

    let code: StepUpCodeRequest = round_trips("stepUpCode");
    assert_eq!(code.code.len(), b4hub_core::tokens::CODE_LENGTH);
    assert!(code
        .code
        .bytes()
        .all(|b| b4hub_core::tokens::CODE_ALPHABET.contains(&b)));
    assert!(!format!("{code:?}").contains(&code.code));

    let answer: StepUpResponse = round_trips("stepUpResponse");
    assert!(!format!("{answer:?}").contains(&answer.step_up));
    assert!(answer.expires_at.ends_with('Z'));
}

#[test]
fn pairing_code_check_types_match_the_hub_types() {
    let request: PairingCodeCheckRequest = round_trips("pairingCodeCheck");
    assert_eq!(request.code.len(), b4hub_core::tokens::CODE_LENGTH);
    assert!(!format!("{request:?}").contains(&request.code));
    let answer: PairingCodeCheckResponse = round_trips("pairingCodeCheckResponse");
    assert!(answer.same_account);
}

// ---- The answers the routes build as JSON ----

/// The JSON type of `value`, for comparing shapes.
fn kind(value: &Value) -> &'static str {
    match value {
        Value::Null => "null",
        Value::Bool(_) => "bool",
        Value::Number(_) => "number",
        Value::String(_) => "string",
        Value::Array(_) => "array",
        Value::Object(_) => "object",
    }
}

/// The timestamps a route answers as null until there is one.
const NULLABLE: [&str; 2] = [".lastUsedAt", ".recountedAt"];

/// Asserts `real` (what a route answered) has the keys and value types of `example` (the
/// fixture). A [`NULLABLE`] one may be a string or null; every other type must match. Every object
/// must have exactly the same keys, and every element of an array is held to the example's first
/// (an empty example array means an empty answer).
fn same_shape(path: &str, real: &Value, example: &Value) {
    match (real, example) {
        (Value::Null, Value::Null) => {}
        (Value::Null, Value::String(_)) | (Value::String(_), Value::Null)
            if NULLABLE.iter().any(|field| path.ends_with(field)) => {}
        (Value::Object(real), Value::Object(example)) => {
            let mut real_keys: Vec<_> = real.keys().collect();
            let mut example_keys: Vec<_> = example.keys().collect();
            real_keys.sort_unstable();
            example_keys.sort_unstable();
            assert_eq!(real_keys, example_keys, "keys at {path}");
            for (key, value) in real {
                same_shape(&format!("{path}.{key}"), value, &example[key]);
            }
        }
        (Value::Array(real), Value::Array(example)) => match example.first() {
            Some(first) => {
                assert!(!real.is_empty(), "{path} is nonempty in the example");
                for (index, value) in real.iter().enumerate() {
                    same_shape(&format!("{path}[{index}]"), value, first);
                }
            }
            None => assert!(real.is_empty(), "{path} is empty in the example"),
        },
        (real, example) => assert_eq!(kind(real), kind(example), "type at {path}"),
    }
}

#[test]
fn shape_rejects_null_in_place_of_a_required_value() {
    assert!(
        std::panic::catch_unwind(|| same_shape("token", &Value::Null, &json!("token"))).is_err()
    );
}

#[test]
fn shape_rejects_an_empty_array_in_place_of_a_nonempty_example() {
    assert!(
        std::panic::catch_unwind(|| same_shape("items", &json!([]), &json!([{"id": "x"}])))
            .is_err()
    );
}

#[test]
fn shape_accepts_only_a_string_or_null_for_the_nullable_timestamps() {
    for path in ["identity.lastUsedAt", "me.usage.recountedAt"] {
        let at = json!("2026-11-01T12:00:00Z");
        same_shape(path, &at, &Value::Null);
        same_shape(path, &Value::Null, &at);
        assert!(
            std::panic::catch_unwind(|| same_shape(path, &json!(42), &Value::Null)).is_err(),
            "{path}"
        );
    }
}

fn bearer(token: &str) -> String {
    format!("Bearer {token}")
}

#[sqlx::test(migrations = false)]
async fn routes_answer_the_shapes_the_fixture_holds(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let hub = Hub::start(app, config(Signup::Open)).await;
    let mut authenticator = Authenticator::new(ORIGIN);

    // Sign-up: the begin answer and the session.
    let begun = hub.post("/v1/auth/passkey/begin", None).await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    same_shape("passkeyBegin", &begun.body, &example("passkeyBegin"));
    let attestation = authenticator.register(&begun.body["registration"]);
    // The request is the fixture's, with the ceremony and the authenticator's response put in.
    let mut finish = example("passkeyFinishAttestation");
    finish["ceremonyId"] = begun.body["ceremonyId"].clone();
    finish["attestation"] = attestation;
    let session = hub.post("/v1/auth/passkey/finish", Some(&finish)).await;
    assert_eq!(session.status, StatusCode::OK, "{}", session.body);
    same_shape("authSession", &session.body, &example("authSession"));
    // Sign-in: the same ceremony shape, with an assertion.
    let begun = hub.post("/v1/auth/passkey/begin", None).await;
    let assertion = authenticator.assert(&begun.body["authentication"]);
    let mut finish = example("passkeyFinishAssertion");
    finish["ceremonyId"] = begun.body["ceremonyId"].clone();
    finish["assertion"] = assertion;
    // The example's `deviceId` names a device of the same user on the same platform: here, the
    // sign-up's (the attestation example's device is an iPhone).
    finish["device"]["deviceId"] = session.body["deviceId"].clone();
    finish["device"]["platform"] = json!("ios");
    let signed_in = hub.post("/v1/auth/passkey/finish", Some(&finish)).await;
    assert_eq!(signed_in.status, StatusCode::OK, "{}", signed_in.body);
    same_shape("authSession", &signed_in.body, &example("authSession"));
    // The device is reused, not made again, and its earlier token is gone: use the new one. The
    // user is the one the sign-up made.
    assert_eq!(signed_in.body["deviceId"], session.body["deviceId"]);
    assert_eq!(signed_in.body["userId"], session.body["userId"]);
    let token = signed_in.body["token"].as_str().unwrap().to_string();
    let auth = bearer(&token);
    let headers = [("authorization", auth.as_str())];
    // A passkey no identity holds: the fixture's refusal, word for word, its reason included.
    let mut stranger = Authenticator::new(ORIGIN);
    let begun = hub.post("/v1/auth/passkey/begin", None).await;
    stranger.register(&begun.body["registration"]);
    let begun = hub.post("/v1/auth/passkey/begin", None).await;
    let mut unknown = example("passkeyFinishAssertion");
    unknown["ceremonyId"] = begun.body["ceremonyId"].clone();
    unknown["assertion"] = stranger.assert(&begun.body["authentication"]);
    let refused = hub.post("/v1/auth/passkey/finish", Some(&unknown)).await;
    assert_eq!(refused.status, StatusCode::UNAUTHORIZED, "{}", refused.body);
    assert_eq!(refused.body, example("credentialUnknown"));
    // A change that needs a step-up, without one: the fixture's refusal, word for word.
    let refused = hub.send("DELETE", "/v1/me", None, &headers).await;
    assert_eq!(refused.status, StatusCode::FORBIDDEN, "{}", refused.body);
    assert_eq!(refused.body, example("stepUpRequired"));

    // The profile request and the `me` answer, with a passkey and an Apple identity.
    let principal = Principal::from(
        devices::authenticate(&hub.state.db, &token)
            .await
            .unwrap()
            .expect("the token authenticates"),
    );
    accounts::add_identity(
        &hub.state.db,
        principal,
        Identity::Apple {
            id: b4hub_core::ids::new_uuid(),
            sub: "001.fixture".into(),
            email: Some("x7k2@privaterelay.appleid.com".into()),
            refresh_enc: None,
        },
    )
    .await
    .unwrap();
    let profile = example("profileRequest");
    let me = hub
        .send("PUT", "/v1/me/profile", Some(&profile), &headers)
        .await;
    assert_eq!(me.status, StatusCode::OK, "{}", me.body);
    same_shape("me", &me.body, &example("me"));
    let me = hub.get("/v1/me", Some(&token)).await;
    same_shape("me", &me.body, &example("me"));
    assert_eq!(me.body["userId"], session.body["userId"]);
    assert_eq!(me.body["orgId"], principal.org_id.to_string());
    assert_eq!(me.body["identities"].as_array().unwrap().len(), 2);

    // A passkey step-up: the begin answer, the finish request, and the grant.
    let begun = hub
        .send("POST", "/v1/me/step-up/passkey/begin", None, &headers)
        .await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    same_shape("stepUpBegin", &begun.body, &example("stepUpBegin"));
    let mut finish = example("stepUpFinish");
    finish["ceremonyId"] = begun.body["ceremonyId"].clone();
    finish["assertion"] = authenticator.assert(&begun.body["authentication"]);
    let granted = hub
        .send(
            "POST",
            "/v1/me/step-up/passkey/finish",
            Some(&finish),
            &headers,
        )
        .await;
    assert_eq!(granted.status, StatusCode::OK, "{}", granted.body);
    same_shape("stepUpResponse", &granted.body, &example("stepUpResponse"));
    let grant = granted.body["stepUp"].as_str().unwrap();

    // Adding a passkey, with the grant: the begin answer and the identity it ends in.
    let stepped = [
        ("authorization", auth.as_str()),
        (common::STEP_UP_HEADER, grant),
    ];
    let added = hub
        .send("POST", "/v1/me/passkeys/begin", None, &stepped)
        .await;
    assert_eq!(added.status, StatusCode::OK, "{}", added.body);
    same_shape("addPasskeyBegin", &added.body, &example("addPasskeyBegin"));
    let mut second = Authenticator::new(ORIGIN);
    let attestation = second.register(&added.body["registration"]);
    let mut finish = example("addPasskeyFinish");
    finish["ceremonyId"] = added.body["ceremonyId"].clone();
    finish["attestation"] = attestation;
    let identity = hub
        .send("POST", "/v1/me/passkeys/finish", Some(&finish), &headers)
        .await;
    assert_eq!(identity.status, StatusCode::OK, "{}", identity.body);
    same_shape("identity", &identity.body, &example("identity"));

    // A step-up with an operator's code: the request's shape, and the grant it answers.
    let mut code = example("stepUpCode");
    code["code"] = json!(devices::create_enrollment_code(
        &admin,
        principal.org_id,
        principal.user_id,
        std::time::Duration::from_secs(600),
    )
    .await
    .unwrap());
    let granted = hub
        .send("POST", "/v1/me/step-up/code", Some(&code), &headers)
        .await;
    assert_eq!(granted.status, StatusCode::OK, "{}", granted.body);
    same_shape("stepUpResponse", &granted.body, &example("stepUpResponse"));

    // Enrollment: an operator-minted code, the request, and the answer.
    let seeded = orgs::seed(
        &admin,
        "cacheplane",
        "Cacheplane",
        "blove",
        "Brian Love",
        "b@example.test",
    )
    .await
    .unwrap();
    let code = devices::create_enrollment_code(
        &admin,
        seeded.org_id,
        seeded.user_id,
        std::time::Duration::from_secs(600),
    )
    .await
    .unwrap();
    let mut request = example("enrollRequest");
    request["code"] = json!(code);
    let enrolled = hub.post("/v1/enroll", Some(&request)).await;
    assert_eq!(enrolled.status, StatusCode::OK, "{}", enrolled.body);
    same_shape("enrollResponse", &enrolled.body, &example("enrollResponse"));

    // A merge the hub refuses: that Mac's own token, with another code of its own org. The
    // fixture's answer, word for word, reason included.
    let again = devices::create_enrollment_code(
        &admin,
        seeded.org_id,
        seeded.user_id,
        std::time::Duration::from_secs(600),
    )
    .await
    .unwrap();
    request["code"] = json!(again);
    let mac_auth = bearer(enrolled.body["token"].as_str().unwrap());
    let refused = hub
        .send(
            "POST",
            "/v1/enroll",
            Some(&request),
            &[("authorization", mac_auth.as_str())],
        )
        .await;
    assert_eq!(refused.status, StatusCode::CONFLICT, "{}", refused.body);
    assert_eq!(refused.body, example("mergeRefused"));

    // The same phone checks that code, which the refusal left unspent, before it would offer to
    // pair (D-170): the request, and the answer word for word. (The example enrollment is an
    // iPhone's.)
    let mut checked = example("pairingCodeCheck");
    checked["code"] = json!(again);
    let answer = hub
        .send(
            "POST",
            "/v1/pairing-codes/check",
            Some(&checked),
            &[("authorization", mac_auth.as_str())],
        )
        .await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.body);
    assert_eq!(answer.body, example("pairingCodeCheckResponse"));
}
