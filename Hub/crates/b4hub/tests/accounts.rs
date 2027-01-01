//! The signed-in account's own routes: the profile (`PUT /v1/me/profile`), `GET /v1/me`'s account
//! fields, adding a passkey (`/v1/me/passkeys/*`), unlinking an identity, ending a session
//! (`DELETE /v1/sessions/self`), deleting the account (`DELETE /v1/me`), and the phone-only merge
//! on `POST /v1/enroll`. Run with `source <(../scripts/test-db.sh)` first; `#[sqlx::test]`
//! creates one database per test.

mod common;

use std::sync::{Arc, Mutex};
use std::time::Duration;

use axum::http::StatusCode;
use b4hub::apple::{seal_refresh_token, AppleGrant, AppleRevoker, RevokeError};
use b4hub::config::Signup;
use b4hub::serve::AppState;
use b4hub_core::change::{Change, ChangeOp};
use b4hub_core::entitlements::{Allowance, HISTORY_SERVED_DAYS};
use b4hub_db::accounts::{self, Identity, Principal};
use b4hub_db::settings::{Maintenance, MaintenanceMode};
use b4hub_db::{changes, devices, entitlements, orgs, usage, Db};
use base64::engine::general_purpose::URL_SAFE_NO_PAD;
use base64::Engine;
use common::authenticator::{decode, Authenticator};
use common::{config, Answer, Hub, ORIGIN};
use serde_json::{json, Value};
use sqlx::types::Uuid;
use sqlx::PgPool;

const BEGIN: &str = "/v1/auth/passkey/begin";
const FINISH: &str = "/v1/auth/passkey/finish";
const ADD_BEGIN: &str = "/v1/me/passkeys/begin";
const ADD_FINISH: &str = "/v1/me/passkeys/finish";
const STEP_UP_CODE: &str = "/v1/me/step-up/code";
const TEN_MINUTES: Duration = Duration::from_secs(600);

/// A revoker that records every refresh token it is handed, and fails each call when `fail`.
#[derive(Clone, Default)]
struct Recording {
    seen: Arc<Mutex<Vec<String>>>,
    fail: bool,
}

impl Recording {
    fn seen(&self) -> Vec<String> {
        self.seen.lock().unwrap().clone()
    }
}

impl AppleRevoker for Recording {
    async fn revoke(&self, grant: &AppleGrant) -> Result<(), RevokeError> {
        self.seen.lock().unwrap().push(grant.refresh_token.clone());
        if self.fail {
            Err(RevokeError::Failed("the test revoker refuses"))
        } else {
            Ok(())
        }
    }
}

struct Setup {
    admin: Db,
    hub: Hub,
}

/// A hub with sign-up open and no Apple (whose revoker refuses).
async fn setup(pool: &PgPool) -> Setup {
    setup_with(pool, None).await
}

async fn setup_with(pool: &PgPool, revoker: Option<Recording>) -> Setup {
    let (admin, app) = common::migrated(pool).await;
    let mut state = AppState::new(app, config(Signup::Open)).unwrap();
    if let Some(revoker) = revoker {
        state = state.with_apple_revoker(revoker);
    }
    Setup {
        admin,
        hub: Hub::start_state(state).await,
    }
}

fn device(name: &str, platform: &str) -> Value {
    json!({"deviceName": name, "platform": platform})
}

fn bearer(token: &str) -> String {
    format!("Bearer {token}")
}

async fn call(hub: &Hub, method: &str, path: &str, body: Option<&Value>, token: &str) -> Answer {
    let auth = bearer(token);
    hub.send(method, path, body, &[("authorization", auth.as_str())])
        .await
}

/// Signs up with a new passkey on `authenticator`, from `device`; answers the session.
async fn sign_up(hub: &Hub, authenticator: &mut Authenticator, device: Value) -> Value {
    let begun = hub.post(BEGIN, None).await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    let attestation = authenticator.register(&begun.body["registration"]);
    let answer = hub
        .post(
            FINISH,
            Some(&json!({
                "ceremonyId": begun.body["ceremonyId"],
                "attestation": attestation,
                "device": device,
            })),
        )
        .await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.body);
    answer.body
}

/// Signs in with `authenticator`'s credential `index`, sending `device`.
async fn sign_in(
    hub: &Hub,
    authenticator: &mut Authenticator,
    index: usize,
    device: Value,
) -> Answer {
    let begun = hub.post(BEGIN, None).await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    let assertion = authenticator.assert_with(index, &begun.body["authentication"]);
    hub.post(
        FINISH,
        Some(&json!({
            "ceremonyId": begun.body["ceremonyId"],
            "assertion": assertion,
            "device": device,
        })),
    )
    .await
}

fn token(session: &Value) -> &str {
    session["token"].as_str().unwrap()
}

async fn principal(hub: &Hub, token: &str) -> Principal {
    Principal::from(
        devices::authenticate(&hub.state.db, token)
            .await
            .unwrap()
            .expect("the token authenticates"),
    )
}

/// Seeds `blove` in the shared (non-personal) org `cacheplane` and enrolls a Mac for them.
async fn enrolled_blove(setup: &Setup) -> (orgs::SeedOutcome, Value) {
    let seeded = orgs::seed(
        &setup.admin,
        "cacheplane",
        "Cacheplane",
        "blove",
        "Brian Love",
        "b@example.test",
    )
    .await
    .unwrap();
    let code = mint_code(setup, &seeded).await;
    let answer = setup
        .hub
        .post(
            "/v1/enroll",
            Some(&json!({"code": code, "deviceName": "Brian's Mac", "platform": "macos"})),
        )
        .await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.body);
    (seeded, answer.body)
}

async fn mint_code(setup: &Setup, seeded: &orgs::SeedOutcome) -> String {
    devices::create_enrollment_code(&setup.admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
        .await
        .unwrap()
}

/// How many rows of `org_id` each table with an `org_id` column holds (as the superuser, which
/// row-level security does not filter).
async fn org_rows(pool: &PgPool, org_id: Uuid) -> Vec<(String, i64)> {
    let tables: Vec<String> = sqlx::query_scalar(
        "SELECT table_name::text FROM information_schema.columns \
         WHERE table_schema = 'public' AND column_name = 'org_id' ORDER BY 1",
    )
    .fetch_all(pool)
    .await
    .unwrap();
    let mut counts = Vec::new();
    for table in tables {
        let n: i64 = sqlx::query_scalar(&format!(
            "SELECT count(*) FROM \"{table}\" WHERE org_id = $1"
        ))
        .bind(org_id)
        .fetch_one(pool)
        .await
        .unwrap();
        counts.push((table, n));
    }
    counts
}

async fn exists(pool: &PgPool, table: &str, id: Uuid) -> bool {
    sqlx::query_scalar(&format!(
        "SELECT EXISTS (SELECT 1 FROM {table} WHERE id = $1)"
    ))
    .bind(id)
    .fetch_one(pool)
    .await
    .unwrap()
}

/// An Apple identity for `sub` with a fresh row id, holding `refresh` (sealed to that row under
/// `key`) when given.
fn apple(key: &[u8; 32], sub: &str, refresh: Option<&str>) -> Identity {
    let id = b4hub_core::ids::new_uuid();
    let refresh_enc = refresh.map(|token| {
        let grant = AppleGrant {
            client_id: "com.cacheplane.b4app.ios".into(),
            refresh_token: token.into(),
        };
        seal_refresh_token(key, id, &grant).unwrap()
    });
    Identity::Apple {
        id,
        sub: sub.into(),
        email: Some(format!("{sub}@privaterelay.appleid.com")),
        refresh_enc,
    }
}

// ---- Profile and GET /v1/me ----

#[sqlx::test(migrations = false)]
async fn profile_sets_onboarded_and_renames_org(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let mut authenticator = Authenticator::new(ORIGIN);
    let session = sign_up(hub, &mut authenticator, device("Brian's Mac", "macos")).await;
    let t = token(&session);

    let before = hub.get("/v1/me", Some(t)).await;
    assert_eq!(before.status, StatusCode::OK, "{}", before.body);
    assert_eq!(before.body["onboarded"], false);
    assert_eq!(before.body["user"]["fullName"], Value::Null);
    assert_eq!(before.body["org"]["name"], "My Org");

    // Refused names change nothing.
    for bad in [String::new(), "   ".to_string(), "x".repeat(201)] {
        let answer = call(
            hub,
            "PUT",
            "/v1/me/profile",
            Some(&json!({"fullName": bad})),
            t,
        )
        .await;
        assert_eq!(answer.status, StatusCode::BAD_REQUEST, "{}", answer.body);
        assert_eq!(answer.code(), "invalid_request");
    }
    let unknown_field = call(
        hub,
        "PUT",
        "/v1/me/profile",
        Some(&json!({"fullName": "Brian Love", "org": "x"})),
        t,
    )
    .await;
    assert_eq!(unknown_field.code(), "invalid_request");
    assert_eq!(hub.get("/v1/me", Some(t)).await.body["onboarded"], false);

    let unauthenticated = hub
        .send(
            "PUT",
            "/v1/me/profile",
            Some(&json!({"fullName": "Brian Love"})),
            &[],
        )
        .await;
    assert_eq!(unauthenticated.status, StatusCode::UNAUTHORIZED);

    let answer = call(
        hub,
        "PUT",
        "/v1/me/profile",
        Some(&json!({"fullName": "  Brian Love  "})),
        t,
    )
    .await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.body);
    assert_eq!(answer.body["onboarded"], true);
    assert_eq!(answer.body["org"]["name"], "Brian's Org");
    assert_eq!(answer.body["user"]["fullName"], "Brian Love");
    assert_eq!(answer.body["user"]["displayName"], "Brian Love");

    let me = hub.get("/v1/me", Some(t)).await;
    assert_eq!(me.body["onboarded"], true);
    assert_eq!(me.body["org"]["name"], "Brian's Org");
    assert_eq!(me.body["user"]["fullName"], "Brian Love");

    // A sign-in now says the user has onboarded.
    let signed_in = sign_in(hub, &mut authenticator, 0, device("iPhone", "ios")).await;
    assert_eq!(signed_in.body["needsOnboarding"], false);

    // 200 characters is the most accepted; a later rename renames the personal org again.
    let longest = format!("Brianna {}", "x".repeat(192));
    let answer = call(
        hub,
        "PUT",
        "/v1/me/profile",
        Some(&json!({"fullName": longest})),
        t,
    )
    .await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.body);
    assert_eq!(answer.body["org"]["name"], "Brianna's Org");

    // A user in a shared org keeps the org's name.
    let (_, blove) = enrolled_blove(&setup).await;
    let answer = call(
        hub,
        "PUT",
        "/v1/me/profile",
        Some(&json!({"fullName": "Brian F. Love"})),
        token(&blove),
    )
    .await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.body);
    assert_eq!(answer.body["org"]["name"], "Cacheplane");
    assert_eq!(answer.body["user"]["fullName"], "Brian F. Love");
    assert_eq!(answer.body["onboarded"], true);
}

