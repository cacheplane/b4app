//! `POST /v1/changes` and the long-poll `GET /v1/changes` against a real PostgreSQL. Run with
//! `source <(../scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use axum::body::{to_bytes, Body};
use axum::http::{header, HeaderMap, Request, StatusCode};
use axum::Router;
use b4hub::routes::changes::{CeilingLog, MAX_WAIT_SECS};
use b4hub::serve::{self, AppState};
use b4hub_core::change::Change;
use b4hub_core::entitlements::{Allowance, HISTORY_SERVED_BYTES, STORAGE_RETAINED_BYTES};
use b4hub_db::settings::Maintenance;
use b4hub_db::{devices, entitlements, orgs, usage, window, Db};
use http_body_util::{BodyExt, Full};
use hyper::body::Bytes;
use hyper_util::client::legacy::connect::HttpConnector;
use hyper_util::client::legacy::Client;
use hyper_util::rt::TokioExecutor;
use serde_json::{json, Value};
use sqlx::PgPool;
use tokio::net::TcpListener;
use tower::ServiceExt;
use url::Url;
use uuid::Uuid;

const FIXTURE: &str = include_str!("../../../../Tests/Fixtures/sync/changes.json");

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

/// A migrated database, the app state (connected as `b4hub_app`), and the owner handle.
async fn migrated(pool: &PgPool) -> (Db, AppState) {
    b4hub_db::migrate::run(&admin_url(pool), &app_url(pool))
        .await
        .unwrap();
    let admin = Db::connect(&admin_url(pool)).await.unwrap();
    let app = Db::connect(&app_url(pool)).await.unwrap();
    (admin, common::state(app))
}

/// Seeds `username` in the org `cacheplane`, enrolls a Mac for them, and returns its token.
async fn token_for(admin: &Db, state: &AppState, username: &str) -> String {
    enrolled_as(admin, state, username, "macos").await.token
}

async fn enrolled_as(
    admin: &Db,
    state: &AppState,
    username: &str,
    platform: &str,
) -> devices::Enrolled {
    let seeded = orgs::seed(
        admin,
        "cacheplane",
        "Cacheplane",
        username,
        username,
        &format!("{username}@example.test"),
    )
    .await
    .unwrap();
    let code = devices::create_enrollment_code(
        admin,
        seeded.org_id,
        seeded.user_id,
        Duration::from_secs(600),
    )
    .await
    .unwrap();
    devices::redeem(&state.db, &code, "test device", platform)
        .await
        .unwrap()
}

/// The fixture after the coordinator's upload filter, applied by hand (see the Task 4 brief).
fn filtered_fixture() -> Vec<Change> {
    let mut changes: Vec<Change> = serde_json::from_str(FIXTURE).unwrap();
    for change in &mut changes {
        let Some(Value::Object(row)) = change.value.as_mut() else {
            continue;
        };
        if change.table == "connections" {
            for column in ["authReference", "localServerId", "target"] {
                row.insert(column.into(), Value::Null);
            }
        }
        if change.table == "displayItems" {
            let bytes = serde_json::to_vec(&row["payload"]).unwrap().len();
            if bytes > 1_048_576 {
                row.insert("payload".into(), json!({"truncated": true, "bytes": bytes}));
            }
        }
    }
    changes
}

fn push_body(changes: &[Change]) -> String {
    json!({ "changes": changes }).to_string()
}

/// One small change: a thread-less connection insert with a distinguishing id.
fn small_change(seq: i64, row_id: &str) -> Change {
    serde_json::from_value(json!({
        "deviceSeq": seq, "wall": 1_761_900_000_000_i64 + seq, "table": "connections",
        "rowId": row_id, "op": "insert", "column": null,
        "value": {"id": row_id, "kind": "codex", "label": row_id},
    }))
    .unwrap()
}

/// Sends one request through a fresh router over `state` and returns the status and JSON body.
async fn send(
    state: &AppState,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: Option<String>,
) -> (StatusCode, Value) {
    send_to(serve::router(state.clone()), method, path, token, body).await
}

async fn send_to(
    router: Router,
    method: &str,
    path: &str,
    token: Option<&str>,
    body: Option<String>,
) -> (StatusCode, Value) {
    let mut request = Request::builder().method(method).uri(path);
    if let Some(token) = token {
        request = request.header(header::AUTHORIZATION, format!("Bearer {token}"));
    }
    let request = match body {
        Some(body) => request
            .header(header::CONTENT_TYPE, "application/json")
            .body(Body::from(body)),
        None => request.body(Body::empty()),
    }
    .unwrap();
    let response = router.oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = to_bytes(response.into_body(), 16 * 1024 * 1024)
        .await
        .unwrap();
    let value = if bytes.is_empty() {
        Value::Null
    } else {
        serde_json::from_slice(&bytes).unwrap_or_else(|_| {
            panic!(
                "{method} {path} answered {status} with a body that is not JSON: {:?}",
                String::from_utf8_lossy(&bytes[..bytes.len().min(200)])
            )
        })
    };
    (status, value)
}

fn error_code(body: &Value) -> &str {
    body["error"]["details"]["code"]
        .as_str()
        .unwrap_or_default()
}

