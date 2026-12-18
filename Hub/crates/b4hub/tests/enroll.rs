//! Device enrollment, bearer authentication, and the `enroll` command against a real PostgreSQL.
//! Run with `source <(../scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::net::SocketAddr;
use std::time::Duration;

use axum::body::{to_bytes, Body};
use axum::extract::ConnectInfo;
use axum::http::{header, Request, StatusCode};
use axum::routing::post;
use axum::Router;
use b4hub::auth::AuthedDevice;
use b4hub::cli::{self, Cli, CliError};
use b4hub::error::ApiJson;
use b4hub::routes::enroll::EnrollRequest;
use b4hub::serve::{self, AppState};
use b4hub_core::tokens::hash_token;
use b4hub_db::{devices, orgs, Db};
use clap::Parser;
use serde_json::{json, Value};
use sqlx::types::Uuid;
use sqlx::PgPool;
use tower::ServiceExt;
use url::Url;

const TEN_MINUTES: Duration = Duration::from_secs(600);

fn admin_url(pool: &PgPool) -> String {
    let base = std::env::var("DATABASE_URL").expect("DATABASE_URL is set by test-db.sh");
    let mut url = Url::parse(&base).unwrap();
    let database = pool
        .connect_options()
        .get_database()
        .expect("test pool has a database")
        .to_string();
    url.set_path(&format!("/{database}"));
    url.to_string()
}

fn app_url(pool: &PgPool) -> String {
    let mut url = Url::parse(&admin_url(pool)).unwrap();
    url.set_username("b4hub_app").unwrap();
    url.set_password(Some("pw-test")).unwrap();
    url.to_string()
}

/// The owner handle (for seeding and inspection) and the app state (connected as `b4hub_app`).
async fn migrated(pool: &PgPool) -> (Db, AppState) {
    b4hub_db::migrate::run(&admin_url(pool), &app_url(pool))
        .await
        .unwrap();
    let admin = Db::connect(&admin_url(pool)).await.unwrap();
    let app = Db::connect(&app_url(pool)).await.unwrap();
    (admin, common::state(app))
}

async fn seed_blove(admin: &Db) -> orgs::SeedOutcome {
    orgs::seed(
        admin,
        "cacheplane",
        "Cacheplane",
        "blove",
        "Brian Love",
        "b@example.test",
    )
    .await
    .unwrap()
}

/// Sends one request through `router` and returns the status and the JSON body (`Null` when the
/// body is empty). A non-empty body that is not JSON fails the test: every answer must be JSON.
/// Every request comes from one peer address, as `serve::run` would hand the rate limits.
async fn send_to(
    router: Router,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: Option<&str>,
) -> (StatusCode, Value) {
    let mut request = Request::builder().method(method).uri(path);
    if let Some(token) = token {
        request = request.header(header::AUTHORIZATION, format!("Bearer {token}"));
    }
    let request = match body {
        Some(body) => request
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(body.to_string())),
        None => request.body(Body::empty()),
    }
    .unwrap();
    let mut request = request;
    request
        .extensions_mut()
        .insert(ConnectInfo(SocketAddr::from(([192, 0, 2, 7], 50_000))));
    let response = router.oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = to_bytes(response.into_body(), 64 * 1024).await.unwrap();
    let value = if bytes.is_empty() {
        Value::Null
    } else {
        serde_json::from_slice(&bytes).unwrap_or_else(|_| {
            panic!(
                "{method} {path} answered {status} with a body that is not JSON: {:?}",
                String::from_utf8_lossy(&bytes)
            )
        })
    };
    (status, value)
}

async fn send(
    state: &AppState,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: Option<&str>,
) -> (StatusCode, Value) {
    send_to(serve::router(state.clone()), method, path, token, body).await
}

fn enroll_body(code: &str) -> String {
    json!({"code": code, "deviceName": "Brian's Mac", "platform": "macos"}).to_string()
}

fn error_code(body: &Value) -> &str {
    body["error"]["details"]["code"]
        .as_str()
        .unwrap_or_default()
}