#[sqlx::test(migrations = false)]
async fn me_lists_identities(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let mut authenticator = Authenticator::new(ORIGIN);
    let session = sign_up(hub, &mut authenticator, device("Brian's Mac", "macos")).await;
    let t = token(&session);
    let who = principal(hub, t).await;
    let key = hub.state.config.secret_key;
    accounts::add_identity(&hub.state.db, who, apple(&key, "001.me", Some("rt-secret")))
        .await
        .unwrap();

    let me = hub.get("/v1/me", Some(t)).await;
    assert_eq!(me.status, StatusCode::OK, "{}", me.body);
    assert_eq!(me.body["orgId"], who.org_id.to_string());
    // The fields older clients decode are all still there.
    for field in ["deviceId", "deviceName", "platform", "createdAt"] {
        assert!(me.body[field].is_string(), "{field}: {}", me.body);
    }
    assert!(me.body["org"]["slug"].is_string());
    assert!(me.body["org"]["name"].is_string());
    assert!(me.body["user"]["username"].is_string());
    assert!(me.body["user"]["displayName"].is_string());

    let identities = me.body["identities"].as_array().expect("identities");
    assert_eq!(identities.len(), 2, "{}", me.body);
    for identity in identities {
        let mut keys: Vec<&str> = identity
            .as_object()
            .unwrap()
            .keys()
            .map(String::as_str)
            .collect();
        keys.sort_unstable();
        assert_eq!(keys, ["createdAt", "id", "kind", "lastUsedAt", "name"]);
        assert!(Uuid::parse_str(identity["id"].as_str().unwrap()).is_ok());
        assert!(identity["createdAt"]
            .as_str()
            .is_some_and(|s| s.ends_with('Z')));
    }
    assert_eq!(identities[0]["kind"], "passkey");
    // Named after the device it was made on (D-169).
    assert_eq!(identities[0]["name"], "Brian's Mac");
    assert_eq!(identities[1]["kind"], "apple");
    assert_eq!(identities[1]["name"], "001.me@privaterelay.appleid.com");
    assert_eq!(identities[1]["lastUsedAt"], Value::Null);

    // Nothing secret or credential-shaped is in the answer.
    let text = me.body.to_string();
    let credential_id = URL_SAFE_NO_PAD.encode(&authenticator.credentials[0].id);
    assert!(!text.contains(&credential_id), "{text}");
    assert!(!text.contains("rt-secret"), "{text}");
    assert!(
        !text.contains("001.me\""),
        "the Apple sub is not listed: {text}"
    );

    // A sign-in records when the passkey was last used.
    sign_in(hub, &mut authenticator, 0, device("iPhone", "ios")).await;
    let me = hub.get("/v1/me", Some(t)).await;
    assert!(me.body["identities"][0]["lastUsedAt"].is_string());
}

#[sqlx::test(migrations = false)]
async fn me_reports_entitlements_and_usage(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let (_, blove) = enrolled_blove(&setup).await;
    let t = token(&blove);

    let before = hub.get("/v1/me", Some(t)).await;
    assert_eq!(before.status, StatusCode::OK, "{}", before.body);
    assert_eq!(
        before.body["entitlements"],
        json!({
            "history.servedDays": null,
            "history.servedBytes": null,
            "storage.retainedBytes": null,
            "projects.count": 32,
            "projects.retainedBytes": 134_217_728,
        })
    );
    assert_eq!(
        before.body["usage"],
        json!({"storedBytes": 0, "recountedAt": null})
    );
    let mut keys: Vec<&str> = before
        .body
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    keys.sort_unstable();
    assert_eq!(
        keys,
        [
            "createdAt",
            "deviceId",
            "deviceName",
            "entitlements",
            "identities",
            "onboarded",
            "org",
            "orgId",
            "platform",
            "usage",
            "user",
            "userId",
        ]
    );

    entitlements::set_default(
        &setup.admin,
        HISTORY_SERVED_DAYS,
        Some(Allowance::Limit(30)),
    )
    .await
    .unwrap();
    let push = json!({"changes": [{
        "deviceSeq": 1, "wall": 1_761_900_000_000_i64, "table": "connections",
        "rowId": "conn-1", "op": "insert", "column": null,
        "value": {"id": "conn-1", "kind": "codex", "label": "x"},
    }]});
    let pushed = call(hub, "POST", "/v1/changes", Some(&push), t).await;
    assert_eq!(pushed.status, StatusCode::OK, "{}", pushed.body);

    let mut after = hub.get("/v1/me", Some(t)).await.body;
    assert_eq!(
        after["entitlements"],
        json!({
            "history.servedDays": 30,
            "history.servedBytes": null,
            "storage.retainedBytes": null,
            "projects.count": 32,
            "projects.retainedBytes": 134_217_728,
        })
    );
    assert!(after["usage"]["storedBytes"].as_i64().unwrap() > 0);
    assert_eq!(after["usage"]["recountedAt"], Value::Null);

    let who = principal(hub, t).await;
    usage::recount(&hub.state.db, who.org_id).await.unwrap();
    let recounted = hub.get("/v1/me", Some(t)).await.body;
    assert!(recounted["usage"]["recountedAt"]
        .as_str()
        .is_some_and(|at| at.ends_with('Z')));
    assert_eq!(
        recounted["usage"]["storedBytes"],
        after["usage"]["storedBytes"]
    );

    // Every other field is as it was.
    for field in ["entitlements", "usage"] {
        after[field] = before.body[field].clone();
    }
    assert_eq!(after, before.body);

    // A malformed stored default is an error, never "unlimited".
    sqlx::query("UPDATE hub_settings SET value = '[]' WHERE key = 'default_entitlements'")
        .execute(&pool)
        .await
        .unwrap();
    let broken = hub.get("/v1/me", Some(t)).await;
    assert_eq!(broken.status, StatusCode::INTERNAL_SERVER_ERROR);
    assert_eq!(broken.code(), "internal_error");
}

// ---- Adding a passkey ----