async fn count(state: &AppState, org: &str, table: &str) -> i64 {
    // The owner is subject to forced row-level security too, so set the tenant first.
    let mut tx = state.db.pool.begin().await.unwrap();
    sqlx::query(
        "SELECT set_config('b4hub.org_id', (SELECT id::text FROM orgs WHERE slug = $1), true)",
    )
    .bind(org)
    .execute(&mut *tx)
    .await
    .unwrap();
    let n = sqlx::query_scalar(&format!("SELECT count(*) FROM \"{table}\""))
        .fetch_one(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
    n
}

#[sqlx::test(migrations = false)]
async fn push_then_pull_over_http(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let token = token_for(&admin, &state, "blove").await;

    let (status, body) = send(
        &state,
        "POST",
        "/v1/changes",
        Some(&token),
        Some(push_body(&filtered_fixture())),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body, json!({"acceptedThrough": 17}));

    // Retrying the same batch is the same answer.
    let (status, body) = send(
        &state,
        "POST",
        "/v1/changes",
        Some(&token),
        Some(push_body(&filtered_fixture())),
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(body, json!({"acceptedThrough": 17}));

    let (status, page) = send(
        &state,
        "GET",
        "/v1/changes?after=0&limit=5",
        Some(&token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{page}");
    assert_eq!(page["more"], true);
    assert_eq!(page["next"], 5);
    let changes = page["changes"].as_array().unwrap();
    assert_eq!(changes.len(), 5);
    assert_eq!(changes[0]["hubSeq"], 1);
    assert_eq!(changes[0]["deviceSeq"], 1);
    assert_eq!(changes[0]["table"], "connections");
    assert_eq!(changes[0]["rowId"], "conn-1");
    assert_eq!(changes[0]["op"], "insert");
    assert!(changes[0]["deviceId"].as_str().is_some());
    assert_eq!(changes[0]["value"]["label"], "Codex");

    let (_, rest) = send(
        &state,
        "GET",
        "/v1/changes?after=5&limit=1000",
        Some(&token),
        None,
    )
    .await;
    assert_eq!(rest["changes"].as_array().unwrap().len(), 12);
    assert_eq!(
        (rest["more"].clone(), rest["next"].clone()),
        (json!(false), json!(17))
    );

    // The defaults (no query) are after=0, limit 1000, no waiting.
    let (_, all) = send(&state, "GET", "/v1/changes", Some(&token), None).await;
    assert_eq!(all["changes"].as_array().unwrap().len(), 17);

    // `limit=0` is clamped to one change, not an error.
    let (status, one) = send(&state, "GET", "/v1/changes?limit=0", Some(&token), None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(one["changes"].as_array().unwrap().len(), 1);
}

#[sqlx::test(migrations = false)]
async fn pull_pages_and_long_polls(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let token = token_for(&admin, &state, "blove").await;
    let other = token_for(&admin, &state, "alice").await;
    let (status, _) = send(
        &state,
        "POST",
        "/v1/changes",
        Some(&token),
        Some(push_body(&filtered_fixture())),
    )
    .await;
    assert_eq!(status, StatusCode::OK);

    // A long-poll at the end of the feed wakes when a push lands 200 ms in.
    let started = Instant::now();
    let poll = send(
        &state,
        "GET",
        "/v1/changes?after=17&wait=5",
        Some(&token),
        None,
    );
    let push = async {
        tokio::time::sleep(Duration::from_millis(200)).await;
        send(
            &state,
            "POST",
            "/v1/changes",
            Some(&token),
            Some(push_body(&[small_change(18, "conn-2")])),
        )
        .await
    };
    let ((status, page), (push_status, _)) = tokio::join!(poll, push);
    let elapsed = started.elapsed();
    assert_eq!(push_status, StatusCode::OK);
    assert_eq!(status, StatusCode::OK, "{page}");
    assert!(
        elapsed >= Duration::from_millis(150) && elapsed < Duration::from_secs(1),
        "woke after {elapsed:?}"
    );
    let changes = page["changes"].as_array().unwrap();
    assert_eq!(changes.len(), 1, "{page}");
    assert_eq!(changes[0]["rowId"], "conn-2");
    assert_eq!(page["next"], changes[0]["hubSeq"]);

    // Another user in the same org pulls nothing, however long they wait for it to arrive.
    let (status, theirs) = send(&state, "GET", "/v1/changes?after=0", Some(&other), None).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(theirs["changes"], json!([]));
    // Their cursor still advances to the org's newest change (18), which is none of theirs.
    assert_eq!(
        (theirs["next"].clone(), theirs["more"].clone()),
        (json!(18), json!(false))
    );
}

#[sqlx::test(migrations = false)]
async fn an_empty_long_poll_times_out_with_an_empty_page(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let token = token_for(&admin, &state, "blove").await;

    let started = Instant::now();
    let (status, page) = send(
        &state,
        "GET",
        "/v1/changes?after=0&wait=1",
        Some(&token),
        None,
    )
    .await;
    let elapsed = started.elapsed();
    assert_eq!(status, StatusCode::OK);
    assert_eq!(page, json!({"changes": [], "next": 0, "more": false}));
    assert!(
        elapsed >= Duration::from_millis(900) && elapsed < Duration::from_secs(3),
        "{elapsed:?}"
    );
}

#[sqlx::test(migrations = false)]
async fn a_filtered_page_with_more_does_not_long_poll(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    // No transcript fits, so every item is withheld.
    entitlements::set_default(&admin, HISTORY_SERVED_BYTES, Some(Allowance::Limit(0)))
        .await
        .unwrap();
    let token = token_for(&admin, &state, "blove").await;
    let mut batch = vec![small_change(1, "conn-1")];
    for (table, row) in [
        ("threads", json!({"id": "t", "connectionId": "conn-1"})),
        ("displayItems", json!({"id": "i1", "threadId": "t"})),
        ("displayItems", json!({"id": "i2", "threadId": "t"})),
    ] {
        let seq = batch.len() as i64 + 1;
        batch.push(Change {
            table: table.into(),
            row_id: row["id"].as_str().unwrap().into(),
            value: Some(row),
            ..small_change(seq, "")
        });
    }
    let (status, body) = send(
        &state,
        "POST",
        "/v1/changes",
        Some(&token),
        Some(push_body(&batch)),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");

    let started = Instant::now();
    let poll = async |query: String| {
        let path = format!("/v1/changes?wait=20&{query}");
        let (status, page) = send(&state, "GET", &path, Some(&token), None).await;
        assert_eq!(status, StatusCode::OK, "{page}");
        assert_eq!(page["changes"], json!([]), "{page}");
        page
    };
    // Both pages hold one withheld item: the first has more behind it, the second the state.
    let first = poll("after=2&limit=1".into()).await;
    assert_eq!((&first["next"], &first["more"]), (&json!(3), &json!(true)));
    assert_eq!(first.get("window"), None);
    let second = poll("after=3&limit=1".into()).await;
    assert_eq!(second["more"], json!(false));
    assert_eq!(
        second["window"],
        json!([{"threadId": "t", "served": false, "hasTranscript": true}])
    );
    assert!(
        started.elapsed() < Duration::from_secs(5),
        "{:?}",
        started.elapsed()
    );
}

#[sqlx::test(migrations = false)]
async fn shutdown_releases_open_long_polls(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let token = token_for(&admin, &state, "blove").await;

    let started = Instant::now();
    let poll = send(
        &state,
        "GET",
        "/v1/changes?after=0&wait=25",
        Some(&token),
        None,
    );
    let stop = async {
        tokio::time::sleep(Duration::from_millis(200)).await;
        state.shutdown.trigger();
    };
    let ((status, page), ()) = tokio::join!(poll, stop);
    assert_eq!(status, StatusCode::OK);
    assert_eq!(page["changes"], json!([]));
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "{:?}",
        started.elapsed()
    );

    // A poll that starts after shutdown began does not wait at all.
    let started = Instant::now();
    let (status, _) = send(
        &state,
        "GET",
        "/v1/changes?after=0&wait=25",
        Some(&token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::OK);
    assert!(started.elapsed() < Duration::from_secs(2));
}

#[sqlx::test(migrations = false)]
async fn oversize_value_is_rejected_per_change(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let token = token_for(&admin, &state, "blove").await;

    // The raw fixture carries a 2 MiB payload (deviceSeq 7). The push is a 200: that one change
    // is rejected, is not recorded, and the rest of the batch lands.
    let raw: Vec<Change> = serde_json::from_str(FIXTURE).unwrap();
    let (status, body) = send(
        &state,
        "POST",
        "/v1/changes",
        Some(&token),
        Some(push_body(&raw)),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        body,
        json!({"acceptedThrough": 17, "rejected": [{"deviceSeq": 7, "code": "payload_too_large"}]})
    );
    assert_eq!(count(&state, "cacheplane", "changes").await, 16);
    assert_eq!(count(&state, "cacheplane", "displayItems").await, 3);

    // A value exactly at the limit is accepted; one byte over is rejected. (`"x"` quotes count.)
    let limit = b4hub_core::change::MAX_PAYLOAD_BYTES;
    let sized = |bytes: usize| -> Change {
        let mut change = small_change(100, "conn-big");
        change.value = Some(Value::String("y".repeat(bytes - 2)));
        change
    };
    let (status, body) = send(
        &state,
        "POST",
        "/v1/changes",
        Some(&token),
        Some(push_body(&[sized(limit + 1)])),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        body,
        json!({"acceptedThrough": 100, "rejected": [{"deviceSeq": 100, "code": "payload_too_large"}]})
    );
    let (status, body) = send(
        &state,
        "POST",
        "/v1/changes",
        Some(&token),
        Some(push_body(&[sized(limit)])),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        body,
        json!({"acceptedThrough": 100}),
        "no rejected key when none"
    );
    assert_eq!(count(&state, "cacheplane", "changes").await, 17);

    // The body limit is still 413: a body over 32 MiB is refused before it is read.
    let body = format!(
        r#"{{"changes": [{{"deviceSeq": 1, "wall": 0, "table": "connections", "rowId": "c", "op": "insert", "value": "{}"}}]}}"#,
        "z".repeat(33 * 1024 * 1024)
    );
    let (status, body) = send(&state, "POST", "/v1/changes", Some(&token), Some(body)).await;
    assert_eq!(status, StatusCode::PAYLOAD_TOO_LARGE, "{body}");
    assert_eq!(error_code(&body), "payload_too_large");
}

#[sqlx::test(migrations = false)]
async fn a_malformed_clock_is_rejected_per_change(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let token = token_for(&admin, &state, "blove").await;
    let mut bad = small_change(2, "conn-bad");
    bad.hlc = Some("not-a-clock".into());
    let (status, body) = send(
        &state,
        "POST",
        "/v1/changes",
        Some(&token),
        Some(push_body(&[
            small_change(1, "conn-1"),
            bad,
            small_change(3, "conn-3"),
        ])),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(
        body,
        json!({"acceptedThrough": 3, "rejected": [{"deviceSeq": 2, "code": "invalid_clock"}]})
    );
    // The other two landed; the bad one was neither logged nor applied.
    assert_eq!(count(&state, "cacheplane", "changes").await, 2);
    assert_eq!(count(&state, "cacheplane", "connections").await, 2);
}

#[sqlx::test(migrations = false)]
async fn bad_requests_are_refused_in_the_envelope(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let token = token_for(&admin, &state, "blove").await;
    let post = |body: Value| {
        let state = state.clone();
        let token = token.clone();
        async move {
            send(
                &state,
                "POST",
                "/v1/changes",
                Some(&token),
                Some(body.to_string()),
            )
            .await
        }
    };
    let good = json!({
        "deviceSeq": 1, "wall": 2, "table": "connections", "rowId": "c", "op": "insert",
        "value": {"id": "c"},
    });

    for body in [
        json!({"changes": [], "extra": 1}),
        json!({"changes": [{"deviceId": "x", "deviceSeq": 1, "wall": 2, "table": "connections", "rowId": "c", "op": "delete"}]}),
        json!({"changes": [{"deviceSeq": 1, "wall": 2, "table": "connections", "rowId": "c", "op": "upsert"}]}),
        json!({"changes": [{"wall": 2, "table": "connections", "rowId": "c", "op": "delete"}]}),
        json!({"nope": []}),
    ] {
        let (status, response) = post(body.clone()).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{body} -> {response}");
        assert_eq!(error_code(&response), "invalid_request");
    }
    let too_many = vec![good.clone(); b4hub_core::change::MAX_PUSH_CHANGES + 1];
    let (status, response) = post(json!({ "changes": too_many })).await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{response}");
    assert_eq!(error_code(&response), "invalid_request");
    assert_eq!(count(&state, "cacheplane", "changes").await, 0);

    // An empty batch is fine and reports nothing accepted yet.
    let (status, response) = post(json!({"changes": []})).await;
    assert_eq!(status, StatusCode::OK);
    assert_eq!(response, json!({"acceptedThrough": 0}));

    for query in ["after=abc", "limit=x", "wait=-1", "after=1.5"] {
        let (status, response) = send(
            &state,
            "GET",
            &format!("/v1/changes?{query}"),
            Some(&token),
            None,
        )
        .await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{query} -> {response}");
        assert_eq!(error_code(&response), "invalid_request");
    }

    // A cursor below the horizon (0 in M8a) must resync.
    let (status, response) = send(&state, "GET", "/v1/changes?after=-1", Some(&token), None).await;
    assert_eq!(status, StatusCode::GONE, "{response}");
    assert_eq!(error_code(&response), "resync_required");
    assert_eq!(response["error"]["kind"], "request_error");

    // The method router answers other methods in the envelope too.
    let (status, response) = send(&state, "DELETE", "/v1/changes", Some(&token), None).await;
    assert_eq!(status, StatusCode::METHOD_NOT_ALLOWED);
    assert_eq!(error_code(&response), "method_not_allowed");
}

#[sqlx::test(migrations = false)]
async fn a_token_is_required_before_the_body_is_read(pool: PgPool) {
    let (_admin, state) = migrated(&pool).await;
    let big = push_body(&filtered_fixture());
    for token in [None, Some("not-a-token")] {
        let (status, body) = send(&state, "POST", "/v1/changes", token, Some(big.clone())).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
        assert_eq!(error_code(&body), "unauthorized");
        // Not even a malformed body gets as far as being parsed without a token.
        let (status, _) = send(&state, "POST", "/v1/changes", token, Some("{".into())).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED);
        let (status, _) = send(&state, "GET", "/v1/changes?wait=5", token, None).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED);
    }
}

type HttpClient = Client<HttpConnector, Full<Bytes>>;

async fn http(
    client: &HttpClient,
    method: &str,
    url: &str,
    token: &str,
    body: Option<String>,
) -> (StatusCode, Value) {
    let request = hyper::Request::builder()
        .method(method)
        .uri(url)
        .header(header::AUTHORIZATION, format!("Bearer {token}"))
        .header(header::CONTENT_TYPE, "application/json")
        .body(Full::new(Bytes::from(body.unwrap_or_default())))
        .unwrap();
    let response = client.request(request).await.unwrap();
    let status = response.status();
    let bytes = response.into_body().collect().await.unwrap().to_bytes();
    (
        status,
        serde_json::from_slice(&bytes).unwrap_or(Value::Null),
    )
}

/// The lost-wakeup race over a real socket: a push that lands between a pull's emptiness check
/// and its wait must still wake it. The pull and the push start together, the push delayed by
/// 0 to 1.95 ms in 50 microsecond steps (three sweeps, to cross the pull's query window), and
/// every round must come back before the pull's wait runs out. A pull that slept through the
/// push still returns the change (it queries again after the wait), so its time is the only
/// sign: it takes the whole wait, measured from after its first query, while a woken pull ends
/// as soon as the push commits. The wait is the longest a pull may ask for, so a loaded runner's
/// slow round is not mistaken for a missed wake-up. The window is a few hundred microseconds
/// wide, so this catches taking the wake-up future after the query only some of the time; the
/// deterministic check of the ordering is the `long_poll` unit test in `routes/changes.rs`.
#[sqlx::test(migrations = false)]
async fn pull_over_real_tcp_does_not_miss_a_push_in_the_gap(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let token = token_for(&admin, &state, "blove").await;
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let base = format!("http://{}", listener.local_addr().unwrap());
    let server = tokio::spawn(async move {
        axum::serve(listener, serve::router(state)).await.unwrap();
    });
    let client: HttpClient = Client::builder(TokioExecutor::new()).build_http();

    let mut cursor = 0_i64;
    // One round with the push 50 ms after the pull started, then 120 with the push at 0 to
    // 1.95 ms.
    let delays: Vec<Duration> = std::iter::once(Duration::from_millis(50))
        .chain((0..120).map(|round| Duration::from_micros((round % 40) * 50)))
        .collect();
    for (round, delay) in delays.into_iter().enumerate() {
        let seq = round as i64 + 1;
        let row_id = format!("conn-{round}");
        let started = Instant::now();
        let pull_url = format!("{base}/v1/changes?after={cursor}&wait={MAX_WAIT_SECS}");
        let pull = http(&client, "GET", &pull_url, &token, None);
        let push = async {
            tokio::time::sleep(delay).await;
            http(
                &client,
                "POST",
                &format!("{base}/v1/changes"),
                &token,
                Some(push_body(&[small_change(seq, &row_id)])),
            )
            .await
        };
        let ((pull_status, page), (push_status, _)) = tokio::join!(pull, push);
        let elapsed = started.elapsed();
        assert_eq!(push_status, StatusCode::OK, "round {round}");
        assert_eq!(pull_status, StatusCode::OK, "round {round}: {page}");
        assert!(
            elapsed < Duration::from_secs(MAX_WAIT_SECS),
            "round {round} took {elapsed:?}, the whole wait, so the push did not wake it: {page}"
        );
        let changes = page["changes"].as_array().unwrap();
        assert_eq!(changes.len(), 1, "round {round}: {page}");
        assert_eq!(changes[0]["rowId"], row_id, "round {round}");
        cursor = page["next"].as_i64().unwrap();
    }
    server.abort();
}

// ---- Pruning, the snapshot, and the devices list (M8b task 6) ----

/// Marks every change of `org` as received two days ago, as the owner under the org's tenant.
async fn backdate(state: &AppState, org: &str) {
    let mut tx = state.db.pool.begin().await.unwrap();
    sqlx::query(
        "SELECT set_config('b4hub.org_id', (SELECT id::text FROM orgs WHERE slug = $1), true)",
    )
    .bind(org)
    .execute(&mut *tx)
    .await
    .unwrap();
    sqlx::query("UPDATE changes SET received_at = now() - interval '2 days'")
        .execute(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
}

async fn push_fixture(state: &AppState, token: &str) {
    let (status, body) = send(
        state,
        "POST",
        "/v1/changes",
        Some(token),
        Some(push_body(&filtered_fixture())),
    )
    .await;
    assert_eq!(status, StatusCode::OK, "{body}");
}

#[sqlx::test(migrations = false)]
async fn devices_and_snapshot_need_a_token(pool: PgPool) {
    let (_admin, state) = migrated(&pool).await;
    for path in ["/v1/devices", "/v1/snapshot"] {
        for token in [None, Some("not-a-token")] {
            let (status, body) = send(&state, "GET", path, token, None).await;
            assert_eq!(status, StatusCode::UNAUTHORIZED, "{path}: {body}");
            assert_eq!(error_code(&body), "unauthorized");
        }
    }
}

#[sqlx::test(migrations = false)]
async fn devices_lists_this_users_devices_over_http(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let mac = token_for(&admin, &state, "blove").await;
    let other = token_for(&admin, &state, "alice").await;

    let (status, body) = send(&state, "GET", "/v1/devices", Some(&mac), None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    let devices = body["devices"].as_array().unwrap();
    assert_eq!(devices.len(), 1);
    let device = &devices[0];
    assert_eq!(device["name"], "test device");
    assert_eq!(device["platform"], "macos");
    assert!(device["id"].as_str().is_some_and(|id| id.len() == 36));
    assert!(device["revokedAt"].is_null());
    assert!(device.get("lastSeenAt").is_some());
    let mut keys: Vec<&str> = device
        .as_object()
        .unwrap()
        .keys()
        .map(String::as_str)
        .collect();
    keys.sort_unstable();
    assert_eq!(
        keys,
        [
            "id",
            "isCurrent",
            "lastSeenAt",
            "name",
            "platform",
            "revision",
            "revokedAt"
        ]
    );
    assert_eq!(device["isCurrent"], true);
    assert!(device["revision"].as_str().is_some_and(|v| v.len() == 36));
    let body = json!({"deviceId":device["id"],"revision":device["revision"]}).to_string();
    assert_eq!(
        send(
            &state,
            "POST",
            "/v1/devices/revoke",
            Some(&other),
            Some(body)
        )
        .await
        .0,
        StatusCode::NOT_FOUND
    );

    // Another user's device list is their own; a revoked device stays listed with revokedAt.
    let (_, theirs) = send(&state, "GET", "/v1/devices", Some(&other), None).await;
    assert_eq!(theirs["devices"].as_array().unwrap().len(), 1);
    assert_ne!(theirs["devices"][0]["id"], device["id"]);
    let (status, _) = send(&state, "DELETE", "/v1/devices/self", Some(&other), None).await;
    assert_eq!(status, StatusCode::NO_CONTENT);

    let (status, body) = send(&state, "POST", "/v1/devices", Some(&mac), None).await;
    assert_eq!(status, StatusCode::METHOD_NOT_ALLOWED, "{body}");
}

#[sqlx::test(migrations = false)]
async fn a_pruned_cursor_resyncs_through_the_snapshot_over_http(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let token = token_for(&admin, &state, "blove").await;
    let other = token_for(&admin, &state, "alice").await;
    push_fixture(&state, &token).await;
    backdate(&state, "cacheplane").await;

    let org = b4hub_db::orgs::resolve_org(&admin, Some("cacheplane"))
        .await
        .unwrap();
    let b4hub_db::orgs::OrgChoice::Found(org_id) = org else {
        panic!("{org:?}")
    };
    let horizon = b4hub_db::prune::prune(&state.db, org_id, Duration::from_secs(86_400))
        .await
        .unwrap();
    assert_eq!(horizon, 17);

    let (status, body) = send(&state, "GET", "/v1/changes?after=3", Some(&token), None).await;
    assert_eq!(status, StatusCode::GONE, "{body}");
    assert_eq!(error_code(&body), "resync_required");
    // The long-poll path answers the same way.
    let (status, _) = send(
        &state,
        "GET",
        "/v1/changes?after=0&wait=1",
        Some(&token),
        None,
    )
    .await;
    assert_eq!(status, StatusCode::GONE);

    let (status, snapshot) = send(&state, "GET", "/v1/snapshot", Some(&token), None).await;
    assert_eq!(status, StatusCode::OK, "{snapshot}");
    assert_eq!(snapshot["next"], 17);
    let changes = snapshot["changes"].as_array().unwrap();
    assert!(!changes.is_empty());
    assert!(changes
        .iter()
        .all(|c| c["hubSeq"] == 0 && c["op"] == "insert"));
    assert_eq!(changes[0]["table"], "connections");
    assert!(changes[0]["hlc"]
        .as_str()
        .unwrap()
        .starts_with("000000000000-0000-"));
    let clock = &snapshot["clocks"][0];
    for key in ["table", "rowId", "column", "hlc"] {
        assert!(clock.get(key).is_some(), "{key}");
    }
    let (_, theirs) = send(&state, "GET", "/v1/snapshot", Some(&other), None).await;
    assert_eq!(theirs["changes"], json!([]));
    assert_eq!(theirs["clocks"], json!([]));
    assert_eq!(theirs["next"], 17);

    let (status, body) = send(&state, "GET", "/v1/changes?after=17", Some(&token), None).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body["changes"], json!([]));
    assert_eq!(body["next"], 17);
}

#[sqlx::test(migrations = false)]
async fn the_prune_loop_prunes_and_stops_promptly_on_shutdown(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let token = token_for(&admin, &state, "blove").await;
    push_fixture(&state, &token).await;
    backdate(&state, "cacheplane").await;

    let task = tokio::spawn(serve::prune_loop(
        state.db.clone(),
        Duration::from_secs(86_400),
        Duration::from_secs(20),
        Duration::from_secs(3600),
        Duration::ZERO,
        state.shutdown.clone(),
    ));
    // The first pass runs at once: the cursor behind the horizon starts to resync.
    let started = Instant::now();
    loop {
        let (status, _) = send(&state, "GET", "/v1/changes?after=0", Some(&token), None).await;
        if status == StatusCode::GONE {
            break;
        }
        assert!(started.elapsed() < Duration::from_secs(10), "never pruned");
        tokio::time::sleep(Duration::from_millis(50)).await;
    }
    assert_eq!(count(&state, "cacheplane", "changes").await, 0);

    // Shutdown ends the hour-long wait immediately.
    let stopping = Instant::now();
    state.shutdown.trigger();
    tokio::time::timeout(Duration::from_secs(2), task)
        .await
        .expect("the prune loop stops on shutdown")
        .unwrap();
    assert!(stopping.elapsed() < Duration::from_secs(2));
}

#[sqlx::test(migrations = false)]
async fn the_prune_command_prunes_one_org_or_all(pool: PgPool) {
    use clap::Parser;

    let (admin, state) = migrated(&pool).await;
    let token = token_for(&admin, &state, "blove").await;
    push_fixture(&state, &token).await;
    backdate(&state, "cacheplane").await;
    let settings = b4hub::cli::Settings::from_pairs([("DATABASE_ADMIN_URL", admin_url(&pool))]);
    let run = |args: &[&str]| {
        let cli = b4hub::cli::Cli::try_parse_from(
            ["b4hub", "prune"].into_iter().chain(args.iter().copied()),
        )
        .unwrap();
        let settings = settings.clone();
        async move { b4hub::cli::run(cli, &settings).await }
    };

    // An unknown org is a configuration error (exit 2) before anything is pruned.
    let error = run(&["--older-than-days", "1", "--org", "nope"])
        .await
        .unwrap_err();
    assert_eq!(error.exit_code(), 2, "{error}");
    assert_eq!(count(&state, "cacheplane", "changes").await, 17);

    // Not older than the retention: nothing happens.
    run(&["--older-than-days", "3"]).await.unwrap();
    assert_eq!(count(&state, "cacheplane", "changes").await, 17);

    run(&["--older-than-days", "1", "--org", "cacheplane"])
        .await
        .unwrap();
    assert_eq!(count(&state, "cacheplane", "changes").await, 0);
    let (status, _) = send(&state, "GET", "/v1/changes?after=1", Some(&token), None).await;
    assert_eq!(status, StatusCode::GONE);

    // Days must be a positive whole number: clap refuses 0 and text.
    for bad in ["0", "x", "-1"] {
        assert!(
            b4hub::cli::Cli::try_parse_from(["b4hub", "prune", "--older-than-days", bad]).is_err()
        );
    }
}

// ---- The retention ceiling and the recount ----

/// Every warning and error this test binary logs. One process-wide subscriber, since a scoped one
/// misses events from other threads; a test reads only the lines that name its own ids.
#[derive(Clone, Default)]
struct Captured(Arc<Mutex<Vec<u8>>>);

impl std::io::Write for Captured {
    fn write(&mut self, bytes: &[u8]) -> std::io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(bytes);
        Ok(bytes.len())
    }

    fn flush(&mut self) -> std::io::Result<()> {
        Ok(())
    }
}

impl Captured {
    fn install() -> &'static Captured {
        static CAPTURED: OnceLock<Captured> = OnceLock::new();
        CAPTURED.get_or_init(|| {
            let captured = Captured::default();
            let writer = captured.clone();
            let subscriber = tracing_subscriber::fmt()
                .json()
                .flatten_event(true)
                .with_max_level(tracing::Level::WARN)
                .with_writer(move || writer.clone())
                .finish();
            tracing::subscriber::set_global_default(subscriber)
                .expect("nothing else in this binary sets a subscriber");
            captured
        })
    }

    /// The lines whose `field` is `value`.
    fn lines(&self, field: &str, value: &str) -> Vec<Value> {
        String::from_utf8(self.0.lock().unwrap().clone())
            .unwrap()
            .lines()
            .map(|line| serde_json::from_str::<Value>(line).unwrap())
            .filter(|line| line[field] == value)
            .collect()
    }
}

/// A Mac whose account has synced the fixture, and a hub default that puts it at its ceiling.
async fn mac_at_the_ceiling(admin: &Db, state: &AppState) -> (devices::Enrolled, i64) {
    let mac = enrolled_as(admin, state, "blove", "macos").await;
    push_fixture(state, &mac.token).await;
    let stored = stored_bytes(state, &mac).await;
    assert!(stored > 0);
    set_ceiling(admin, stored).await;
    (mac, stored)
}

async fn set_ceiling(admin: &Db, bytes: i64) {
    let limit = Allowance::Limit(u64::try_from(bytes).unwrap());
    entitlements::set_default(admin, STORAGE_RETAINED_BYTES, Some(limit))
        .await
        .unwrap();
}

async fn stored_bytes(state: &AppState, device: &devices::Enrolled) -> i64 {
    usage::usage(&state.db, device.org_id, device.user_id)
        .await
        .unwrap()
        .stored_bytes
}

/// Posts `body` to `/v1/changes` as it is, with `extra` headers, and keeps the answer's headers.
async fn post_changes(
    state: &AppState,
    token: &str,
    extra: &[(&str, &str)],
    body: &str,
) -> (StatusCode, HeaderMap, Value) {
    let mut request = Request::post("/v1/changes")
        .header(header::AUTHORIZATION, format!("Bearer {token}"))
        .header(header::CONTENT_TYPE, "application/json");
    for (name, value) in extra {
        request = request.header(*name, *value);
    }
    let response = serve::router(state.clone())
        .oneshot(request.body(Body::from(body.to_string())).unwrap())
        .await
        .unwrap();
    let (status, headers) = (response.status(), response.headers().clone());
    let bytes = to_bytes(response.into_body(), 1024 * 1024).await.unwrap();
    (status, headers, serde_json::from_slice(&bytes).unwrap())
}

#[sqlx::test(migrations = false)]
async fn at_ceiling_push_is_refused_before_the_body_is_read(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let (mac, stored) = mac_at_the_ceiling(&admin, &state).await;

    set_ceiling(&admin, stored + 1).await;
    let (status, _, body) = post_changes(&state, &mac.token, &[], "not json").await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    assert_eq!(error_code(&body), "invalid_request");

    set_ceiling(&admin, stored).await;
    let (status, _, body) = post_changes(&state, &mac.token, &[], "not json").await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(error_code(&body), "storage_ceiling");
}

#[sqlx::test(migrations = false)]
async fn ceiling_refusal_carries_the_hint_and_numbers(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let (mac, stored) = mac_at_the_ceiling(&admin, &state).await;
    set_ceiling(&admin, stored - 1).await;

    let push = push_body(&[small_change(18, "conn-new")]);
    let (status, headers, body) = post_changes(&state, &mac.token, &[], &push).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(headers[header::RETRY_AFTER], "3600");
    assert_eq!(body["error"]["kind"], "request_error");
    assert_eq!(
        body["error"]["details"],
        json!({
            "code": "storage_ceiling",
            "storedBytes": stored,
            "ceilingBytes": stored - 1,
            "retryAfterMs": 3_600_000,
        })
    );
    assert_eq!(stored_bytes(&state, &mac).await, stored);
}

#[sqlx::test(migrations = false)]
async fn earlier_refusals_win_over_the_ceiling(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let (mac, _) = mac_at_the_ceiling(&admin, &state).await;

    let (status, _, body) = post_changes(&state, "not-a-token", &[], "not json").await;
    assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
    let protocol = [("B4-Protocol", "x")];
    let (status, _, body) = post_changes(&state, &mac.token, &protocol, "not json").await;
    assert_eq!(status, StatusCode::BAD_REQUEST, "{body}");
    state.maintenance.set(Some(Maintenance::read_only(None)));
    let (status, _, body) = post_changes(&state, &mac.token, &[], "not json").await;
    assert_eq!(status, StatusCode::SERVICE_UNAVAILABLE, "{body}");
    assert_eq!(error_code(&body), "maintenance");
}

#[sqlx::test(migrations = false)]
async fn phone_and_pull_and_snapshot_are_unaffected_at_the_ceiling(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let (mac, _) = mac_at_the_ceiling(&admin, &state).await;
    let phone = enrolled_as(&admin, &state, "blove", "ios").await;
    assert_eq!(phone.user_id, mac.user_id);

    // A title, which both may write, later than the fixture's own edit of it.
    let wall = 1_999_999_999_999_i64;
    let push = json!({"changes": [{
        "deviceSeq": 1, "wall": wall, "hlc": format!("{wall:012x}-0000-phone"),
        "table": "threads", "rowId": "thread-1", "op": "update", "column": "title",
        "value": "From the phone",
    }]})
    .to_string();
    let (status, _, body) = post_changes(&state, &mac.token, &[], &push).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    let (status, _, body) = post_changes(&state, &phone.token, &[], &push).await;
    assert_eq!(status, StatusCode::OK, "{body}");
    assert_eq!(body, json!({"acceptedThrough": 1}));

    for token in [&mac.token, &phone.token] {
        let (status, page) = send(&state, "GET", "/v1/changes", Some(token), None).await;
        assert_eq!(status, StatusCode::OK, "{page}");
        assert_eq!(page["changes"].as_array().unwrap().len(), 18);
        let (status, snapshot) = send(&state, "GET", "/v1/snapshot", Some(token), None).await;
        assert_eq!(status, StatusCode::OK, "{snapshot}");
        assert!(snapshot["changes"]
            .as_array()
            .unwrap()
            .iter()
            .any(|change| change["value"]["title"] == "From the phone"));
    }
}

#[test]
fn ceiling_refusals_log_once_an_hour() {
    let log = CeilingLog::default();
    let (user, t0) = (Uuid::from_u128(1), Instant::now());
    assert!(log.should_log(user, t0));
    assert!(!log.should_log(user, t0 + Duration::from_secs(3599)));
    assert!(log.should_log(user, t0 + Duration::from_secs(3600)));
    assert!(log.should_log(Uuid::from_u128(2), t0)); // another user is independent
}

#[sqlx::test(migrations = false)]
async fn repeated_refusals_log_one_line_of_ids_and_numbers(pool: PgPool) {
    let logs = Captured::install();
    let (admin, state) = migrated(&pool).await;
    let (mac, stored) = mac_at_the_ceiling(&admin, &state).await;
    let user = mac.user_id.to_string();
    assert_eq!(logs.lines("user", &user), Vec::<Value>::new());

    for _ in 0..3 {
        let (status, _, _) = post_changes(&state, &mac.token, &[], "secret-body").await;
        assert_eq!(status, StatusCode::FORBIDDEN);
    }
    let lines = logs.lines("user", &user);
    assert_eq!(lines.len(), 1, "{lines:?}");
    let mut line = lines[0].as_object().unwrap().clone();
    for added in ["timestamp", "target", "message", "span", "spans"] {
        line.remove(added);
    }
    assert_eq!(
        Value::Object(line),
        json!({
            "level": "WARN",
            "org": mac.org_id.to_string(),
            "user": user,
            "device": mac.device_id.to_string(),
            "stored_bytes": stored,
            "ceiling": stored,
        })
    );
}

/// The ceiling is reached while a push waits for the org's lock: the early check has let it
/// through, the locked one refuses it, and that refusal shares the early check's log limit.
#[sqlx::test(migrations = false)]
async fn a_refusal_under_the_lock_is_logged_through_the_same_limit(pool: PgPool) {
    let logs = Captured::install();
    let (admin, state) = migrated(&pool).await;
    let (mac, stored) = mac_at_the_ceiling(&admin, &state).await;
    set_ceiling(&admin, stored + 1).await;

    let mut holder = state.db.pool.begin().await.unwrap();
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended('b4hub.changes:' || $1, 0))")
        .bind(mac.org_id.to_string())
        .execute(&mut *holder)
        .await
        .unwrap();
    let pushing = tokio::spawn({
        let (state, token) = (state.clone(), mac.token.clone());
        let push = push_body(&[small_change(18, "conn-late")]);
        async move { post_changes(&state, &token, &[], &push).await }
    });
    let started = Instant::now();
    loop {
        let waiting: bool = sqlx::query_scalar(
            "SELECT EXISTS (SELECT 1 FROM pg_locks WHERE locktype = 'advisory' AND NOT granted \
             AND database = (SELECT oid FROM pg_database WHERE datname = current_database()))",
        )
        .fetch_one(&pool)
        .await
        .unwrap();
        if waiting {
            break;
        }
        assert!(!pushing.is_finished(), "the push ran without the org lock");
        assert!(started.elapsed() < Duration::from_secs(10), "never waited");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    set_ceiling(&admin, stored).await;
    holder.commit().await.unwrap();

    let (status, headers, body) = pushing.await.unwrap();
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(error_code(&body), "storage_ceiling");
    assert_eq!(headers[header::RETRY_AFTER], "3600");
    let user = mac.user_id.to_string();
    let lines = logs.lines("user", &user);
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert_eq!(lines[0]["ceiling"], stored);

    // The next one is refused early, within the hour: no second line.
    let (status, _, _) = post_changes(&state, &mac.token, &[], "not json").await;
    assert_eq!(status, StatusCode::FORBIDDEN);
    assert_eq!(logs.lines("user", &user).len(), 1);
}

/// Sets a wrong recorded number for the user, as the superuser.
async fn drift(pool: &PgPool, user_id: Uuid, bytes: i64) {
    let changed = sqlx::query("UPDATE user_usage SET stored_bytes = $2 WHERE user_id = $1")
        .bind(user_id)
        .bind(bytes)
        .execute(pool)
        .await
        .unwrap();
    assert_eq!(changed.rows_affected(), 1);
}

/// Runs the maintenance loop's first pass until `done`, then stops it. Every org is recounted,
/// however lately it was.
async fn one_pass(state: &AppState, done: impl AsyncFnMut() -> bool) {
    one_pass_sparing(state, Duration::ZERO, done).await;
}

/// [`one_pass`], leaving alone the orgs recounted or recomputed within `fresh_for`.
async fn one_pass_sparing(
    state: &AppState,
    fresh_for: Duration,
    mut done: impl AsyncFnMut() -> bool,
) {
    let task = tokio::spawn(serve::prune_loop(
        state.db.clone(),
        Duration::from_secs(86_400),
        Duration::from_secs(20),
        Duration::from_secs(3600),
        fresh_for,
        state.shutdown.clone(),
    ));
    let started = Instant::now();
    while !done().await {
        assert!(started.elapsed() < Duration::from_secs(10), "never done");
        tokio::time::sleep(Duration::from_millis(20)).await;
    }
    state.shutdown.trigger();
    tokio::time::timeout(Duration::from_secs(2), task)
        .await
        .expect("the loop stops on shutdown")
        .unwrap();
}

#[sqlx::test(migrations = false)]
async fn maintenance_pass_recounts_and_corrects(pool: PgPool) {
    let logs = Captured::install();
    let (admin, state) = migrated(&pool).await;
    let mac = enrolled_as(&admin, &state, "blove", "macos").await;
    let right = enrolled_as(&admin, &state, "ada", "macos").await;
    push_fixture(&state, &mac.token).await;
    push_fixture(&state, &right.token).await;
    let stored = stored_bytes(&state, &mac).await;
    drift(&pool, mac.user_id, 7).await;

    let read = async |device: &devices::Enrolled| {
        usage::usage(&state.db, device.org_id, device.user_id)
            .await
            .unwrap()
    };
    assert_eq!(read(&mac).await.recounted_at, None);
    let user = mac.user_id.to_string();
    one_pass(&state, async || !logs.lines("user", &user).is_empty()).await;

    let after = read(&mac).await;
    assert_eq!(after.stored_bytes, stored);
    assert!(after.recounted_at.is_some_and(|at| at.ends_with('Z')));
    assert!(read(&right).await.recounted_at.is_some());

    let lines = logs.lines("user", &user);
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert_eq!(lines[0]["level"], "WARN");
    assert_eq!(lines[0]["org"], "cacheplane");
    assert_eq!(
        (&lines[0]["recorded"], &lines[0]["actual"]),
        (&json!(7), &json!(stored))
    );
    // A number that was right is not reported.
    let right = right.user_id.to_string();
    assert_eq!(logs.lines("user", &right), Vec::<Value>::new());
}

#[sqlx::test(migrations = false)]
async fn maintenance_pass_recomputes_every_orgs_window(pool: PgPool) {
    let logs = Captured::install();
    let (admin, state) = migrated(&pool).await;
    let mut users = Vec::new();
    for org in ["window-a", "window-b"] {
        let seeded = orgs::seed(&admin, org, org, org, org, &format!("{org}@example.test"))
            .await
            .unwrap();
        let ttl = Duration::from_secs(600);
        let code = devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, ttl)
            .await
            .unwrap();
        let mac = devices::redeem(&state.db, &code, "Mac", "macos")
            .await
            .unwrap();
        push_fixture(&state, &mac.token).await;
        users.push((org, mac.org_id, mac.user_id));
    }
    let bytes = async |org: Uuid, user: Uuid| {
        let numbers = window::numbers(&state.db, org, user).await.unwrap();
        assert_eq!(numbers.len(), 1);
        numbers[0].clone()
    };
    let right = bytes(users[0].1, users[0].2).await;
    // One org's thread has a wrong size, and the other's no row, as after migration 0028.
    for (statement, org) in [
        (
            "UPDATE thread_window SET transcript_bytes = 7 WHERE org_id = $1",
            users[0].1,
        ),
        ("DELETE FROM thread_window WHERE org_id = $1", users[1].1),
    ] {
        let changed = sqlx::query(statement)
            .bind(org)
            .execute(&pool)
            .await
            .unwrap();
        assert_eq!(changed.rows_affected(), 1);
    }

    let lines = |user: Uuid| logs.lines("user", &user.to_string());
    one_pass(&state, async || {
        users.iter().all(|(_, _, user)| !lines(*user).is_empty())
    })
    .await;
    for ((slug, org, user), recorded) in users.into_iter().zip([7, 0]) {
        let numbers = bytes(org, user).await;
        let actual = numbers.transcript_bytes;
        assert!(actual > 7);
        assert_eq!(numbers.last_activity, right.last_activity);
        let lines = lines(user);
        assert_eq!(lines.len(), 1, "{lines:?}");
        assert_eq!(lines[0]["level"], "WARN");
        assert_eq!(lines[0]["org"], slug);
        assert_eq!(lines[0]["thread"], right.thread_id);
        assert_eq!(
            (&lines[0]["recorded"], &lines[0]["actual"]),
            (&json!(recorded), &json!(actual))
        );
    }
}

/// A pass leaves alone an org that was recounted lately, as every org is when a second instance
/// starts after the first, and still recounts the one that was not.
#[sqlx::test(migrations = false)]
async fn a_pass_spares_the_orgs_recounted_lately(pool: PgPool) {
    let (admin, state) = migrated(&pool).await;
    let mut macs = Vec::new();
    for org in ["spare-a", "spare-b"] {
        let seeded = orgs::seed(&admin, org, org, org, org, &format!("{org}@example.test"))
            .await
            .unwrap();
        let ttl = Duration::from_secs(600);
        let code = devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, ttl)
            .await
            .unwrap();
        let mac = devices::redeem(&state.db, &code, "Mac", "macos")
            .await
            .unwrap();
        push_fixture(&state, &mac.token).await;
        usage::recount(&state.db, mac.org_id).await.unwrap();
        macs.push(mac);
    }
    // The org the loop visits first stays fresh, so it has been passed over by the time the other,
    // recounted a day ago, is corrected.
    let (first, _) = orgs::list(&state.db).await.unwrap()[0].clone();
    let fresh = macs.iter().find(|mac| mac.org_id == first).unwrap();
    let stale = macs.iter().find(|mac| mac.org_id != first).unwrap();
    let right = stored_bytes(&state, stale).await;
    sqlx::query("UPDATE user_usage SET recounted_at = now() - interval '1 day' WHERE org_id = $1")
        .bind(stale.org_id)
        .execute(&pool)
        .await
        .unwrap();
    drift(&pool, fresh.user_id, 7).await;
    drift(&pool, stale.user_id, 7).await;

    one_pass_sparing(&state, serve::RECOUNT_FRESH_FOR, async || {
        stored_bytes(&state, stale).await == right
    })
    .await;
    assert_eq!(stored_bytes(&state, fresh).await, 7);
}

#[sqlx::test(migrations = false)]
async fn a_failed_recount_is_logged_and_the_next_org_still_recounted(pool: PgPool) {
    let logs = Captured::install();
    let (admin, state) = migrated(&pool).await;
    let mut macs = Vec::new();
    for org in ["recount-a", "recount-b"] {
        let seeded = orgs::seed(&admin, org, org, org, org, &format!("{org}@example.test"))
            .await
            .unwrap();
        let ttl = Duration::from_secs(600);
        let code = devices::create_enrollment_code(&admin, seeded.org_id, seeded.user_id, ttl)
            .await
            .unwrap();
        let mac = devices::redeem(&state.db, &code, "Mac", "macos")
            .await
            .unwrap();
        push_fixture(&state, &mac.token).await;
        macs.push((org, mac));
    }
    // Fail whichever org the loop visits first, so the other one proves it went on.
    let (failing, _) = orgs::list(&state.db).await.unwrap()[0].clone();
    sqlx::raw_sql(&format!(
        "CREATE FUNCTION refuse_recount() RETURNS trigger LANGUAGE plpgsql AS \
             $$ BEGIN RAISE EXCEPTION 'refused by the test'; END $$; \
         CREATE TRIGGER refuse_recount BEFORE UPDATE ON user_usage FOR EACH ROW \
             WHEN (NEW.org_id = '{failing}') EXECUTE FUNCTION refuse_recount();"
    ))
    .execute(&pool)
    .await
    .unwrap();
    let (slug, broken) = macs.iter().find(|(_, mac)| mac.org_id == failing).unwrap();
    let (_, healthy) = macs.iter().find(|(_, mac)| mac.org_id != failing).unwrap();

    let recounted = async |device: &devices::Enrolled| {
        usage::usage(&state.db, device.org_id, device.user_id)
            .await
            .unwrap()
            .recounted_at
            .is_some()
    };
    one_pass(&state, async || recounted(healthy).await).await;
    assert!(!recounted(broken).await);
    let lines = logs.lines("org", slug);
    assert_eq!(lines.len(), 1, "{lines:?}");
    assert_eq!(lines[0]["level"], "ERROR");
}