#[sqlx::test(migrations = false)]
async fn enroll_then_me_then_revoke(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let code = devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
        .await
        .unwrap();

    let (status, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&enroll_body(&code)),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let token = body["token"].as_str().expect("a token").to_string();
    let device_id = body["deviceId"].as_str().expect("a device id").to_string();
    assert_eq!(
        body["org"],
        json!({"slug": "cacheplane", "name": "Cacheplane"})
    );
    assert_eq!(
        body["user"],
        json!({"username": "blove", "displayName": "Brian Love"})
    );

    let (status, me) = send(&state, "GET", "/v1/me", Some(&token), None).await;
    assert_eq!(status, StatusCode::OK, "{me}");
    assert_eq!(me["deviceId"], device_id);
    assert_eq!(me["deviceName"], "Brian's Mac");
    assert_eq!(me["platform"], "macos");
    assert_eq!(
        me["org"],
        json!({"slug": "cacheplane", "name": "Cacheplane"})
    );
    // `fullName` was added with sign-in; the enrollment-era fields are unchanged.
    assert_eq!(
        me["user"],
        json!({"username": "blove", "displayName": "Brian Love", "fullName": "Brian Love"})
    );
    assert_eq!(me["onboarded"], true);
    assert!(
        me["createdAt"].as_str().is_some_and(|s| s.ends_with('Z')),
        "{me}"
    );

    // The code is single-use.
    let (status, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&enroll_body(&code)),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(error_code(&body), "invalid_code");

    // An unknown field is refused, and a fresh code is not consumed by a request that is refused.
    let fresh = devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
        .await
        .unwrap();
    let with_extra = json!({"code": fresh, "deviceName": "x", "platform": "ios", "extra": 1});
    let (status, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&with_extra.to_string()),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(error_code(&body), "invalid_request");
    assert_eq!(body["error"]["kind"], "request_error");
    let (status, _) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&json!({"code": fresh, "deviceName": "Phone", "platform": "ios"}).to_string()),
    )
    .await;
    assert_eq!(status, StatusCode::OK);

    // A bad token with a body that is not JSON is 401 on a route that reads a JSON body: the
    // credential is checked before the body is.
    let probe = Router::new()
        .route(
            "/probe",
            post(|_device: AuthedDevice, ApiJson(_): ApiJson<EnrollRequest>| async { "ok" }),
        )
        .with_state(state.clone());
    let (status, body) = send_to(
        probe.clone(),
        "POST",
        "/probe",
        Some("not-a-real-token"),
        Some("not json"),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(error_code(&body), "unauthorized");
    // The same body with a good token is a 400, so the 401 above was the credential check.
    let (status, body) = send_to(probe, "POST", "/probe", Some(&token), Some("not json")).await;
    assert_eq!(status, StatusCode::BAD_REQUEST);
    assert_eq!(error_code(&body), "invalid_request");

    // A bad token on /v1/me is 401 too.
    let (status, bad) = send(&state, "GET", "/v1/me", Some("bad"), Some("not json")).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(error_code(&bad), "unauthorized");

    // Revoking: 204, then the same token is refused with the same body as any other bad token.
    let (status, body) = send(&state, "DELETE", "/v1/devices/self", Some(&token), None).await;
    assert_eq!((status, body), (StatusCode::NO_CONTENT, Value::Null));
    let (status, revoked) = send(&state, "GET", "/v1/me", Some(&token), None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(revoked, bad);

    // Revoking deletes the token rows and marks the device; the device row itself stays.
    let device: Uuid = device_id.parse().unwrap();
    let tokens: i64 = sqlx::query_scalar("SELECT count(*) FROM device_tokens WHERE device_id = $1")
        .bind(device)
        .fetch_one(&admin.pool)
        .await
        .unwrap();
    assert_eq!(tokens, 0);
    let mut tx = admin.tenant_tx(seeded.org_id).await.unwrap();
    let revoked_at: Option<bool> =
        sqlx::query_scalar("SELECT revoked_at IS NOT NULL FROM devices WHERE id = $1")
            .bind(device)
            .fetch_one(&mut *tx)
            .await
            .unwrap();
    tx.rollback().await.unwrap();
    assert_eq!(revoked_at, Some(true));
}

#[sqlx::test(migrations = false)]
async fn only_the_hash_of_the_token_is_stored(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let code = devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
        .await
        .unwrap();
    let (_, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&enroll_body(&code)),
    )
    .await;
    let token = body["token"].as_str().unwrap().to_string();

    let hash = hash_token(&token);
    let matching: i64 =
        sqlx::query_scalar("SELECT count(*) FROM device_tokens WHERE token_hash = $1")
            .bind(&hash[..])
            .fetch_one(&admin.pool)
            .await
            .unwrap();
    assert_eq!(matching, 1);

    // The token appears in no row of any table that holds enrollment state, in any encoding the
    // database would render it in (the hash column is bytea, shown as hex).
    for table in ["device_tokens", "enrollment_codes"] {
        let rows: Vec<String> =
            sqlx::query_scalar(&format!("SELECT row_to_json(t)::text FROM {table} t"))
                .fetch_all(&admin.pool)
                .await
                .unwrap();
        assert!(!rows.is_empty(), "{table} has rows");
        assert!(rows.iter().all(|row| !row.contains(&token)), "{table}");
    }
    let mut tx = admin.tenant_tx(seeded.org_id).await.unwrap();
    let rows: Vec<String> = sqlx::query_scalar("SELECT row_to_json(t)::text FROM devices t")
        .fetch_all(&mut *tx)
        .await
        .unwrap();
    assert!(!rows.is_empty() && rows.iter().all(|row| !row.contains(&token)));
    tx.rollback().await.unwrap();
    // The code is stored hashed too.
    let codes: Vec<String> =
        sqlx::query_scalar("SELECT row_to_json(t)::text FROM enrollment_codes t")
            .fetch_all(&admin.pool)
            .await
            .unwrap();
    assert!(codes.iter().all(|row| !row.contains(&code)));
}

#[sqlx::test(migrations = false)]
async fn expired_code_is_rejected(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let code =
        devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, Duration::ZERO)
            .await
            .unwrap();
    let (status, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&enroll_body(&code)),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(error_code(&body), "invalid_code");
}

#[sqlx::test(migrations = false)]
async fn codes_match_in_any_case_and_unknown_codes_are_invalid(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let code = devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
        .await
        .unwrap();
    assert_eq!(code.len(), 8);

    let (status, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&enroll_body("BBBBBBBB")),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(error_code(&body), "invalid_code");

    let (status, _) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&enroll_body(&code.to_lowercase())),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
}

#[sqlx::test(migrations = false)]
async fn a_code_can_be_redeemed_only_once_even_concurrently(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let code = devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
        .await
        .unwrap();

    let attempts = (0..8).map(|_| {
        let db = state.db.clone();
        let code = code.clone();
        tokio::spawn(async move { devices::redeem(&db, &code, "Mac", "macos").await })
    });
    let mut won = 0;
    for attempt in attempts {
        match attempt.await.unwrap() {
            Ok(_) => won += 1,
            Err(b4hub_db::Error::InvalidCode) => {}
            Err(other) => panic!("unexpected {other}"),
        }
    }
    assert_eq!(won, 1);
    let device_count: i64 = {
        let mut tx = admin.tenant_tx(seeded.org_id).await.unwrap();
        let n = sqlx::query_scalar("SELECT count(*) FROM devices")
            .fetch_one(&mut *tx)
            .await
            .unwrap();
        tx.rollback().await.unwrap();
        n
    };
    assert_eq!(device_count, 1);
}