#[sqlx::test(migrations = false)]
async fn add_second_passkey_then_sign_in_with_either(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let mut first = Authenticator::new(ORIGIN);
    let session = sign_up(hub, &mut first, device("Brian's Mac", "macos")).await;
    let t = token(&session);

    assert_eq!(
        hub.post(ADD_BEGIN, None).await.status,
        StatusCode::UNAUTHORIZED
    );

    // An account with a sign-in method adds another only after stepping up (D-150).
    let refused = call(hub, "POST", ADD_BEGIN, None, t).await;
    assert_eq!(refused.status, StatusCode::FORBIDDEN, "{}", refused.body);
    assert_eq!(refused.code(), "step_up_required");
    assert_eq!(
        refused.body["error"]["details"]["methods"],
        json!(["passkey"])
    );

    let grant = hub.step_up(&mut first, 0, t).await;
    let begun = hub.stepped("POST", ADD_BEGIN, None, t, Some(&grant)).await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    // The grant was used up.
    let again = hub.stepped("POST", ADD_BEGIN, None, t, Some(&grant)).await;
    assert_eq!(again.code(), "step_up_required");
    let options = &begun.body["registration"]["publicKey"];
    assert_eq!(options["user"]["name"], "Agent Workspace account");
    assert_eq!(options["user"]["displayName"], "Agent Workspace account");
    assert_eq!(options["authenticatorSelection"]["residentKey"], "required");
    assert_eq!(
        options["authenticatorSelection"]["userVerification"],
        "required"
    );
    assert_eq!(options["attestation"], "none");
    // The user's existing passkey is excluded, so an authenticator holding it is not reused.
    let excluded: Vec<Vec<u8>> = options["excludeCredentials"]
        .as_array()
        .expect("excludeCredentials")
        .iter()
        .map(|c| decode(c["id"].as_str().unwrap()))
        .collect();
    assert_eq!(excluded, vec![first.credentials[0].id.clone()]);

    let mut second = Authenticator::new(ORIGIN);
    let attestation = second.register(&begun.body["registration"]);
    let finish = json!({"ceremonyId": begun.body["ceremonyId"], "attestation": attestation});

    // The ceremony belongs to the user who began it: another signed-in user cannot finish it,
    // and a sign-in ceremony is not an add ceremony.
    let (_, blove) = enrolled_blove(&setup).await;
    let stolen = call(hub, "POST", ADD_FINISH, Some(&finish), token(&blove)).await;
    assert_eq!(stolen.status, StatusCode::BAD_REQUEST, "{}", stolen.body);
    assert_eq!(stolen.code(), "ceremony_expired");
    assert_eq!(
        hub.get("/v1/me", Some(token(&blove))).await.body["identities"],
        json!([])
    );

    let grant = hub.step_up(&mut first, 0, t).await;
    let begun = hub.stepped("POST", ADD_BEGIN, None, t, Some(&grant)).await;
    let attestation = second.register(&begun.body["registration"]);
    let sign_in_ceremony = hub.post(BEGIN, None).await.body["ceremonyId"].clone();
    let wrong_kind = call(
        hub,
        "POST",
        ADD_FINISH,
        Some(&json!({"ceremonyId": sign_in_ceremony, "attestation": attestation})),
        t,
    )
    .await;
    assert_eq!(wrong_kind.code(), "ceremony_expired");

    let added = call(
        hub,
        "POST",
        ADD_FINISH,
        Some(&json!({"ceremonyId": begun.body["ceremonyId"], "attestation": attestation})),
        t,
    )
    .await;
    assert_eq!(added.status, StatusCode::OK, "{}", added.body);
    assert_eq!(added.body["kind"], "passkey");
    assert!(added.body["id"].is_string());

    let me = hub.get("/v1/me", Some(t)).await;
    let identities = me.body["identities"].as_array().unwrap();
    assert_eq!(identities.len(), 2, "{}", me.body);
    assert_eq!(identities[1]["id"], added.body["id"]);

    // Either passkey signs in to the same account.
    let username = me.body["user"]["username"].clone();
    let with_first = sign_in(hub, &mut first, 0, device("iPhone", "ios")).await;
    assert_eq!(with_first.status, StatusCode::OK, "{}", with_first.body);
    assert_eq!(with_first.body["user"]["username"], username);
    let newest = second.credentials.len() - 1;
    let with_second = sign_in(hub, &mut second, newest, device("iPad", "ios")).await;
    assert_eq!(with_second.status, StatusCode::OK, "{}", with_second.body);
    assert_eq!(with_second.body["user"]["username"], username);

    // An enrolled user with no identity has nothing to step up with, and adds their first passkey
    // on the token alone.
    let begun = call(hub, "POST", ADD_BEGIN, None, token(&blove)).await;
    assert_eq!(
        begun.body["registration"]["publicKey"]["excludeCredentials"]
            .as_array()
            .map_or(0, Vec::len),
        0
    );
    let mut third = Authenticator::new(ORIGIN);
    let attestation = third.register(&begun.body["registration"]);
    let added = call(
        hub,
        "POST",
        ADD_FINISH,
        Some(&json!({"ceremonyId": begun.body["ceremonyId"], "attestation": attestation})),
        token(&blove),
    )
    .await;
    assert_eq!(added.status, StatusCode::OK, "{}", added.body);
    let as_blove = sign_in(hub, &mut third, 0, device("Brian's iPhone", "ios")).await;
    assert_eq!(as_blove.status, StatusCode::OK, "{}", as_blove.body);
    assert_eq!(as_blove.body["user"]["username"], "blove");
    assert_eq!(as_blove.body["org"]["slug"], "cacheplane");
}

/// D-169: each passkey is listed under the device it was made on: the sign-up device's name, and
/// for one added later the name of the device that added it, never the placeholder.
#[sqlx::test(migrations = false)]
async fn passkeys_are_named_after_their_device(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let mut first = Authenticator::new(ORIGIN);
    let mac = sign_up(hub, &mut first, device("Brian's Mac", "macos")).await;
    let phone = sign_in(hub, &mut first, 0, device("Brian's iPhone", "ios")).await;
    assert_eq!(phone.status, StatusCode::OK, "{}", phone.body);
    let p = token(&phone.body);

    let grant = hub.step_up(&mut first, 0, p).await;
    let begun = hub.stepped("POST", ADD_BEGIN, None, p, Some(&grant)).await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    let mut second = Authenticator::new(ORIGIN);
    let attestation = second.register(&begun.body["registration"]);
    let added = call(
        hub,
        "POST",
        ADD_FINISH,
        Some(&json!({"ceremonyId": begun.body["ceremonyId"], "attestation": attestation})),
        p,
    )
    .await;
    assert_eq!(added.status, StatusCode::OK, "{}", added.body);
    assert_eq!(added.body["name"], "Brian's iPhone");

    let me = hub.get("/v1/me", Some(token(&mac))).await;
    let names: Vec<&str> = me.body["identities"]
        .as_array()
        .unwrap()
        .iter()
        .map(|identity| identity["name"].as_str().unwrap())
        .collect();
    assert_eq!(names, ["Brian's Mac", "Brian's iPhone"]);
}

#[sqlx::test(migrations = false)]
async fn a_step_up_and_an_add_belong_to_one_device(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let mut keys = Authenticator::new(ORIGIN);
    let mac = sign_up(hub, &mut keys, device("Brian's Mac", "macos")).await;
    let phone = sign_in(hub, &mut keys, 0, device("iPhone", "ios")).await;
    assert_eq!(phone.status, StatusCode::OK, "{}", phone.body);
    let (mac, phone) = (token(&mac), token(&phone.body));

    // A grant earned on the phone does not serve the Mac.
    let phone_grant = hub.step_up(&mut keys, 0, phone).await;
    let borrowed = hub
        .stepped("POST", ADD_BEGIN, None, mac, Some(&phone_grant))
        .await;
    assert_eq!(borrowed.status, StatusCode::FORBIDDEN, "{}", borrowed.body);
    assert_eq!(borrowed.code(), "step_up_required");

    // Nor is a step-up the Mac began finished by the phone.
    let begun = hub
        .stepped("POST", common::STEP_UP_BEGIN, None, mac, None)
        .await;
    let assertion = keys.assert(&begun.body["authentication"]);
    let body = json!({"ceremonyId": begun.body["ceremonyId"], "assertion": assertion});
    let stolen = hub
        .stepped("POST", common::STEP_UP_FINISH, Some(&body), phone, None)
        .await;
    assert_eq!(stolen.code(), "ceremony_expired");

    // An add the Mac began (with its own grant) is not finished from the phone.
    let grant = hub.step_up(&mut keys, 0, mac).await;
    let begun = hub
        .stepped("POST", ADD_BEGIN, None, mac, Some(&grant))
        .await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    let attestation = Authenticator::new(ORIGIN).register(&begun.body["registration"]);
    let other_device = call(
        hub,
        "POST",
        ADD_FINISH,
        Some(&json!({"ceremonyId": begun.body["ceremonyId"], "attestation": attestation})),
        phone,
    )
    .await;
    assert_eq!(other_device.code(), "ceremony_expired");
    assert_eq!(
        hub.get("/v1/me", Some(mac)).await.body["identities"]
            .as_array()
            .unwrap()
            .len(),
        1
    );
}

