//! `GET /v1/threads/{id}/transcript` against a real PostgreSQL. Run with
//! `source <(../scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::time::Duration;

use axum::body::{to_bytes, Body};
use axum::http::{header, Request, StatusCode};
use b4hub::serve::{self, AppState};
use b4hub_core::entitlements::{Allowance, HISTORY_SERVED_BYTES};
use b4hub_db::{devices, entitlements, orgs, Db};
use serde_json::{json, Value};
use sqlx::PgPool;
use tower::ServiceExt;

/// The thread's id is one that a path must escape: `thread/1 é`.
const PATH: &str = "/v1/threads/thread%2F1%20%C3%A9/transcript";

/// A migrated hub, and the token of a Mac that pushed the thread with two items, `item 1` at
/// sequence 1 and `item 2` at sequence 2.
async fn hub_with_a_transcript(pool: &PgPool) -> (Db, AppState, String) {
    let (admin, app) = common::migrated(pool).await;
    let state = common::state(app);
    let user = orgs::seed(&admin, "acme", "Acme", "ada", "Ada", "ada@example.test")
        .await
        .unwrap();
    let code = devices::create_enrollment_code(
        &admin,
        user.org_id,
        user.user_id,
        Duration::from_secs(600),
    )
    .await
    .unwrap();
    let token = devices::redeem(&state.db, &code, "test device", "macos")
        .await
        .unwrap()
        .token;
    push(
        &state,
        &token,
        &[
            ("connections", json!({"id": "conn-1"})),
            (
                "threads",
                json!({"id": "thread/1 é", "connectionId": "conn-1"}),
            ),
            (
                "displayItems",
                json!({"id": "item 1", "threadId": "thread/1 é", "sequence": 1}),
            ),
            (
                "displayItems",
                json!({"id": "item 2", "threadId": "thread/1 é", "sequence": 2}),
            ),
        ],
    )
    .await;
    (admin, state, token)
}

/// Pushes an insert of each row, as the device's first changes.
async fn push(state: &AppState, token: &str, rows: &[(&str, Value)]) {
    let changes: Vec<Value> = rows
        .iter()
        .zip(1..)
        .map(|((table, row), seq)| {
            json!({
                "deviceSeq": seq, "wall": 1_761_900_000_000_i64 + seq, "table": table,
                "rowId": row["id"], "op": "insert", "column": null, "value": row,
            })
        })
        .collect();
    let request = Request::post("/v1/changes")
        .header(header::AUTHORIZATION, format!("Bearer {token}"))
        .header(header::CONTENT_TYPE, "application/json")
        .body(Body::from(json!({ "changes": changes }).to_string()))
        .unwrap();
    let response = serve::router(state.clone()).oneshot(request).await.unwrap();
    assert_eq!(response.status(), StatusCode::OK);
}

async fn get(state: &AppState, path: &str, token: Option<&str>) -> (StatusCode, Value) {
    let mut request = Request::get(path);
    if let Some(token) = token {
        request = request.header(header::AUTHORIZATION, format!("Bearer {token}"));
    }
    let request = request.body(Body::empty()).unwrap();
    let response = serve::router(state.clone()).oneshot(request).await.unwrap();
    let status = response.status();
    let bytes = to_bytes(response.into_body(), 1024 * 1024).await.unwrap();
    (status, serde_json::from_slice(&bytes).unwrap())
}

fn error_code(body: &Value) -> &str {
    body["error"]["details"]["code"]
        .as_str()
        .unwrap_or_default()
}

#[sqlx::test(migrations = false)]
async fn it_serves_the_transcript_from_a_position(pool: PgPool) {
    let (_, state, token) = hub_with_a_transcript(&pool).await;
    let (status, page) = get(&state, PATH, Some(&token)).await;
    assert_eq!(status, StatusCode::OK, "{page}");
    assert_eq!(page["more"], json!(false));
    let changes = page["changes"].as_array().unwrap();
    assert_eq!(changes.len(), 2);
    assert_eq!(changes[0]["rowId"], "item 1");
    assert_eq!(changes[0]["table"], "displayItems");
    assert_eq!(changes[0]["op"], "insert");
    assert_eq!(changes[0]["hubSeq"], 0);
    assert_eq!(changes[0]["value"]["sequence"], 1);

    let path = format!("{PATH}?afterSequence=1&afterId=item%201");
    let (status, rest) = get(&state, &path, Some(&token)).await;
    assert_eq!(status, StatusCode::OK, "{rest}");
    assert_eq!(rest, json!({"changes": [changes[1]], "more": false}));
}

#[sqlx::test(migrations = false)]
async fn a_withheld_thread_is_refused(pool: PgPool) {
    let (admin, state, token) = hub_with_a_transcript(&pool).await;
    // No transcript fits, which the next push decides.
    entitlements::set_default(&admin, HISTORY_SERVED_BYTES, Some(Allowance::Limit(0)))
        .await
        .unwrap();
    push(&state, &token, &[]).await;
    let (status, body) = get(&state, PATH, Some(&token)).await;
    assert_eq!(status, StatusCode::FORBIDDEN, "{body}");
    assert_eq!(error_code(&body), "transcript_withheld");
}

#[sqlx::test(migrations = false)]
async fn an_unknown_thread_is_not_found(pool: PgPool) {
    let (_, state, token) = hub_with_a_transcript(&pool).await;
    let (status, body) = get(&state, "/v1/threads/nothing/transcript", Some(&token)).await;
    assert_eq!(status, StatusCode::NOT_FOUND, "{body}");
    assert_eq!(error_code(&body), "not_found");
}

#[sqlx::test(migrations = false)]
async fn it_needs_a_token(pool: PgPool) {
    let (_, state, _) = hub_with_a_transcript(&pool).await;
    for token in [None, Some("not-a-token")] {
        let (status, body) = get(&state, PATH, token).await;
        assert_eq!(status, StatusCode::UNAUTHORIZED, "{body}");
        assert_eq!(error_code(&body), "unauthorized");
    }
}

#[sqlx::test(migrations = false)]
async fn half_a_position_is_a_bad_request(pool: PgPool) {
    let (_, state, token) = hub_with_a_transcript(&pool).await;
    for query in [
        "afterSequence=1",
        "afterId=item",
        "afterSequence=one&afterId=item",
    ] {
        let (status, body) = get(&state, &format!("{PATH}?{query}"), Some(&token)).await;
        assert_eq!(status, StatusCode::BAD_REQUEST, "{query}: {body}");
        assert_eq!(error_code(&body), "invalid_request");
    }
}