#[sqlx::test(migrations = false)]
async fn invalid_requests_and_credentials_are_all_the_json_envelope(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let code = devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
        .await
        .unwrap();

    // Malformed JSON, a missing field, and an unsupported platform are 400 invalid_request, and
    // none of them uses up the code.
    for body in [
        "{".to_string(),
        json!({"code": code}).to_string(),
        json!({"code": code, "deviceName": "Mac", "platform": "windows"}).to_string(),
        json!({"code": code, "deviceName": "  ", "platform": "macos"}).to_string(),
    ] {
        let (status, response) = send(&state, "POST", "/v1/enroll", None, Some(&body)).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
        assert_eq!(error_code(&response), "invalid_request", "{body}");
    }
    // A body that is not declared as JSON is refused as an invalid request, not a plain-text 415.
    let mut request = Request::post("/v1/enroll")
        .body(Body::from(enroll_body(&code)))
        .unwrap();
    request
        .extensions_mut()
        .insert(ConnectInfo(SocketAddr::from(([192, 0, 2, 7], 50_000))));
    let response = serve::router(state.clone()).oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::BAD_REQUEST);
    let bytes = to_bytes(response.into_body(), 4096).await.unwrap();
    let envelope: Value = serde_json::from_slice(&bytes).unwrap();
    assert_eq!(error_code(&envelope), "invalid_request");

    // A wrong method on a known path is still the envelope.
    let (status, response) = send(&state, "GET", "/v1/enroll", None, None).await;
    assert_eq!(status, StatusCode::METHOD_NOT_ALLOWED);
    assert_eq!(error_code(&response), "method_not_allowed");

    // The code still works after all of that.
    let (status, _) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&enroll_body(&code)),
    )
    .await;
    assert_eq!(status, StatusCode::OK);

    // A missing header, another scheme, and an empty token are the same 401 as a wrong token.
    let (status, reference) = send(&state, "GET", "/v1/me", Some("wrong"), None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    for header_value in [
        None,
        Some("Basic dXNlcjpwYXNz"),
        Some("Bearer "),
        Some("Bearer"),
    ] {
        let mut request = Request::get("/v1/me");
        if let Some(value) = header_value {
            request = request.header(header::AUTHORIZATION, value);
        }
        let response = serve::router(state.clone())
            .oneshot(request.body(Body::empty()).unwrap())
            .await
            .unwrap();
        assert_eq!(
            response.status(),
            StatusCode::UNAUTHORIZED,
            "{header_value:?}"
        );
        let bytes = to_bytes(response.into_body(), 4096).await.unwrap();
        let body: Value = serde_json::from_slice(&bytes).unwrap();
        assert_eq!(body, reference, "{header_value:?}");
    }
}

#[sqlx::test(migrations = false)]
async fn each_device_belongs_to_the_org_and_user_of_its_code(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let a = seed_blove(&admin).await;
    let b = orgs::seed(&admin, "other", "Other Org", "eve", "Eve", "e@example.test")
        .await
        .unwrap();

    let mut tokens = Vec::new();
    for seeded in [&a, &b] {
        let code =
            devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
                .await
                .unwrap();
        let (status, body) = send(
            &state,
            "POST",
            "/v1/enroll",
            None,
            Some(&enroll_body(&code)),
        )
        .await;
        assert_eq!(status, StatusCode::OK);
        tokens.push(body["token"].as_str().unwrap().to_string());
    }

    let (_, me_a) = send(&state, "GET", "/v1/me", Some(&tokens[0]), None).await;
    let (_, me_b) = send(&state, "GET", "/v1/me", Some(&tokens[1]), None).await;
    assert_eq!(me_a["org"]["slug"], "cacheplane");
    assert_eq!(me_a["user"]["username"], "blove");
    assert_eq!(me_b["org"]["slug"], "other");
    assert_eq!(me_b["user"]["username"], "eve");

    // Revoking one device leaves the other working.
    send(&state, "DELETE", "/v1/devices/self", Some(&tokens[0]), None).await;
    let (status, _) = send(&state, "GET", "/v1/me", Some(&tokens[1]), None).await;
    assert_eq!(status, StatusCode::OK);
}