#[sqlx::test(migrations = false)]
async fn a_step_up_needs_one_of_the_accounts_own_passkeys(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let mut mine = Authenticator::new(ORIGIN);
    let session = sign_up(hub, &mut mine, device("Brian's Mac", "macos")).await;
    let t = token(&session);
    let mut theirs = Authenticator::new(ORIGIN);
    sign_up(hub, &mut theirs, device("Mac", "macos")).await;

    let begun = hub
        .stepped("POST", common::STEP_UP_BEGIN, None, t, None)
        .await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    let options = &begun.body["authentication"]["publicKey"];
    assert_eq!(options["userVerification"], "required");
    let allowed: Vec<Vec<u8>> = options["allowCredentials"]
        .as_array()
        .expect("allowCredentials")
        .iter()
        .map(|c| decode(c["id"].as_str().unwrap()))
        .collect();
    assert_eq!(allowed, vec![mine.credentials[0].id.clone()]);

    // Another account's passkey, and a signature by the wrong key, earn nothing.
    let foreign = theirs.assert(&begun.body["authentication"]);
    let body = json!({"ceremonyId": begun.body["ceremonyId"], "assertion": foreign});
    let rejected = hub
        .stepped("POST", common::STEP_UP_FINISH, Some(&body), t, None)
        .await;
    assert_eq!(rejected.code(), "credential_rejected", "{}", rejected.body);
    let begun = hub
        .stepped("POST", common::STEP_UP_BEGIN, None, t, None)
        .await;
    mine.replace_key(0);
    let forged = mine.assert(&begun.body["authentication"]);
    let body = json!({"ceremonyId": begun.body["ceremonyId"], "assertion": forged});
    let rejected = hub
        .stepped("POST", common::STEP_UP_FINISH, Some(&body), t, None)
        .await;
    assert_eq!(rejected.code(), "credential_rejected", "{}", rejected.body);
    // A sign-in ceremony is not a step-up.
    let sign_in_ceremony = hub.post(BEGIN, None).await.body["ceremonyId"].clone();
    let body = json!({"ceremonyId": sign_in_ceremony, "assertion": forged});
    let wrong_kind = hub
        .stepped("POST", common::STEP_UP_FINISH, Some(&body), t, None)
        .await;
    assert_eq!(wrong_kind.code(), "ceremony_expired");

    // An account with no passkey has no passkey step-up.
    let (_, blove) = enrolled_blove(&setup).await;
    let none = hub
        .stepped("POST", common::STEP_UP_BEGIN, None, token(&blove), None)
        .await;
    assert_eq!(none.status, StatusCode::NOT_FOUND, "{}", none.body);
}

/// Steps up the device of `token` with the enrollment code `code`.
async fn step_up_code(hub: &Hub, code: &str, token: &str) -> Answer {
    let body = json!({ "code": code });
    hub.stepped("POST", STEP_UP_CODE, Some(&body), token, None)
        .await
}

/// An operator's code for `who`, redeemable for ten minutes.
async fn operator_code(setup: &Setup, who: Principal) -> String {
    devices::create_enrollment_code(&setup.admin, who.org_id, who.user_id, TEN_MINUTES)
        .await
        .unwrap()
}

#[sqlx::test(migrations = false)]
async fn an_operator_code_steps_up_once_on_its_own_device(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let mut keys = Authenticator::new(ORIGIN);
    let mac = sign_up(hub, &mut keys, device("Brian's Mac", "macos")).await;
    let phone = sign_in(hub, &mut keys, 0, device("iPhone", "ios")).await;
    assert_eq!(phone.status, StatusCode::OK, "{}", phone.body);
    let (mac, phone) = (token(&mac), token(&phone.body));
    let who = principal(hub, mac).await;

    // Typed in any case, the operator's code earns a grant, once.
    let code = operator_code(&setup, who).await;
    let granted = step_up_code(hub, &code.to_lowercase(), mac).await;
    assert_eq!(granted.status, StatusCode::OK, "{}", granted.body);
    let grant = granted.body["stepUp"].as_str().unwrap().to_string();
    assert_eq!(grant.len(), 43);
    assert!(granted.body["expiresAt"].as_str().unwrap().ends_with('Z'));
    let method: String = sqlx::query_scalar("SELECT method FROM step_up_grants")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(method, "code");
    let spent = step_up_code(hub, &code, mac).await;
    assert_eq!(spent.status, StatusCode::UNAUTHORIZED, "{}", spent.body);
    assert_eq!(spent.code(), "invalid_code");

    // The grant serves the Mac that earned it, not the phone, and one change only.
    let borrowed = hub
        .stepped("POST", ADD_BEGIN, None, phone, Some(&grant))
        .await;
    assert_eq!(borrowed.code(), "step_up_required", "{}", borrowed.body);
    let begun = hub
        .stepped("POST", ADD_BEGIN, None, mac, Some(&grant))
        .await;
    assert_eq!(begun.status, StatusCode::OK, "{}", begun.body);
    let again = hub
        .stepped("POST", ADD_BEGIN, None, mac, Some(&grant))
        .await;
    assert_eq!(again.code(), "step_up_required");

    // A fresh code confirms deleting the account.
    let refused = call(hub, "DELETE", "/v1/me", None, mac).await;
    assert_eq!(refused.code(), "step_up_required");
    let code = operator_code(&setup, who).await;
    let granted = step_up_code(hub, &code, mac).await;
    assert_eq!(granted.status, StatusCode::OK, "{}", granted.body);
    let grant = granted.body["stepUp"].as_str().unwrap();
    let deleted = hub
        .stepped("DELETE", "/v1/me", None, mac, Some(grant))
        .await;
    assert_eq!(deleted.status, StatusCode::NO_CONTENT, "{}", deleted.body);
    assert!(!exists(&pool, "users", who.user_id).await);
}

#[sqlx::test(migrations = false)]
async fn a_step_up_code_is_the_callers_own_operator_code(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let mut keys = Authenticator::new(ORIGIN);
    let mac = sign_up(hub, &mut keys, device("Brian's Mac", "macos")).await;
    let mac = token(&mac);
    let who = principal(hub, mac).await;
    let (seeded, _) = enrolled_blove(&setup).await;

    // Another user's code earns nothing and stays redeemable by its own user.
    let theirs = mint_code(&setup, &seeded).await;
    let refused = step_up_code(hub, &theirs, mac).await;
    assert_eq!(refused.status, StatusCode::UNAUTHORIZED, "{}", refused.body);
    assert_eq!(refused.code(), "invalid_code");
    let enrolled = hub
        .post(
            "/v1/enroll",
            Some(&json!({"code": theirs, "deviceName": "Brian's iPad", "platform": "ios"})),
        )
        .await;
    assert_eq!(enrolled.status, StatusCode::OK, "{}", enrolled.body);
    assert_eq!(enrolled.body["user"]["username"], "blove");

    // A pairing code of the caller's own (one their Mac minted) earns nothing and still pairs.
    let minted = call(hub, "POST", "/v1/pairing-codes", None, mac).await;
    assert_eq!(minted.status, StatusCode::OK, "{}", minted.body);
    let pairing = minted.body["code"].as_str().unwrap();
    let refused = step_up_code(hub, pairing, mac).await;
    assert_eq!(refused.code(), "invalid_code", "{}", refused.body);
    let paired = hub
        .post(
            "/v1/enroll",
            Some(&json!({"code": pairing, "deviceName": "iPhone", "platform": "ios"})),
        )
        .await;
    assert_eq!(paired.status, StatusCode::OK, "{}", paired.body);

    // An expired code, and one nobody minted, earn nothing.
    let expired =
        devices::create_enrollment_code(&setup.admin, who.org_id, who.user_id, Duration::ZERO)
            .await
            .unwrap();
    assert_eq!(
        step_up_code(hub, &expired, mac).await.code(),
        "invalid_code"
    );
    assert_eq!(
        step_up_code(hub, "BCDFGHJK", mac).await.code(),
        "invalid_code"
    );

    // A body with an unknown field is refused before the code is read, so the code survives.
    let code = operator_code(&setup, who).await;
    let body = json!({"code": code, "deviceName": "Mac"});
    let malformed = hub
        .stepped("POST", STEP_UP_CODE, Some(&body), mac, None)
        .await;
    assert_eq!(
        malformed.status,
        StatusCode::BAD_REQUEST,
        "{}",
        malformed.body
    );
    assert_eq!(malformed.code(), "invalid_request");
    let grants: i64 = sqlx::query_scalar("SELECT count(*) FROM step_up_grants")
        .fetch_one(&pool)
        .await
        .unwrap();
    assert_eq!(grants, 0, "no refusal recorded a grant");
    let granted = step_up_code(hub, &code, mac).await;
    assert_eq!(granted.status, StatusCode::OK, "{}", granted.body);

    // Without a device token there is no step-up.
    let anonymous = hub.post(STEP_UP_CODE, Some(&json!({"code": code}))).await;
    assert_eq!(anonymous.status, StatusCode::UNAUTHORIZED);
    assert_eq!(anonymous.code(), "unauthorized");
}