/// Enrolls a fresh device for `seeded` and returns its token and id.
async fn enroll_device(admin: &Db, state: &AppState, seeded: &orgs::SeedOutcome) -> (String, Uuid) {
    let code = devices::create_enrollment_code(admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
        .await
        .unwrap();
    let (status, body) = send(state, "POST", "/v1/enroll", None, Some(&enroll_body(&code))).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    (
        body["token"].as_str().unwrap().to_string(),
        body["deviceId"].as_str().unwrap().parse().unwrap(),
    )
}

/// `authenticate` refuses a token whose own row is revoked and a token whose device is revoked,
/// each on its own: the first leaves the device live, the second leaves the token row in place.
/// (`revoke_self` deletes the token rows, so it exercises neither filter.)
#[sqlx::test(migrations = false)]
async fn a_revoked_token_or_a_revoked_device_is_refused_on_its_own(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let (_, reference) = send(&state, "GET", "/v1/me", Some("wrong"), None).await;

    // Device one: only the token row is revoked.
    let (token_one, device_one) = enroll_device(&admin, &state, &seeded).await;
    let (status, _) = send(&state, "GET", "/v1/me", Some(&token_one), None).await;
    assert_eq!(status, StatusCode::OK);
    let revoked = sqlx::query("UPDATE device_tokens SET revoked_at = now() WHERE device_id = $1")
        .bind(device_one)
        .execute(&admin.pool)
        .await
        .unwrap()
        .rows_affected();
    assert_eq!(revoked, 1);
    // Asserted on `authenticate` itself: a route that re-reads the device (`/v1/me`) could mask
    // a missing filter here.
    assert_eq!(
        devices::authenticate(&state.db, &token_one).await.unwrap(),
        None
    );
    let (status, body) = send(&state, "GET", "/v1/me", Some(&token_one), None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(body, reference);
    let mut tx = admin.tenant_tx(seeded.org_id).await.unwrap();
    let live: bool = sqlx::query_scalar("SELECT revoked_at IS NULL FROM devices WHERE id = $1")
        .bind(device_one)
        .fetch_one(&mut *tx)
        .await
        .unwrap();
    tx.rollback().await.unwrap();
    assert!(live, "only the token was revoked");

    // Device two: only the device is revoked; its token row stays, unrevoked.
    let (token_two, device_two) = enroll_device(&admin, &state, &seeded).await;
    let (status, _) = send(&state, "GET", "/v1/me", Some(&token_two), None).await;
    assert_eq!(status, StatusCode::OK);
    let mut tx = admin.tenant_tx(seeded.org_id).await.unwrap();
    let revoked = sqlx::query("UPDATE devices SET revoked_at = now() WHERE id = $1")
        .bind(device_two)
        .execute(&mut *tx)
        .await
        .unwrap()
        .rows_affected();
    tx.commit().await.unwrap();
    assert_eq!(revoked, 1);
    let kept: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM device_tokens WHERE device_id = $1 AND revoked_at IS NULL",
    )
    .bind(device_two)
    .fetch_one(&admin.pool)
    .await
    .unwrap();
    assert_eq!(kept, 1, "the token row is still there and unrevoked");
    assert_eq!(
        devices::authenticate(&state.db, &token_two).await.unwrap(),
        None
    );
    let (status, body) = send(&state, "GET", "/v1/me", Some(&token_two), None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(body, reference);
}

#[sqlx::test(migrations = false)]
async fn last_seen_is_recorded_and_throttled_to_once_a_minute(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let code = devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
        .await
        .unwrap();
    let (_, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&enroll_body(&code)),
    )
    .await;
    let token = body["token"].as_str().unwrap().to_string();
    let device: Uuid = body["deviceId"].as_str().unwrap().parse().unwrap();

    async fn last_seen(admin: &Db, org: Uuid, device: Uuid) -> Option<String> {
        let mut tx = admin.tenant_tx(org).await.unwrap();
        let value = sqlx::query_scalar("SELECT last_seen_at::text FROM devices WHERE id = $1")
            .bind(device)
            .fetch_one(&mut *tx)
            .await
            .unwrap();
        tx.rollback().await.unwrap();
        value
    }

    assert_eq!(last_seen(&admin, seeded.org_id, device).await, None);
    send(&state, "GET", "/v1/me", Some(&token), None).await;
    let first = last_seen(&admin, seeded.org_id, device)
        .await
        .expect("the first authenticated request records last_seen_at");

    // A second request inside the minute does not write again.
    send(&state, "GET", "/v1/me", Some(&token), None).await;
    assert_eq!(
        last_seen(&admin, seeded.org_id, device).await.as_deref(),
        Some(first.as_str())
    );
}

#[sqlx::test(migrations = false)]
async fn enroll_command_resolves_the_org_and_the_user(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;

    // With one org, --org is optional; the code redeems into that org as that user.
    let code = cli::issue_enrollment_code(&admin, "blove", None)
        .await
        .unwrap();
    let enrolled = devices::redeem(&state.db, &code, "Mac", "macos")
        .await
        .unwrap();
    assert_eq!(
        (enrolled.org_id, enrolled.user_id),
        (seeded.org_id, seeded.user_id)
    );
    assert_eq!(enrolled.username, "blove");

    // An unknown user is a configuration error (exit 2) naming --user.
    let error = cli::issue_enrollment_code(&admin, "nobody", None)
        .await
        .unwrap_err();
    assert!(
        matches!(&error, CliError::Config(c) if c.name == "--user"),
        "{error}"
    );
    assert_eq!(error.exit_code(), 2);

    // With several orgs --org is required, and an unknown slug is refused.
    orgs::seed(
        &admin,
        "other",
        "Other",
        "blove",
        "Other Blove",
        "o@example.test",
    )
    .await
    .unwrap();
    let error = cli::issue_enrollment_code(&admin, "blove", None)
        .await
        .unwrap_err();
    assert!(
        matches!(&error, CliError::Config(c) if c.name == "--org"),
        "{error}"
    );
    assert_eq!(error.exit_code(), 2);
    let error = cli::issue_enrollment_code(&admin, "blove", Some("nope"))
        .await
        .unwrap_err();
    assert!(
        matches!(&error, CliError::Config(c) if c.name == "--org"),
        "{error}"
    );

    // --org picks the org; the same username in another org is a different user.
    let code = cli::issue_enrollment_code(&admin, "blove", Some("other"))
        .await
        .unwrap();
    let enrolled = devices::redeem(&state.db, &code, "Mac", "macos")
        .await
        .unwrap();
    assert_eq!(enrolled.org_slug, "other");
    assert_eq!(enrolled.display_name, "Other Blove");

    // The command line parses `--user` and the optional `--org`.
    let parsed = Cli::try_parse_from(["b4hub", "enroll", "--user", "blove", "--org", "other"]);
    match parsed.unwrap().command {
        cli::Command::Enroll(args) => {
            assert_eq!(
                (args.user.as_str(), args.org.as_deref()),
                ("blove", Some("other"))
            );
        }
        other => panic!("parsed as {other:?}"),
    }
    match Cli::try_parse_from(["b4hub", "enroll", "--user", "blove"])
        .unwrap()
        .command
    {
        cli::Command::Enroll(args) => assert_eq!(args.org, None),
        other => panic!("parsed as {other:?}"),
    }
    assert!(Cli::try_parse_from(["b4hub", "enroll"]).is_err());
}

// ---- Pairing codes (M8c) ----

/// Enrolls a fresh device of `platform` for `seeded` and returns its token and id.
async fn enroll_as(
    admin: &Db,
    state: &AppState,
    seeded: &orgs::SeedOutcome,
    platform: &str,
) -> (String, Uuid) {
    let code = devices::create_enrollment_code(admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
        .await
        .unwrap();
    let body = json!({"code": code, "deviceName": "A device", "platform": platform}).to_string();
    let (status, body) = send(state, "POST", "/v1/enroll", None, Some(&body)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    (
        body["token"].as_str().unwrap().to_string(),
        body["deviceId"].as_str().unwrap().parse().unwrap(),
    )
}

async fn mint(state: &AppState, token: &str) -> (StatusCode, Value) {
    send(state, "POST", "/v1/pairing-codes", Some(token), None).await
}

fn phone_enroll_body(code: &str) -> String {
    json!({"code": code, "deviceName": "Brian's iPhone", "platform": "ios"}).to_string()
}

#[sqlx::test(migrations = false)]
async fn a_mac_mints_a_pairing_code_the_phone_redeems(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let (mac_token, mac_id) = enroll_as(&admin, &state, &seeded, "macos").await;

    let (status, body) = mint(&state, &mac_token).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let code = body["code"].as_str().expect("a code").to_string();
    assert_eq!(code.len(), 8, "{code}");
    assert!(body["expiresAt"].as_str().unwrap().ends_with('Z'), "{body}");
    assert!(body.get("hubURL").is_none(), "no public URL is configured");

    // The code records which Mac minted it, and its expiry is five minutes out.
    let (minted_by, seconds): (Option<Uuid>, f64) = sqlx::query_as(
        "SELECT created_by_device_id, extract(epoch FROM expires_at - now())::float8 \
         FROM enrollment_codes WHERE used_at IS NULL",
    )
    .fetch_one(&admin.pool)
    .await
    .unwrap();
    assert_eq!(minted_by, Some(mac_id));
    assert!((290.0..=300.0).contains(&seconds), "{seconds}");

    let (status, enrolled) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&phone_enroll_body(&code)),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{enrolled}");
    let phone_token = enrolled["token"].as_str().unwrap();
    assert_eq!(enrolled["user"]["username"], "blove");
    let (status, me) = send(&state, "GET", "/v1/me", Some(phone_token), None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(me["platform"], "ios");
    assert_eq!(me["user"]["username"], "blove");
    let (_, listed) = send(&state, "GET", "/v1/devices", Some(&mac_token), None).await;
    assert_eq!(listed["devices"].as_array().unwrap().len(), 2, "{listed}");

    // Single use.
    let (status, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&phone_enroll_body(&code)),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(error_code(&body), "invalid_code");
}

#[sqlx::test(migrations = false)]
async fn a_pairing_code_pairs_only_a_phone(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let (mac_token, mac_id) = enroll_as(&admin, &state, &seeded, "macos").await;
    let (_, body) = mint(&state, &mac_token).await;
    let code = body["code"].as_str().unwrap().to_string();

    // Redeemed as a Mac, naming the minting Mac as its candidate, the code matches nothing.
    for platform in ["macos", "cli"] {
        let attempt = json!({"code": code, "deviceName": "not a phone", "platform": platform,
                             "candidateDeviceIds": [mac_id]})
        .to_string();
        let (status, body) = send(&state, "POST", "/v1/enroll", None, Some(&attempt)).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{platform}: {body}");
        assert_eq!(error_code(&body), "invalid_code");
    }
    // The Mac still answers for its own token, and the code is still the phone's to redeem.
    let (status, _) = send(&state, "GET", "/v1/me", Some(&mac_token), None).await;
    assert_eq!(status, StatusCode::OK);
    let (status, enrolled) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&phone_enroll_body(&code)),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{enrolled}");
}

#[sqlx::test(migrations = false)]
async fn pairing_codes_expire_after_five_minutes(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let (mac_token, _) = enroll_as(&admin, &state, &seeded, "macos").await;
    let (_, body) = mint(&state, &mac_token).await;
    let code = body["code"].as_str().unwrap();

    sqlx::query("UPDATE enrollment_codes SET expires_at = now() - interval '1 second'")
        .execute(&admin.pool)
        .await
        .unwrap();
    let (status, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&phone_enroll_body(code)),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    assert_eq!(error_code(&body), "invalid_code");
}

#[sqlx::test(migrations = false)]
async fn only_a_mac_can_mint(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    for platform in ["ios", "cli"] {
        let (token, _) = enroll_as(&admin, &state, &seeded, platform).await;
        let (status, body) = mint(&state, &token).await;
        assert_eq!(status, StatusCode::NOT_FOUND, "{platform}: {body}");
        assert_eq!(error_code(&body), "not_found");
    }
    let (status, _) = send(&state, "POST", "/v1/pairing-codes", None, None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);
    // A refused caller leaves no code and no count behind.
    let held: i64 =
        sqlx::query_scalar("SELECT count(*) FROM enrollment_codes WHERE used_at IS NULL")
            .fetch_one(&admin.pool)
            .await
            .unwrap();
    assert_eq!(held, 0);
}

#[sqlx::test(migrations = false)]
async fn the_eleventh_mint_in_an_hour_is_limited(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let (mac_token, _) = enroll_as(&admin, &state, &seeded, "macos").await;
    for n in 1..=10 {
        let (status, body) = mint(&state, &mac_token).await;
        assert_eq!(status, StatusCode::OK, "mint {n}: {body}");
    }
    let (status, body) = mint(&state, &mac_token).await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "{body}");
    assert_eq!(error_code(&body), "rate_limited");
    assert_eq!(body["error"]["kind"], "request_error");
    let retry = body["error"]["details"]["retryAfterMs"].as_i64().unwrap();
    assert!((1..=3_600_000).contains(&retry), "{retry}");
    let held: i64 =
        sqlx::query_scalar("SELECT count(*) FROM enrollment_codes WHERE used_at IS NULL")
            .fetch_one(&admin.pool)
            .await
            .unwrap();
    assert_eq!(held, 10, "a refused mint stores no code");

    // Mints older than an hour stop counting.
    sqlx::query("UPDATE pairing_mints SET minted_at = now() - interval '61 minutes'")
        .execute(&admin.pool)
        .await
        .unwrap();
    let (status, body) = mint(&state, &mac_token).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[sqlx::test(migrations = false)]
async fn the_limit_is_per_user(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let blove = seed_blove(&admin).await;
    let (blove_token, _) = enroll_as(&admin, &state, &blove, "macos").await;
    let other = orgs::seed(
        &admin,
        "cacheplane",
        "Cacheplane",
        "ada",
        "Ada",
        "a@example.test",
    )
    .await
    .unwrap();
    let (ada_token, _) = enroll_as(&admin, &state, &other, "macos").await;
    for _ in 0..10 {
        assert_eq!(mint(&state, &blove_token).await.0, StatusCode::OK);
    }
    assert_eq!(
        mint(&state, &blove_token).await.0,
        StatusCode::TOO_MANY_REQUESTS
    );
    assert_eq!(mint(&state, &ada_token).await.0, StatusCode::OK);
}

#[sqlx::test(migrations = false)]
async fn the_answer_carries_the_public_hub_url_when_one_is_set(pool: PgPool) {
    let (admin, mut state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let (mac_token, _) = enroll_as(&admin, &state, &seeded, "macos").await;
    state.public_url = Some(Url::parse("https://hub.example.test").unwrap());
    let (status, body) = mint(&state, &mac_token).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["hubURL"], "https://hub.example.test/");
}

#[sqlx::test(migrations = false)]
async fn a_revoked_macs_unused_pairing_code_cannot_be_redeemed(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let (mac_token, _) = enroll_as(&admin, &state, &seeded, "macos").await;
    let (other_token, _) = enroll_as(&admin, &state, &seeded, "macos").await;
    let (_, body) = mint(&state, &mac_token).await;
    let code = body["code"].as_str().unwrap().to_string();
    // Another Mac's code is not the revoked Mac's to withdraw.
    let (_, body) = mint(&state, &other_token).await;
    let kept = body["code"].as_str().unwrap().to_string();

    let (status, _) = send(&state, "DELETE", "/v1/devices/self", Some(&mac_token), None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    let (status, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&phone_enroll_body(&code)),
    )
    .await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
    assert_eq!(error_code(&body), "invalid_code");
    let (status, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&phone_enroll_body(&kept)),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

// ---- Checking a pairing code (D-170) ----

async fn check(state: &AppState, token: Option<&str>, code: &str) -> (StatusCode, Value) {
    let body = json!({ "code": code }).to_string();
    send(state, "POST", "/v1/pairing-codes/check", token, Some(&body)).await
}

#[sqlx::test(migrations = false)]
async fn a_phone_checks_a_pairing_code_without_spending_it(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let (mac_token, _) = enroll_as(&admin, &state, &seeded, "macos").await;
    let (phone_token, _) = enroll_as(&admin, &state, &seeded, "ios").await;
    let other = orgs::seed(&admin, "acme", "Acme", "wile", "Wile E.", "w@example.test")
        .await
        .unwrap();
    let (stranger_token, _) = enroll_as(&admin, &state, &other, "ios").await;
    let (_, body) = mint(&state, &mac_token).await;
    let code = body["code"].as_str().unwrap().to_string();

    // The Mac's own phone: its account, however often it asks, and in any case.
    for asked in [code.clone(), code.clone(), code.to_lowercase()] {
        let (status, body) = check(&state, Some(&phone_token), &asked).await;
        assert_eq!(status, StatusCode::OK, "{body}");
        assert_eq!(body, json!({ "sameAccount": true }));
    }
    // Another account's phone: not its account.
    let (status, body) = check(&state, Some(&stranger_token), &code).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body, json!({ "sameAccount": false }));
    // An operator's code for that account counts as any code an iPhone could redeem.
    let operator =
        devices::create_enrollment_code(&admin, other.org_id, other.user_id, TEN_MINUTES)
            .await
            .unwrap();
    let (_, body) = check(&state, Some(&stranger_token), &operator).await;
    assert_eq!(body, json!({ "sameAccount": true }));

    // Nothing was spent: the code still pairs a phone, once.
    let (unused,): (i64,) =
        sqlx::query_as("SELECT count(*) FROM enrollment_codes WHERE used_at IS NULL")
            .fetch_one(&admin.pool)
            .await
            .unwrap();
    assert_eq!(unused, 2);
    let (status, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&phone_enroll_body(&code)),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");

    // A used, an unknown, or an expired code is refused as enroll refuses it.
    let (status, body) = check(&state, Some(&phone_token), &code).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
    assert_eq!(error_code(&body), "invalid_code");
    let (status, body) = check(&state, Some(&phone_token), "BCDFGHJK").await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
    assert_eq!(error_code(&body), "invalid_code");
    let (_, body) = mint(&state, &mac_token).await;
    let expiring = body["code"].as_str().unwrap().to_string();
    sqlx::query("UPDATE enrollment_codes SET expires_at = now() - interval '1 second'")
        .execute(&admin.pool)
        .await
        .unwrap();
    let (status, body) = check(&state, Some(&phone_token), &expiring).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
    assert_eq!(error_code(&body), "invalid_code");
}

#[sqlx::test(migrations = false)]
async fn only_a_signed_in_phone_checks(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let (mac_token, _) = enroll_as(&admin, &state, &seeded, "macos").await;
    let (_, body) = mint(&state, &mac_token).await;
    let code = body["code"].as_str().unwrap().to_string();

    let (status, body) = check(&state, None, &code).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
    assert_eq!(error_code(&body), "unauthorized");
    let (status, body) = check(&state, Some(&mac_token), &code).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    let (status, body) = send(
        &state,
        "POST",
        "/v1/pairing-codes/check",
        Some(&mac_token),
        Some(r#"{"code": "X", "extra": 1}"#),
    )
    .await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
}

#[sqlx::test(migrations = false)]
async fn checks_are_limited_per_client(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let (phone_token, _) = enroll_as(&admin, &state, &seeded, "ios").await;
    for attempt in 0..b4hub::auth_limits::FINISH_PER_MINUTE {
        let (status, body) = check(&state, Some(&phone_token), "BCDFGHJK").await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{attempt}: {body}");
    }
    // Past the limit, refused before the token or the code is looked at.
    let (status, body) = check(&state, Some(&phone_token), "BCDFGHJK").await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "{body}");
    assert_eq!(error_code(&body), "rate_limited");
    let (status, _) = check(&state, None, "BCDFGHJK").await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS);
}

/// Enrolling has its own per-client limit: past it, a request is refused before its code is
/// looked at, and a good code sent then is not used up.
#[sqlx::test(migrations = false)]
async fn enrollments_are_limited_per_client(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    for attempt in 0..b4hub::auth_limits::ENROLL_PER_MINUTE {
        let (status, body) = send(
            &state,
            "POST",
            "/v1/enroll",
            None,
            Some(&enroll_body("BCDFGHJK")),
        )
        .await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{attempt}: {body}");
        assert_eq!(error_code(&body), "invalid_code", "{attempt}");
    }
    let code = fresh_code(&admin, &seeded).await;
    let (status, body) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&enroll_body(&code)),
    )
    .await;
    assert_eq!(status, StatusCode::TOO_MANY_REQUESTS, "{body}");
    assert_eq!(error_code(&body), "rate_limited");
    // Another client is counted on its own, and the refused code still enrolls.
    let mut request = Request::builder()
        .method("POST")
        .uri("/v1/enroll")
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(enroll_body(&code)))
        .unwrap();
    request
        .extensions_mut()
        .insert(ConnectInfo(SocketAddr::from(([198, 51, 100, 9], 50_000))));
    let response = serve::router(state.clone()).oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::OK);
}

// ---- Reusing this device (D-096, X3) ----

/// An enrollment body for `platform` that offers `device_id` and `candidates` to reuse.
fn reusing_body(
    code: &str,
    name: &str,
    platform: &str,
    device_id: Option<Uuid>,
    candidates: Option<Vec<Uuid>>,
) -> String {
    let mut body = json!({"code": code, "deviceName": name, "platform": platform});
    if let Some(id) = device_id {
        body["deviceId"] = json!(id);
    }
    if let Some(ids) = candidates {
        body["candidateDeviceIds"] = json!(ids);
    }
    body.to_string()
}

async fn fresh_code(admin: &Db, seeded: &orgs::SeedOutcome) -> String {
    devices::create_enrollment_code(admin, seeded.org_id, seeded.user_id, TEN_MINUTES)
        .await
        .unwrap()
}

#[sqlx::test(migrations = false)]
async fn enrolling_again_reuses_this_device(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let (first_token, mac_id) = enroll_device(&admin, &state, &seeded).await;
    // The Mac logs out: the session ends, the device is kept.
    let (status, _) = send(
        &state,
        "DELETE",
        "/v1/sessions/self",
        Some(&first_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    // It rejoins with a code, naming its device: the same device, renamed, with a new token.
    let code = fresh_code(&admin, &seeded).await;
    let body = reusing_body(&code, "Brian's MacBook Pro", "macos", Some(mac_id), None);
    let (status, rejoined) = send(&state, "POST", "/v1/enroll", None, Some(&body)).await;
    assert_eq!(status, StatusCode::OK, "{rejoined}");
    assert_eq!(rejoined["deviceId"], mac_id.to_string());
    let token = rejoined["token"].as_str().unwrap().to_string();
    let (status, me) = send(&state, "GET", "/v1/me", Some(&token), None).await;
    assert_eq!(status, StatusCode::OK, "{me}");
    assert_eq!(me["deviceName"], "Brian's MacBook Pro");
    let (_, listed) = send(&state, "GET", "/v1/devices", Some(&token), None).await;
    assert_eq!(listed["devices"].as_array().unwrap().len(), 1, "{listed}");

    // A session a failed log-out left open ends: reusing a device replaces its earlier tokens.
    let code = fresh_code(&admin, &seeded).await;
    let body = reusing_body(
        &code,
        "Brian's MacBook Pro",
        "macos",
        None,
        Some(vec![Uuid::from_u128(7), mac_id]),
    );
    let (status, again) = send(&state, "POST", "/v1/enroll", None, Some(&body)).await;
    assert_eq!(status, StatusCode::OK, "{again}");
    assert_eq!(again["deviceId"], mac_id.to_string());
    let (status, _) = send(&state, "GET", "/v1/me", Some(&token), None).await;
    assert_eq!(status, StatusCode::UNAUTHORIZED);

    // Another platform is not reused.
    let code = fresh_code(&admin, &seeded).await;
    let body = reusing_body(&code, "Brian's iPhone", "ios", Some(mac_id), None);
    let (status, phone) = send(&state, "POST", "/v1/enroll", None, Some(&body)).await;
    assert_eq!(status, StatusCode::OK, "{phone}");
    assert_ne!(phone["deviceId"], mac_id.to_string());
}

#[sqlx::test(migrations = false)]
async fn enrollment_passes_over_foreign_and_revoked_candidates(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let blove = seed_blove(&admin).await;
    let eve = orgs::seed(&admin, "other", "Other Org", "eve", "Eve", "e@example.test")
        .await
        .unwrap();
    let (eve_token, eve_mac) = enroll_device(&admin, &state, &eve).await;
    let (revoked_token, revoked_mac) = enroll_device(&admin, &state, &blove).await;
    let (status, _) = send(
        &state,
        "DELETE",
        "/v1/devices/self",
        Some(&revoked_token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    // Another user's device and a revoked device of this user are passed over: a new device.
    let code = fresh_code(&admin, &blove).await;
    let body = reusing_body(
        &code,
        "Brian's new Mac",
        "macos",
        Some(eve_mac),
        Some(vec![revoked_mac]),
    );
    let (status, enrolled) = send(&state, "POST", "/v1/enroll", None, Some(&body)).await;
    assert_eq!(status, StatusCode::OK, "{enrolled}");
    let new_id = enrolled["deviceId"].as_str().unwrap();
    assert_ne!(new_id, eve_mac.to_string());
    assert_ne!(new_id, revoked_mac.to_string());
    assert_eq!(enrolled["user"]["username"], "blove");

    // Eve's session and device are untouched (not renamed), and the revoked device stays revoked.
    let (status, me) = send(&state, "GET", "/v1/me", Some(&eve_token), None).await;
    assert_eq!(status, StatusCode::OK, "{me}");
    assert_eq!(me["deviceId"], eve_mac.to_string());
    assert_eq!(me["deviceName"], "Brian's Mac");
    let revoked_at: Option<String> =
        sqlx::query_scalar("SELECT revoked_at::text FROM devices WHERE id = $1")
            .bind(revoked_mac)
            .fetch_one(&admin.pool)
            .await
            .unwrap();
    assert!(revoked_at.is_some());
}

#[sqlx::test(migrations = false)]
async fn enrollment_candidates_are_capped_and_validated_before_the_code_is_used(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let seeded = seed_blove(&admin).await;
    let code = fresh_code(&admin, &seeded).await;

    let ids = |n: u128| (1..=n).map(Uuid::from_u128).collect::<Vec<_>>();
    let over = reusing_body(&code, "Mac", "macos", None, Some(ids(33)));
    let malformed_candidate = json!({
        "code": code, "deviceName": "Mac", "platform": "macos",
        "candidateDeviceIds": ["not-a-uuid"],
    })
    .to_string();
    let malformed_id = json!({
        "code": code, "deviceName": "Mac", "platform": "macos", "deviceId": "not-a-uuid",
    })
    .to_string();
    for body in [over, malformed_candidate, malformed_id] {
        let (status, response) = send(&state, "POST", "/v1/enroll", None, Some(&body)).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
        assert_eq!(error_code(&response), "invalid_request", "{body}");
    }

    // None of them used the code up; 32 candidates (and a `deviceId` beside them) is the cap.
    let at_cap = reusing_body(
        &code,
        "Mac",
        "macos",
        Some(Uuid::from_u128(99)),
        Some(ids(32)),
    );
    let (status, body) = send(&state, "POST", "/v1/enroll", None, Some(&at_cap)).await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[sqlx::test(migrations = false)]
async fn lifecycle_receipt_tracks_only_its_redemption(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let owner = seed_blove(&admin).await;
    let (mac, issuer) = enroll_as(&admin, &state, &owner, "macos").await;
    let (other, _) = enroll_as(&admin, &state, &owner, "macos").await;
    let (old, id) = enroll_as(&admin, &state, &owner, "ios").await;
    let (_, a) = mint(&state, &mac).await;
    let (_, b) = mint(&state, &mac).await;
    let path = "/v1/pairing-codes/status";
    let receipt = |m: &Value| json!({"pairingId":m["pairingId"]}).to_string();
    assert!(a["pairingId"].is_string());
    let code = a["code"].as_str().unwrap();
    assert_eq!(check(&state, Some(&old), code).await.1["sameAccount"], true);
    let (_, unrelated) = enroll_as(&admin, &state, &owner, "ios").await;
    assert_ne!(id, unrelated);
    assert_eq!(
        send(&state, "POST", path, Some(&mac), Some(&receipt(&a))).await,
        (StatusCode::OK, json!({"deviceName":null}))
    );
    let body =
        json!({"code":code,"deviceName":"Returning","platform":"ios","deviceId":id}).to_string();
    let (_, paired) = send(&state, "POST", "/v1/enroll", None, Some(&body)).await;
    assert_eq!(paired["deviceId"], json!(id));
    assert_eq!(
        send(&state, "POST", path, Some(&mac), Some(&receipt(&a)))
            .await
            .1["deviceName"],
        "Returning"
    );
    assert_eq!(
        send(&state, "POST", path, Some(&mac), Some(&receipt(&b)))
            .await
            .1["deviceName"],
        Value::Null
    );
    for t in [&other, paired["token"].as_str().unwrap()] {
        assert_eq!(
            send(&state, "POST", path, Some(t), Some(&receipt(&a)))
                .await
                .0,
            StatusCode::NOT_FOUND
        );
    }
    // The request has already authenticated when the revocation commits.
    devices::revoke_self(&state.db, owner.org_id, issuer)
        .await
        .unwrap();
    assert!(
        devices::create_pairing_code(&state.db, owner.org_id, owner.user_id, issuer)
            .await
            .is_err()
    );
    assert!(devices::code_owner(&state.db, b["code"].as_str().unwrap())
        .await
        .unwrap()
        .is_none());
}

#[sqlx::test(migrations = false)]
async fn lifecycle_removal_is_scoped_to_one_registration(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let owner = seed_blove(&admin).await;
    let other = orgs::seed(&admin, "other", "Other Org", "eve", "Eve", "e@example.test")
        .await
        .unwrap();
    let (foreign, _) = enroll_as(&admin, &state, &other, "macos").await;
    let (mac, _) = enroll_as(&admin, &state, &owner, "macos").await;
    let (phone, id) = enroll_as(&admin, &state, &owner, "ios").await;
    let (spare, _) = enroll_as(&admin, &state, &owner, "ios").await;
    let route = "/v1/devices/revoke";
    let list = send(&state, "GET", "/v1/devices", Some(&mac), None).await.1;
    let rows = list["devices"].as_array().unwrap();
    assert_eq!(rows.iter().filter(|r| r["isCurrent"] == true).count(), 1);
    let request = |list: &Value| {
        let row = list["devices"]
            .as_array()
            .unwrap()
            .iter()
            .find(|r| r["id"] == json!(id))
            .unwrap();
        json!({"deviceId":id,"revision":row["revision"]}).to_string()
    };
    let stale = request(&list);
    for token in [&phone, &foreign] {
        assert_eq!(
            send(&state, "POST", route, Some(token), Some(&stale))
                .await
                .0,
            StatusCode::NOT_FOUND
        );
    }
    let renew = |code: String| {
        json!({"code":code,"platform":"ios","deviceName":"iPhone","deviceId":id}).to_string()
    };
    let (_, new) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&renew(fresh_code(&admin, &owner).await)),
    )
    .await;
    assert_eq!(new["deviceId"], json!(id));
    assert_eq!(
        send(&state, "POST", route, Some(&mac), Some(&stale))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    let token = new["token"].as_str().unwrap();
    let auth = devices::authenticate(&state.db, token)
        .await
        .unwrap()
        .unwrap();
    b4hub_db::push::save_token(&state.db, &auth, &"f".repeat(64), "sandbox", "test.app")
        .await
        .unwrap();
    let fresh = request(&send(&state, "GET", "/v1/devices", Some(&mac), None).await.1);
    assert_ne!(stale, fresh);
    assert_eq!(
        send(&state, "POST", route, Some(&mac), Some(&fresh))
            .await
            .0,
        StatusCode::NO_CONTENT
    );
    assert_eq!(
        send(&state, "POST", route, Some(&mac), Some(&fresh))
            .await
            .0,
        StatusCode::NOT_FOUND
    );
    assert!(devices::authenticate(&state.db, token)
        .await
        .unwrap()
        .is_none());
    assert!(devices::authenticate(&state.db, &spare)
        .await
        .unwrap()
        .is_some());
    assert_eq!(
        sqlx::query_scalar::<_, i64>("SELECT count(*) FROM push_tokens WHERE device_id=$1")
            .bind(id)
            .fetch_one(&admin.pool)
            .await
            .unwrap(),
        0
    );
    let (_, again) = send(
        &state,
        "POST",
        "/v1/enroll",
        None,
        Some(&renew(fresh_code(&admin, &owner).await)),
    )
    .await;
    assert!(again["deviceId"].is_string());
    assert_ne!(again["deviceId"], json!(id));
}

/// Run both operations concurrently and contend for the registration. Whichever wins, no revoked
/// issuer may leave a live code and no competing removal may kill a replacement session.
#[sqlx::test(migrations = false)]
async fn lifecycle_mint_and_reuse_serialize_with_removal(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let owner = seed_blove(&admin).await;
    let (issuer, mac) = enroll_as(&admin, &state, &owner, "macos").await;
    let (caller, _) = enroll_as(&admin, &state, &owner, "macos").await;
    let (_, phone) = enroll_as(&admin, &state, &owner, "ios").await;
    let who = devices::authenticate(&state.db, &caller)
        .await
        .unwrap()
        .unwrap();
    let listed = devices::list(&state.db, owner.org_id, owner.user_id)
        .await
        .unwrap();
    let revision = listed.iter().find(|r| r.id == phone).unwrap().revision;
    let db = &state.db;
    let (minted, removed) = tokio::join!(
        devices::create_pairing_code(db, owner.org_id, owner.user_id, mac),
        devices::revoke_self(db, owner.org_id, mac)
    );
    removed.unwrap();
    match minted {
        Ok((code, _, _)) => assert!(devices::code_owner(db, &code).await.unwrap().is_none()),
        Err(b4hub_db::Error::InvalidCode) => {}
        Err(_) => panic!("unexpected mint failure"),
    }
    assert!(devices::authenticate(db, &issuer).await.unwrap().is_none());

    let code = fresh_code(&admin, &owner).await;
    let spec = b4hub_db::accounts::DeviceSpec {
        name: "Returned".into(),
        platform: devices::Platform::Ios,
    };
    let candidates = [phone];
    let (renewed, removed) = tokio::join!(
        devices::redeem_reusing(db, &code, &spec, &candidates, None),
        devices::revoke_other(db, who, devices::SessionKey::of(&caller), phone, revision)
    );
    let session = renewed.unwrap();
    assert_eq!(session.device_id != phone, removed.unwrap().is_some());
    assert!(devices::authenticate(db, &session.token)
        .await
        .unwrap()
        .is_some());
}