#[sqlx::test(migrations = false)]
async fn step_up_codes_count_with_the_sign_in_finishes(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let (_, blove) = enrolled_blove(&setup).await;
    let t = token(&blove);
    for _ in 0..10 {
        let answer = step_up_code(hub, "BCDFGHJK", t).await;
        assert_eq!(answer.code(), "invalid_code", "{}", answer.body);
    }
    let over = step_up_code(hub, "BCDFGHJK", t).await;
    assert_eq!(over.status, StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(over.code(), "rate_limited");
    let over = call(hub, "POST", ADD_FINISH, Some(&json!({})), t).await;
    assert_eq!(over.code(), "rate_limited");
}

#[sqlx::test(migrations = false)]
async fn me_passkey_routes_are_rate_limited(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let (_, blove) = enrolled_blove(&setup).await;
    let t = token(&blove);
    for _ in 0..20 {
        let answer = call(hub, "POST", ADD_BEGIN, None, t).await;
        assert_eq!(answer.status, StatusCode::OK, "{}", answer.body);
    }
    let over = call(hub, "POST", ADD_BEGIN, None, t).await;
    assert_eq!(over.status, StatusCode::TOO_MANY_REQUESTS);
    assert_eq!(over.code(), "rate_limited");

    let body = json!({"ceremonyId": Uuid::new_v4(), "attestation": {}});
    for _ in 0..10 {
        let answer = call(hub, "POST", ADD_FINISH, Some(&body), t).await;
        assert_ne!(answer.status, StatusCode::TOO_MANY_REQUESTS);
    }
    let over = call(hub, "POST", ADD_FINISH, Some(&body), t).await;
    assert_eq!(over.code(), "rate_limited");
}

// ---- Unlinking ----

#[sqlx::test(migrations = false)]
async fn remove_last_identity_is_last_identity(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let mut authenticator = Authenticator::new(ORIGIN);
    let session = sign_up(hub, &mut authenticator, device("Brian's Mac", "macos")).await;
    let t = token(&session);
    let passkey_id = hub.get("/v1/me", Some(t)).await.body["identities"][0]["id"]
        .as_str()
        .unwrap()
        .to_string();

    let refused = call(
        hub,
        "DELETE",
        &format!("/v1/me/identities/{passkey_id}"),
        None,
        t,
    )
    .await;
    assert_eq!(refused.status, StatusCode::CONFLICT, "{}", refused.body);
    assert_eq!(refused.code(), "last_identity");
    assert_eq!(refused.body["error"]["kind"], "request_error");

    let who = principal(hub, t).await;
    accounts::add_identity(&hub.state.db, who, apple(&[0; 32], "001.second", None))
        .await
        .unwrap();

    // Another account's identity, an unknown id, and a malformed one are all not found.
    let mut other = Authenticator::new(ORIGIN);
    let stranger = sign_up(hub, &mut other, device("iPhone", "ios")).await;
    let stranger_id = hub.get("/v1/me", Some(token(&stranger))).await.body["identities"][0]["id"]
        .as_str()
        .unwrap()
        .to_string();
    for id in [
        stranger_id.clone(),
        Uuid::new_v4().to_string(),
        "nope".into(),
    ] {
        let answer = call(hub, "DELETE", &format!("/v1/me/identities/{id}"), None, t).await;
        assert_eq!(
            answer.status,
            StatusCode::NOT_FOUND,
            "{id}: {}",
            answer.body
        );
        assert_eq!(answer.code(), "not_found");
    }
    assert_eq!(
        hub.get("/v1/me", Some(token(&stranger))).await.body["identities"]
            .as_array()
            .unwrap()
            .len(),
        1
    );

    // The removal itself needs a step-up; the refusals above spent none.
    let path = format!("/v1/me/identities/{passkey_id}");
    let refused = call(hub, "DELETE", &path, None, t).await;
    assert_eq!(refused.status, StatusCode::FORBIDDEN, "{}", refused.body);
    assert_eq!(
        refused.body["error"]["details"]["methods"],
        json!(["passkey", "apple"])
    );
    let grant = hub.step_up(&mut authenticator, 0, t).await;
    let removed = hub.stepped("DELETE", &path, None, t, Some(&grant)).await;
    assert_eq!(removed.status, StatusCode::NO_CONTENT, "{}", removed.body);
    let identities = hub.get("/v1/me", Some(t)).await.body["identities"].clone();
    assert_eq!(identities.as_array().unwrap().len(), 1);
    assert_eq!(identities[0]["kind"], "apple");
    // The removed passkey no longer signs in.
    let answer = sign_in(hub, &mut authenticator, 0, device("Mac", "macos")).await;
    assert_eq!(answer.code(), "credential_rejected");
}

// ---- Sessions ----

#[sqlx::test(migrations = false)]
async fn session_end_keeps_device(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let mut authenticator = Authenticator::new(ORIGIN);
    let mac = sign_up(hub, &mut authenticator, device("Brian's Mac", "macos")).await;
    let phone = sign_in(hub, &mut authenticator, 0, device("iPhone", "ios")).await;
    assert_eq!(phone.status, StatusCode::OK, "{}", phone.body);
    let phone = phone.body;

    assert_eq!(
        hub.send("DELETE", "/v1/sessions/self", None, &[])
            .await
            .status,
        StatusCode::UNAUTHORIZED
    );
    let ended = call(hub, "DELETE", "/v1/sessions/self", None, token(&mac)).await;
    assert_eq!(ended.status, StatusCode::NO_CONTENT, "{}", ended.body);
    assert_eq!(ended.body, Value::Null);

    assert_eq!(
        hub.get("/v1/me", Some(token(&mac))).await.status,
        StatusCode::UNAUTHORIZED
    );
    // The phone's session is untouched, and the Mac is still a device of the account.
    let listed = hub.get("/v1/devices", Some(token(&phone))).await;
    assert_eq!(listed.status, StatusCode::OK, "{}", listed.body);
    let mac_row = listed.body["devices"]
        .as_array()
        .unwrap()
        .iter()
        .find(|d| d["id"] == mac["deviceId"])
        .expect("the Mac is still listed")
        .clone();
    assert_eq!(mac_row["revokedAt"], Value::Null);

    // Signing back in with its device id reuses it.
    let back = sign_in(
        hub,
        &mut authenticator,
        0,
        json!({"deviceName": "Brian's Mac", "platform": "macos", "deviceId": mac["deviceId"]}),
    )
    .await;
    assert_eq!(back.status, StatusCode::OK, "{}", back.body);
    assert_eq!(back.body["deviceId"], mac["deviceId"]);
    assert_eq!(
        hub.get("/v1/me", Some(token(&back.body))).await.status,
        StatusCode::OK
    );

    // `DELETE /v1/devices/self` still revokes the device.
    let revoked = call(hub, "DELETE", "/v1/devices/self", None, token(&phone)).await;
    assert_eq!(revoked.status, StatusCode::NO_CONTENT);
    let listed = hub.get("/v1/devices", Some(token(&back.body))).await;
    let phone_row = listed.body["devices"]
        .as_array()
        .unwrap()
        .iter()
        .find(|d| d["id"] == phone["deviceId"])
        .unwrap()
        .clone();
    assert!(phone_row["revokedAt"].is_string());
}

// ---- Deleting the account ----

fn environment(seq: i64) -> Change {
    Change {
        device_seq: seq,
        wall: 1_761_900_000_000 + seq,
        table: "environments".into(),
        row_id: format!("proj-{seq}"),
        op: ChangeOp::Insert,
        column: None,
        value: Some(json!({"id": format!("proj-{seq}"), "name": "b4app", "manual": false})),
        hlc: None,
    }
}

#[sqlx::test(migrations = false)]
async fn delete_me_removes_org_rows_and_calls_revoker(pool: PgPool) {
    let revoker = Recording::default();
    let setup = setup_with(&pool, Some(revoker.clone())).await;
    let hub = &setup.hub;
    let key = hub.state.config.secret_key;

    let mut authenticator = Authenticator::new(ORIGIN);
    let doomed = sign_up(hub, &mut authenticator, device("Brian's Mac", "macos")).await;
    let t = token(&doomed);
    let who = principal(hub, t).await;
    for (sub, refresh) in [
        ("001.a", Some("rt-one")),
        ("001.b", Some("rt-two")),
        ("001.c", None),
    ] {
        accounts::add_identity(&hub.state.db, who, apple(&key, sub, refresh))
            .await
            .unwrap();
    }
    let mac = devices::authenticate(&hub.state.db, t)
        .await
        .unwrap()
        .unwrap();
    changes::push(&hub.state.db, &mac, &[environment(1), environment(2)])
        .await
        .unwrap();
    let mut other = Authenticator::new(ORIGIN);
    let kept = sign_up(hub, &mut other, device("Mac", "macos")).await;
    let kept_who = principal(hub, token(&kept)).await;
    let kept_before = org_rows(&pool, kept_who.org_id).await;
    assert!(org_rows(&pool, who.org_id)
        .await
        .iter()
        .any(|(table, n)| table == "environments" && *n == 2));

    let refused = call(hub, "DELETE", "/v1/me", None, t).await;
    assert_eq!(refused.code(), "step_up_required");
    assert!(
        revoker.seen().is_empty(),
        "refused before anything is revoked"
    );
    let grant = hub.step_up(&mut authenticator, 0, t).await;
    let deleted = hub.stepped("DELETE", "/v1/me", None, t, Some(&grant)).await;
    assert_eq!(deleted.status, StatusCode::NO_CONTENT, "{}", deleted.body);

    // Each stored refresh token reached the revoker decrypted, once.
    let mut seen = revoker.seen();
    seen.sort();
    assert_eq!(seen, ["rt-one", "rt-two"]);

    for (table, n) in org_rows(&pool, who.org_id).await {
        assert_eq!(n, 0, "{table} still has rows of the deleted account");
    }
    assert!(!exists(&pool, "orgs", who.org_id).await);
    assert!(!exists(&pool, "users", who.user_id).await);
    assert_eq!(
        hub.get("/v1/me", Some(t)).await.status,
        StatusCode::UNAUTHORIZED
    );
    let gone = sign_in(hub, &mut authenticator, 0, device("Mac", "macos")).await;
    assert_eq!(gone.code(), "credential_rejected");
    assert_eq!(org_rows(&pool, kept_who.org_id).await, kept_before);
}

#[sqlx::test(migrations = false)]
async fn delete_me_with_a_failed_revoke_deletes_nothing(pool: PgPool) {
    let revoker = Recording {
        fail: true,
        ..Recording::default()
    };
    let setup = setup_with(&pool, Some(revoker.clone())).await;
    let hub = &setup.hub;
    let mut authenticator = Authenticator::new(ORIGIN);
    let session = sign_up(hub, &mut authenticator, device("Brian's Mac", "macos")).await;
    let t = token(&session);
    let who = principal(hub, t).await;
    let key = hub.state.config.secret_key;
    accounts::add_identity(&hub.state.db, who, apple(&key, "001.a", Some("rt-one")))
        .await
        .unwrap();
    let grant = hub.step_up(&mut authenticator, 0, t).await;
    let before = org_rows(&pool, who.org_id).await;
    let answer = hub.stepped("DELETE", "/v1/me", None, t, Some(&grant)).await;
    assert_eq!(
        answer.status,
        StatusCode::INTERNAL_SERVER_ERROR,
        "{}",
        answer.body
    );
    assert_eq!(answer.code(), "internal_error");
    assert_eq!(revoker.seen(), ["rt-one"]);
    assert!(!answer.body.to_string().contains("rt-one"));
    assert_eq!(org_rows(&pool, who.org_id).await, before);
    assert_eq!(hub.get("/v1/me", Some(t)).await.status, StatusCode::OK);
    // The grant was spent on the failed attempt: a retry steps up again.
    let retry = hub.stepped("DELETE", "/v1/me", None, t, Some(&grant)).await;
    assert_eq!(retry.code(), "step_up_required");
}

#[sqlx::test(migrations = false)]
async fn delete_me_in_a_shared_org_is_shared_org(pool: PgPool) {
    let revoker = Recording::default();
    let setup = setup_with(&pool, Some(revoker.clone())).await;
    let hub = &setup.hub;
    let (seeded, blove) = enrolled_blove(&setup).await;
    let key = hub.state.config.secret_key;
    accounts::add_identity(
        &hub.state.db,
        Principal {
            org_id: seeded.org_id,
            user_id: seeded.user_id,
        },
        apple(&key, "001.blove", Some("rt-blove")),
    )
    .await
    .unwrap();

    let answer = call(hub, "DELETE", "/v1/me", None, token(&blove)).await;
    assert_eq!(answer.status, StatusCode::CONFLICT, "{}", answer.body);
    assert_eq!(answer.code(), "shared_org");
    // Refused before anything is revoked, and before a step-up is asked for.
    assert!(revoker.seen().is_empty());
    assert_eq!(
        hub.get("/v1/me", Some(token(&blove))).await.status,
        StatusCode::OK
    );
}

// ---- Merge on pairing ----

#[sqlx::test(migrations = false)]
async fn enroll_with_phone_only_token_merges(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let (seeded, _mac) = enrolled_blove(&setup).await;

    // The phone signed up on its own, with no Mac.
    let mut phone_keys = Authenticator::new(ORIGIN);
    let phone = sign_up(hub, &mut phone_keys, device("Brian's iPhone", "ios")).await;
    let phone_token = token(&phone);
    let phone_who = principal(hub, phone_token).await;

    // The phone registered a push token before it paired; the merge must delete that row with the
    // device, not trip over its foreign key.
    let phone_device = devices::authenticate(&hub.state.db, phone_token)
        .await
        .unwrap()
        .expect("the token authenticates");
    b4hub_db::push::save_token(
        &hub.state.db,
        &phone_device,
        &"ab12".repeat(16),
        "sandbox",
        "com.cacheplane.b4app",
    )
    .await
    .unwrap();
    let tokens = |pool: &PgPool, device_id: Uuid| {
        let pool = pool.clone();
        async move {
            sqlx::query_scalar::<_, i64>("SELECT count(*) FROM push_tokens WHERE device_id = $1")
                .bind(device_id)
                .fetch_one(&pool)
                .await
                .unwrap()
        }
    };
    assert_eq!(tokens(&pool, phone_device.device_id).await, 1);

    // A failed redemption (a spent code of the same account, or an unknown one) merges nothing.
    let spent = mint_code(&setup, &seeded).await;
    let used = hub
        .post(
            "/v1/enroll",
            Some(&json!({"code": spent, "deviceName": "iPad", "platform": "ios"})),
        )
        .await;
    assert_eq!(used.status, StatusCode::OK, "{}", used.body);
    for code in [spent.as_str(), "BCDFGHJK"] {
        let bad = call(
            hub,
            "POST",
            "/v1/enroll",
            Some(&json!({"code": code, "deviceName": "Brian's iPhone", "platform": "ios"})),
            phone_token,
        )
        .await;
        assert_eq!(bad.code(), "invalid_code", "{code}");
        assert_eq!(
            hub.get("/v1/me", Some(phone_token)).await.status,
            StatusCode::OK
        );
        assert!(exists(&pool, "users", phone_who.user_id).await);
    }

    let code = mint_code(&setup, &seeded).await;
    let enrolled = call(
        hub,
        "POST",
        "/v1/enroll",
        Some(&json!({"code": code, "deviceName": "Brian's iPhone", "platform": "ios"})),
        phone_token,
    )
    .await;
    assert_eq!(enrolled.status, StatusCode::OK, "{}", enrolled.body);
    assert_eq!(enrolled.body["org"]["slug"], "cacheplane");
    assert_eq!(enrolled.body["user"]["username"], "blove");

    // The new token is the code's account's; the phone's old device and user are gone.
    let me = hub.get("/v1/me", Some(token(&enrolled.body))).await;
    assert_eq!(me.status, StatusCode::OK, "{}", me.body);
    assert_eq!(me.body["platform"], "ios");
    let identities = me.body["identities"].as_array().unwrap();
    assert_eq!(identities.len(), 1, "{}", me.body);
    assert_eq!(identities[0]["kind"], "passkey");
    assert_eq!(
        hub.get("/v1/me", Some(phone_token)).await.status,
        StatusCode::UNAUTHORIZED
    );
    assert!(!exists(&pool, "users", phone_who.user_id).await);
    assert!(!exists(&pool, "orgs", phone_who.org_id).await);
    for (table, n) in org_rows(&pool, phone_who.org_id).await {
        assert_eq!(n, 0, "{table} still has rows of the merged-away account");
    }
    assert_eq!(tokens(&pool, phone_device.device_id).await, 0);

    // The phone's passkey now signs in to the code's account.
    let signed_in = sign_in(hub, &mut phone_keys, 0, device("Brian's iPhone", "ios")).await;
    assert_eq!(signed_in.status, StatusCode::OK, "{}", signed_in.body);
    assert_eq!(signed_in.body["user"]["username"], "blove");
    assert_eq!(signed_in.body["org"]["slug"], "cacheplane");
}

#[sqlx::test(migrations = false)]
async fn enroll_with_token_of_account_with_mac_is_merge_refused(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let (seeded, blove_mac) = enrolled_blove(&setup).await;

    // An account that signed in on a Mac once.
    let mut keys = Authenticator::new(ORIGIN);
    let phone = sign_up(hub, &mut keys, device("iPhone", "ios")).await;
    let on_mac = sign_in(hub, &mut keys, 0, device("Other Mac", "macos")).await;
    assert_eq!(on_mac.status, StatusCode::OK);

    let code = mint_code(&setup, &seeded).await;
    let body = json!({"code": code, "deviceName": "iPhone", "platform": "ios"});
    let refused = call(hub, "POST", "/v1/enroll", Some(&body), token(&phone)).await;
    assert_eq!(refused.status, StatusCode::CONFLICT, "{}", refused.body);
    assert_eq!(refused.code(), "merge_refused");
    assert_eq!(refused.body["error"]["kind"], "request_error");
    assert_eq!(refused.body["error"]["details"]["reason"], "has_mac");
    // Nothing changed: the phone's session works and the code is still redeemable.
    assert_eq!(
        hub.get("/v1/me", Some(token(&phone))).await.status,
        StatusCode::OK
    );

    // The code's own account, and an account in a shared org, are refused too.
    let own = call(hub, "POST", "/v1/enroll", Some(&body), token(&blove_mac)).await;
    assert_eq!(own.code(), "merge_refused");
    assert_eq!(own.body["error"]["details"]["reason"], "same_account");
    // A member of a shared org, pairing with a phone-only account's code: `shared_org`.
    let mut other_keys = Authenticator::new(ORIGIN);
    let other = sign_up(hub, &mut other_keys, device("iPhone", "ios")).await;
    let other_code = devices::create_enrollment_code(
        &setup.admin,
        principal(hub, token(&other)).await.org_id,
        principal(hub, token(&other)).await.user_id,
        TEN_MINUTES,
    )
    .await
    .unwrap();
    let other_body = json!({"code": other_code, "deviceName": "Mac", "platform": "ios"});
    let shared = call(
        hub,
        "POST",
        "/v1/enroll",
        Some(&other_body),
        token(&blove_mac),
    )
    .await;
    assert_eq!(shared.status, StatusCode::CONFLICT, "{}", shared.body);
    assert_eq!(shared.code(), "merge_refused");
    assert_eq!(shared.body["error"]["details"]["reason"], "shared_org");

    // An invalid bearer is unauthorized, whatever the code.
    for auth in ["Bearer not-a-token", "Basic abc", "Bearer"] {
        let answer = hub
            .send(
                "POST",
                "/v1/enroll",
                Some(&body),
                &[("authorization", auth)],
            )
            .await;
        assert_eq!(answer.status, StatusCode::UNAUTHORIZED, "{auth}");
        assert_eq!(answer.code(), "unauthorized");
    }

    let plain = hub.post("/v1/enroll", Some(&body)).await;
    assert_eq!(plain.status, StatusCode::OK, "{}", plain.body);
}

/// A phone that paired with the code's account before (and logged out), then signed up on its own,
/// pairs again with a merge: it keeps its earlier device of the code's account. A candidate of the
/// token's (merged-away) account is never reused for the code's account, even when it comes first.
#[sqlx::test(migrations = false)]
async fn enroll_merging_reuses_only_a_device_of_the_codes_account(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let (seeded, _mac) = enrolled_blove(&setup).await;

    let code = mint_code(&setup, &seeded).await;
    let paired = hub
        .post(
            "/v1/enroll",
            Some(&json!({"code": code, "deviceName": "iPhone", "platform": "ios"})),
        )
        .await;
    assert_eq!(paired.status, StatusCode::OK, "{}", paired.body);
    let blove_phone = paired.body["deviceId"].as_str().unwrap().to_string();
    let logged_out = call(
        hub,
        "DELETE",
        "/v1/sessions/self",
        None,
        token(&paired.body),
    )
    .await;
    assert_eq!(
        logged_out.status,
        StatusCode::NO_CONTENT,
        "{}",
        logged_out.body
    );

    let mut phone_keys = Authenticator::new(ORIGIN);
    let phone = sign_up(hub, &mut phone_keys, device("Brian's iPhone", "ios")).await;
    let own_device: Uuid = phone["deviceId"].as_str().unwrap().parse().unwrap();
    let phone_who = principal(hub, token(&phone)).await;

    let code = mint_code(&setup, &seeded).await;
    let body = json!({
        "code": code,
        "deviceName": "Brian's iPhone",
        "platform": "ios",
        "deviceId": own_device,
        "candidateDeviceIds": [blove_phone],
    });
    let enrolled = call(hub, "POST", "/v1/enroll", Some(&body), token(&phone)).await;
    assert_eq!(enrolled.status, StatusCode::OK, "{}", enrolled.body);
    assert_eq!(enrolled.body["user"]["username"], "blove");
    assert_eq!(enrolled.body["deviceId"], blove_phone.as_str());
    let me = hub.get("/v1/me", Some(token(&enrolled.body))).await;
    assert_eq!(me.status, StatusCode::OK, "{}", me.body);
    assert_eq!(me.body["deviceName"], "Brian's iPhone");
    // The merged-away account's device is gone, not moved.
    assert!(!exists(&pool, "devices", own_device).await);
    assert!(!exists(&pool, "users", phone_who.user_id).await);

    // Offering only the merged-away account's device makes a new one.
    let mut other_keys = Authenticator::new(ORIGIN);
    let other = sign_up(hub, &mut other_keys, device("iPad", "ios")).await;
    let other_device = other["deviceId"].as_str().unwrap().to_string();
    let code = mint_code(&setup, &seeded).await;
    let body = json!({
        "code": code,
        "deviceName": "iPad",
        "platform": "ios",
        "candidateDeviceIds": [other_device],
    });
    let enrolled = call(hub, "POST", "/v1/enroll", Some(&body), token(&other)).await;
    assert_eq!(enrolled.status, StatusCode::OK, "{}", enrolled.body);
    let new_id = enrolled.body["deviceId"].as_str().unwrap();
    assert_ne!(new_id, other_device.as_str());
    assert_ne!(new_id, blove_phone.as_str());
}

#[sqlx::test(migrations = false)]
async fn enroll_without_token_unchanged(pool: PgPool) {
    let setup = setup(&pool).await;
    let (seeded, mac) = enrolled_blove(&setup).await;
    let mut keys: Vec<&str> = mac
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    keys.sort_unstable();
    assert_eq!(keys, ["deviceId", "org", "token", "user"]);
    assert_eq!(
        mac["org"],
        json!({"slug": "cacheplane", "name": "Cacheplane"})
    );
    assert_eq!(
        mac["user"],
        json!({"username": "blove", "displayName": "Brian Love"})
    );

    // A second device of the same user, with no token, simply enrolls.
    let code = mint_code(&setup, &seeded).await;
    let phone = setup
        .hub
        .post(
            "/v1/enroll",
            Some(&json!({"code": code, "deviceName": "iPhone", "platform": "ios"})),
        )
        .await;
    assert_eq!(phone.status, StatusCode::OK, "{}", phone.body);
    assert_eq!(
        setup.hub.get("/v1/me", Some(token(&mac))).await.status,
        StatusCode::OK
    );
}

// ---- Logging ----

/// Everything a subscriber writes, kept for the assertion.
#[derive(Clone, Default)]
struct Captured(Arc<Mutex<Vec<u8>>>);

impl Captured {
    fn text(&self) -> String {
        String::from_utf8_lossy(&self.0.lock().unwrap()).into_owned()
    }
}

impl std::io::Write for Captured {
    fn write(&mut self, buf: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(buf);
        Ok(buf.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl<'a> tracing_subscriber::fmt::MakeWriter<'a> for Captured {
    type Writer = Captured;

    fn make_writer(&'a self) -> Captured {
        self.clone()
    }
}

#[sqlx::test(migrations = false)]
async fn no_secret_in_logs(pool: PgPool) {
    // The hub's own subscriber at the most verbose filter, as the process-wide subscriber (see
    // the same test in `auth.rs` for why a thread-local one is not enough).
    let filter = b4hub::cli::Settings::from_pairs([("B4HUB_LOG", "trace")])
        .log_filter()
        .unwrap();
    let captured = Captured::default();
    let subscriber =
        b4hub::logging::subscriber(filter, b4hub::cli::LogFormat::Json, captured.clone());
    tracing::subscriber::set_global_default(subscriber)
        .expect("no other test in this binary sets a subscriber");

    let setup = setup_with(&pool, Some(Recording::default())).await;
    let hub = &setup.hub;
    let mut secrets: Vec<String> = Vec::new();

    // Add a passkey to an enrolled user.
    let (seeded, blove) = enrolled_blove(&setup).await;
    secrets.push(token(&blove).into());
    let begun = call(hub, "POST", ADD_BEGIN, None, token(&blove)).await;
    secrets.push(
        begun.body["registration"]["publicKey"]["challenge"]
            .as_str()
            .unwrap()
            .into(),
    );
    let mut keys = Authenticator::new(ORIGIN);
    let attestation = keys.register(&begun.body["registration"]);
    for field in ["clientDataJSON", "attestationObject"] {
        secrets.push(attestation["response"][field].as_str().unwrap().into());
    }
    secrets.push(URL_SAFE_NO_PAD.encode(&keys.credentials[0].id));
    let added = call(
        hub,
        "POST",
        ADD_FINISH,
        Some(&json!({"ceremonyId": begun.body["ceremonyId"], "attestation": attestation})),
        token(&blove),
    )
    .await;
    assert_eq!(added.status, StatusCode::OK, "{}", added.body);

    // A phone-only account merges while pairing.
    let mut phone_keys = Authenticator::new(ORIGIN);
    let phone = sign_up(hub, &mut phone_keys, device("iPhone", "ios")).await;
    secrets.push(token(&phone).into());
    let code = mint_code(&setup, &seeded).await;
    secrets.push(code.clone());
    let merged = call(
        hub,
        "POST",
        "/v1/enroll",
        Some(&json!({"code": code, "deviceName": "iPhone", "platform": "ios"})),
        token(&phone),
    )
    .await;
    assert_eq!(merged.status, StatusCode::OK, "{}", merged.body);
    secrets.push(token(&merged.body).into());

    // Log out, then delete an account holding an Apple refresh token.
    assert_eq!(
        call(
            hub,
            "DELETE",
            "/v1/sessions/self",
            None,
            token(&merged.body)
        )
        .await
        .status,
        StatusCode::NO_CONTENT
    );
    let mut doomed_keys = Authenticator::new(ORIGIN);
    let doomed = sign_up(hub, &mut doomed_keys, device("Mac", "macos")).await;
    secrets.push(token(&doomed).into());
    let identity = apple(
        &hub.state.config.secret_key,
        "001.doomed",
        Some("rt-plaintext-secret"),
    );
    if let Identity::Apple {
        refresh_enc: Some(sealed),
        ..
    } = &identity
    {
        secrets.push(format!("{sealed:?}"));
    }
    accounts::add_identity(
        &hub.state.db,
        principal(hub, token(&doomed)).await,
        identity,
    )
    .await
    .unwrap();
    secrets.push("rt-plaintext-secret".into());
    // Step up with a passkey: the challenge, the assertion, and the grant stay out of the logs.
    let begun = hub
        .stepped("POST", common::STEP_UP_BEGIN, None, token(&doomed), None)
        .await;
    secrets.push(
        begun.body["authentication"]["publicKey"]["challenge"]
            .as_str()
            .unwrap()
            .into(),
    );
    let assertion = doomed_keys.assert(&begun.body["authentication"]);
    for field in ["clientDataJSON", "authenticatorData", "signature"] {
        secrets.push(assertion["response"][field].as_str().unwrap().into());
    }
    let finished = hub
        .stepped(
            "POST",
            common::STEP_UP_FINISH,
            Some(&json!({"ceremonyId": begun.body["ceremonyId"], "assertion": assertion})),
            token(&doomed),
            None,
        )
        .await;
    let grant = finished.body["stepUp"].as_str().unwrap().to_string();
    secrets.push(grant.clone());
    assert_eq!(
        hub.stepped("DELETE", "/v1/me", None, token(&doomed), Some(&grant))
            .await
            .status,
        StatusCode::NO_CONTENT
    );

    // Step up with an operator's code: neither the code (taken or refused) nor the grant is logged.
    let blove_who = Principal {
        org_id: seeded.org_id,
        user_id: seeded.user_id,
    };
    let code = operator_code(&setup, blove_who).await;
    secrets.push(code.clone());
    let wrong = devices::create_enrollment_code(
        &setup.admin,
        blove_who.org_id,
        blove_who.user_id,
        Duration::ZERO,
    )
    .await
    .unwrap();
    secrets.push(wrong.clone());
    let refused = step_up_code(hub, &wrong, token(&blove)).await;
    assert_eq!(refused.code(), "invalid_code");
    let granted = step_up_code(hub, &code, token(&blove)).await;
    assert_eq!(granted.status, StatusCode::OK, "{}", granted.body);
    secrets.push(granted.body["stepUp"].as_str().unwrap().into());

    let text = captured.text();
    for line in [
        "a step-up code was refused",
        "added a passkey",
        "stepped up",
        "merged a phone-only account while pairing",
        "ended a session",
        "deleted an account",
    ] {
        assert!(text.contains(line), "{line} is not logged:\n{text}");
    }
    for secret in &secrets {
        assert!(
            !text.contains(secret.as_str()),
            "{secret} is in the log:\n{text}"
        );
    }
    assert!(!text.contains("webauthn.create"), "{text}");
}

#[sqlx::test(migrations = false)]
async fn maintenance_pauses_sign_in_and_account_writes(pool: PgPool) {
    let Setup { hub, .. } = setup(&pool).await;
    let mut authenticator = Authenticator::new(ORIGIN);
    let session = sign_up(&hub, &mut authenticator, device("iPhone", "ios")).await;
    let token = session["token"].as_str().unwrap();
    hub.state.maintenance.set(Some(Maintenance {
        mode: MaintenanceMode::ReadOnly,
        message: None,
        since: "2026-11-02T10:15:30Z".into(),
    }));

    let ceremony =
        json!({"ceremonyId": Uuid::nil(), "attestation": {}, "device": device("x", "ios")});
    for answer in [
        hub.post(BEGIN, None).await,
        hub.post(FINISH, Some(&ceremony)).await,
        call(
            &hub,
            "PUT",
            "/v1/me/profile",
            Some(&json!({"fullName": "A"})),
            token,
        )
        .await,
        call(&hub, "POST", ADD_BEGIN, None, token).await,
        call(&hub, "POST", common::STEP_UP_BEGIN, None, token).await,
        call(
            &hub,
            "POST",
            common::STEP_UP_FINISH,
            Some(&json!({"ceremonyId": Uuid::nil(), "assertion": {}})),
            token,
        )
        .await,
        call(
            &hub,
            "POST",
            STEP_UP_CODE,
            Some(&json!({"code": "BCDFGHJK"})),
            token,
        )
        .await,
        call(
            &hub,
            "DELETE",
            &format!("/v1/me/identities/{}", Uuid::nil()),
            None,
            token,
        )
        .await,
        call(&hub, "DELETE", "/v1/sessions/self", None, token).await,
        call(&hub, "DELETE", "/v1/me", None, token).await,
    ] {
        assert_eq!(
            answer.status,
            StatusCode::SERVICE_UNAVAILABLE,
            "{}",
            answer.body
        );
        assert_eq!(answer.code(), "maintenance");
        assert_eq!(answer.headers["retry-after"], "30");
    }
    // Reads continue, and the session still works once writes resume.
    assert_eq!(
        hub.get("/v1/auth/config", None).await.status,
        StatusCode::OK
    );
    assert_eq!(hub.get("/v1/me", Some(token)).await.status, StatusCode::OK);
    hub.state.maintenance.set(None);
    let answer = call(
        &hub,
        "PUT",
        "/v1/me/profile",
        Some(&json!({"fullName": "A"})),
        token,
    )
    .await;
    assert_eq!(answer.status, StatusCode::OK, "{}", answer.body);
}

#[sqlx::test(migrations = false)]
async fn lifecycle_removal_requires_fresh_step_up(pool: PgPool) {
    let setup = setup(&pool).await;
    let hub = &setup.hub;
    let mut keys = Authenticator::new(ORIGIN);
    let mac = sign_up(hub, &mut keys, device("Mac", "macos")).await;
    let phone = sign_in(hub, &mut keys, 0, device("Phone", "ios")).await;
    let caller = token(&phone.body);
    let rows = hub.get("/v1/devices", Some(caller)).await.body;
    let target = rows["devices"]
        .as_array()
        .unwrap()
        .iter()
        .find(|r| r["platform"] == "macos")
        .unwrap();
    let body = json!({"deviceId":target["id"],"revision":target["revision"]});
    let path = "/v1/devices/revoke";
    assert_eq!(
        hub.stepped("POST", path, Some(&body), caller, None)
            .await
            .code(),
        "step_up_required"
    );
    let grant = hub.step_up(&mut keys, 0, caller).await;
    assert_eq!(
        hub.stepped("POST", path, Some(&body), caller, Some(&grant))
            .await
            .status,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        hub.stepped("POST", path, Some(&body), caller, Some(&grant))
            .await
            .code(),
        "step_up_required"
    );
    assert_eq!(
        hub.get("/v1/me", Some(token(&mac))).await.status,
        StatusCode::UNAUTHORIZED
    );
}
