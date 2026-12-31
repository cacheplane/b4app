//! Change ingest, materialisation, and the feed against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use b4hub_core::change::{table_spec, Change, ChangeOp, SYNCED_TABLES};
use b4hub_core::entitlements::{Allowance, HISTORY_SERVED_BYTES, STORAGE_RETAINED_BYTES};
use b4hub_core::hlc::Hlc;
use b4hub_db::changes::{self, PushOutcome, Rejected};
use b4hub_db::devices::{AuthedDevice, Platform};
use b4hub_db::{entitlements, usage, Db, Error};
use common::{
    assign_user_ceiling, delete, enrolled_as, insert, max_hub_seq, migrated, row, second_batch,
    update,
};
use serde_json::{json, Value};
use sqlx::types::Uuid;
use sqlx::PgPool;
use std::time::Duration;

/// `push`, reduced to `acceptedThrough`.
async fn push_through(app: &Db, who: &AuthedDevice, batch: &[Change]) -> b4hub_db::Result<i64> {
    changes::push(app, who, batch)
        .await
        .map(|outcome| outcome.accepted_through)
}

async fn count(app: &Db, who: &AuthedDevice, table: &str) -> i64 {
    let mut tx = app.tenant_tx(who.org_id).await.unwrap();
    let n = sqlx::query_scalar(&format!("SELECT count(*) FROM \"{table}\""))
        .fetch_one(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
    n
}

async fn thread_fixture(app: &Db, who: &AuthedDevice, first_seq: i64) {
    let batch = vec![
        insert(
            first_seq,
            "connections",
            "conn-1",
            json!({"id": "conn-1", "kind": "codex", "label": "Codex"}),
        ),
        insert(
            first_seq + 1,
            "threads",
            "thread-1",
            json!({"id": "thread-1", "connectionId": "conn-1", "title": "Original", "pinned": true}),
        ),
    ];
    push_through(app, who, &batch).await.unwrap();
}

#[sqlx::test(migrations = false)]
async fn push_materialises_and_is_idempotent(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    let batch = common::filtered_fixture();

    let accepted = push_through(&app, &device, &batch).await.unwrap();
    assert_eq!(accepted, 17);
    assert_eq!(count(&app, &device, "changes").await, 17);
    // Every fixture change carries its clock, and the hub stores it as sent.
    let stored = changes::pull(&app, &device, 0, 1000).await.unwrap();
    for (sent, kept) in batch.iter().zip(&stored.changes) {
        assert!(sent.hlc.is_some(), "fixture change {}", sent.device_seq);
        assert_eq!(Some(&kept.hlc), sent.hlc.as_ref());
    }

    let thread = row(&app, &device, "threads", "id", "thread-1")
        .await
        .expect("the thread is mirrored");
    assert_eq!(thread["title"], "Renamed");
    assert_eq!(thread["permission"], "plan");
    assert_eq!(thread["model"], Value::Null);
    assert_eq!(thread["pinned"], false);
    assert_eq!(thread["connectionId"], "conn-1");
    assert_eq!(thread["org_id"], device.org_id.to_string());
    assert_eq!(thread["user_id"], device.user_id.to_string());
    assert_eq!(thread["device_id"], device.device_id.to_string());
    // The draft was inserted then deleted: the hub keeps the row, marked deleted (D-089).
    let draft = row(&app, &device, "drafts", "threadId", "thread-1")
        .await
        .expect("a deleted row is kept");
    assert!(draft["deleted_at"].is_string(), "{draft}");
    assert!(thread["deleted_at"].is_null());
    // The view settings row, inserted then given a new quietThreads.
    let view = row(
        &app,
        &device,
        "viewSettings",
        "id",
        &format!("view:{}", device.user_id),
    )
    .await
    .expect("the view row is mirrored");
    assert_eq!(view["arrangement"], "needsYouFirst");
    assert_eq!(view["quietThreads"], "collapsed");
    assert_eq!(view["showArchived"], false);
    assert_eq!(count(&app, &device, "turns").await, 2);
    assert_eq!(count(&app, &device, "displayItems").await, 4);
    assert_eq!(count(&app, &device, "runtimeRequests").await, 1);

    let connection = row(&app, &device, "connections", "id", "conn-1")
        .await
        .unwrap();
    assert_eq!(
        connection["capabilities"]["permission_decisions"],
        "supported"
    );
    assert_eq!(connection["profileRevision"], 1);
    assert_eq!(connection["environmentId"], "project-1");
    for blanked in ["authReference", "localServerId", "target"] {
        assert_eq!(connection[blanked], Value::Null, "{blanked}");
    }
    let big = row(&app, &device, "displayItems", "id", "item-3")
        .await
        .unwrap();
    assert_eq!(big["payload"]["truncated"], true);
    assert_eq!(big["sequence"], 3);

    // A duplicate batch is accepted without being applied again: remove a row the batch
    // inserted, push the batch once more, and the row stays removed.
    let mut tx = app.tenant_tx(device.org_id).await.unwrap();
    sqlx::query("DELETE FROM turns WHERE \"id\" = 'turn-1'")
        .execute(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
    let again = push_through(&app, &device, &batch).await.unwrap();
    assert_eq!(again, 17);
    assert_eq!(count(&app, &device, "changes").await, 17);
    assert!(row(&app, &device, "turns", "id", "turn-1").await.is_none());
    assert_eq!(count(&app, &device, "turns").await, 1);

    // acceptedThrough is the batch's highest device sequence, wherever it sits in the batch,
    // and an empty batch reports what the device has already had accepted.
    let mut shuffled = batch[..3].to_vec();
    shuffled.reverse();
    assert_eq!(push_through(&app, &device, &shuffled).await.unwrap(), 3);
    assert_eq!(push_through(&app, &device, &[]).await.unwrap(), 17);
}

#[sqlx::test(migrations = false)]
async fn an_insert_upserts_only_the_columns_it_carries(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    thread_fixture(&app, &device, 1).await;

    // A later insert of the same row names two columns: those change, the others stay. The key
    // comes from the change's rowId and ownership columns from the token, whatever the value
    // claims.
    let sneaky = insert(
        3,
        "threads",
        "thread-1",
        json!({
            "id": "someone-else", "title": "Renamed", "connectionId": "conn-1",
            "org_id": "00000000-0000-0000-0000-000000000001",
            "user_id": "00000000-0000-0000-0000-000000000002",
            "bogus": "ignored",
        }),
    );
    push_through(&app, &device, &[sneaky]).await.unwrap();
    let thread = row(&app, &device, "threads", "id", "thread-1")
        .await
        .unwrap();
    assert_eq!(thread["title"], "Renamed");
    assert_eq!(thread["pinned"], true, "a column the insert did not carry");
    assert_eq!(thread["org_id"], device.org_id.to_string());
    assert_eq!(thread["user_id"], device.user_id.to_string());
    assert!(row(&app, &device, "threads", "id", "someone-else")
        .await
        .is_none());
    assert_eq!(count(&app, &device, "threads").await, 1);
}

#[sqlx::test(migrations = false)]
async fn a_turn_carries_open_work_and_origin(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    thread_fixture(&app, &device, 1).await;
    let batch = vec![
        insert(
            3,
            "turns",
            "turn-1",
            json!({"id": "turn-1", "threadId": "thread-1", "status": "terminal",
                   "openWork": 2, "origin": "task-notification"}),
        ),
        update(4, "turns", "turn-1", "openWork", Some(json!(1))),
    ];
    push_through(&app, &device, &batch).await.unwrap();
    let turn = row(&app, &device, "turns", "id", "turn-1").await.unwrap();
    assert_eq!(turn["openWork"], 1);
    assert_eq!(turn["origin"], "task-notification");
}

#[sqlx::test(migrations = false)]
async fn a_turn_without_the_new_columns_is_accepted(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    thread_fixture(&app, &device, 1).await;
    let old = insert(
        3,
        "turns",
        "turn-1",
        json!({"id": "turn-1", "threadId": "thread-1", "operationId": "op-1",
               "nativeTurnId": "n-1", "inputRef": "i-1", "status": "terminal",
               "submission": "accepted", "outcome": "completed",
               "createdAt": "2026-11-19T10:00:00Z", "updatedAt": "2026-11-19T10:00:01Z"}),
    );
    push_through(&app, &device, &[old]).await.unwrap();
    let turn = row(&app, &device, "turns", "id", "turn-1").await.unwrap();
    assert_eq!(turn["status"], "terminal");
    assert_eq!(turn["openWork"], Value::Null);
    assert_eq!(turn["origin"], Value::Null);
}

#[sqlx::test(migrations = false)]
async fn updates_set_one_column_and_null_clears_it(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    thread_fixture(&app, &device, 1).await;

    let batch = vec![
        update(3, "threads", "thread-1", "pinned", Some(json!(false))),
        update(4, "threads", "thread-1", "context", Some(json!("notes"))),
        update(5, "threads", "thread-1", "title", None),
    ];
    push_through(&app, &device, &batch).await.unwrap();
    let thread = row(&app, &device, "threads", "id", "thread-1")
        .await
        .unwrap();
    assert_eq!(thread["pinned"], false);
    assert_eq!(thread["context"], "notes");
    assert_eq!(thread["title"], Value::Null);
    assert_eq!(thread["connectionId"], "conn-1");

    // A jsonb column takes a JSON value whole.
    let capabilities = json!({"streaming": false, "list": [1, 2]});
    push_through(
        &app,
        &device,
        &[update(
            6,
            "connections",
            "conn-1",
            "capabilities",
            Some(capabilities.clone()),
        )],
    )
    .await
    .unwrap();
    let connection = row(&app, &device, "connections", "id", "conn-1")
        .await
        .unwrap();
    assert_eq!(connection["capabilities"], capabilities);
}

#[sqlx::test(migrations = false)]
async fn changes_that_cannot_apply_are_recorded_but_skipped(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    thread_fixture(&app, &device, 1).await;

    let batch = vec![
        // Not a synced table (the Mac never uploads localServers).
        insert(3, "localServers", "ls-1", json!({"id": "ls-1"})),
        insert(4, "nonsense", "x", json!({"id": "x"})),
        // Parents that do not exist in this org.
        insert(
            5,
            "turns",
            "turn-orphan",
            json!({"id": "turn-orphan", "threadId": "no-such-thread"}),
        ),
        insert(
            6,
            "displayItems",
            "item-orphan",
            json!({"id": "item-orphan", "threadId": "no-such-thread"}),
        ),
        insert(
            7,
            "runtimeRequests",
            "req-orphan",
            json!({"id": "req-orphan"}),
        ),
        insert(
            8,
            "drafts",
            "no-such-thread",
            json!({"threadId": "no-such-thread", "text": "x"}),
        ),
        insert(
            9,
            "threads",
            "thread-orphan",
            json!({"id": "thread-orphan", "connectionId": "no-such-connection"}),
        ),
        // Malformed: an insert whose value is not an object, an update with no column or an
        // unknown column or the key column, and a value of the wrong type.
        insert(10, "threads", "thread-1", json!("not an object")),
        Change {
            column: None,
            ..update(11, "threads", "thread-1", "x", Some(json!("v")))
        },
        update(12, "threads", "thread-1", "nope", Some(json!("v"))),
        update(13, "threads", "thread-1", "id", Some(json!("renamed"))),
        update(14, "threads", "thread-1", "org_id", Some(json!("x"))),
        update(15, "threads", "thread-1", "pinned", Some(json!("maybe"))),
        // An update and a delete of rows that are not there.
        update(16, "threads", "no-such-row", "title", Some(json!("x"))),
        delete(17, "turns", "no-such-row"),
        // And one that applies, after all the failures: the batch is not poisoned.
        update(
            18,
            "threads",
            "thread-1",
            "title",
            Some(json!("Still applied")),
        ),
    ];
    let accepted = push_through(&app, &device, &batch).await.unwrap();
    assert_eq!(accepted, 18);
    assert_eq!(count(&app, &device, "changes").await, 2 + 16);

    for (table, key, id) in [
        ("turns", "id", "turn-orphan"),
        ("displayItems", "id", "item-orphan"),
        ("runtimeRequests", "id", "req-orphan"),
        ("drafts", "threadId", "no-such-thread"),
        ("threads", "id", "thread-orphan"),
        ("threads", "id", "renamed"),
        ("threads", "id", "no-such-row"),
    ] {
        assert!(
            row(&app, &device, table, key, id).await.is_none(),
            "{table} {id}"
        );
    }
    let thread = row(&app, &device, "threads", "id", "thread-1")
        .await
        .unwrap();
    assert_eq!(thread["title"], "Still applied");
    assert_eq!(
        thread["pinned"], true,
        "a wrongly typed value changed nothing"
    );
    assert_eq!(thread["org_id"], device.org_id.to_string());
}

/// An app from before the environments rename still pushes `projects` and `projectFolders`.
/// The hub has no such tables and treats the names like any other unknown table: the change is
/// recorded and skipped, the push is accepted, and nothing errors.
#[sqlx::test(migrations = false)]
async fn a_push_naming_the_old_projects_table_is_skipped_like_any_unknown_table(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    thread_fixture(&app, &device, 1).await;
    let before = count(&app, &device, "changes").await;

    let batch = vec![
        insert(3, "nonsense", "x", json!({"id": "x"})),
        insert(
            4,
            "projects",
            "proj-1",
            json!({"id": "proj-1", "name": "b4app"}),
        ),
        insert(
            5,
            "projectFolders",
            "folder-1",
            json!({"id": "folder-1", "projectId": "proj-1", "path": "/tmp/b4app"}),
        ),
        update(6, "projects", "proj-1", "name", Some(json!("renamed"))),
        update(7, "threads", "thread-1", "projectId", Some(json!("proj-1"))),
    ];
    let outcome = changes::push(&app, &device, &batch).await.unwrap();
    assert_eq!(outcome.accepted_through, 7);
    assert!(outcome.rejected.is_empty(), "{:?}", outcome.rejected);
    assert_eq!(count(&app, &device, "changes").await, before + 5);
    for table in ["environments", "environmentFolders"] {
        assert_eq!(count(&app, &device, table).await, 0, "{table}");
    }
    let thread = row(&app, &device, "threads", "id", "thread-1")
        .await
        .unwrap();
    assert_eq!(thread["environmentId"], Value::Null);
}

#[sqlx::test(migrations = false)]
async fn a_user_cannot_touch_another_users_rows(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let alice = common::enrolled(&admin, &app, "alice").await;
    let bob = common::enrolled(&admin, &app, "bob").await;
    assert_eq!(alice.org_id, bob.org_id);
    thread_fixture(&app, &alice, 1).await;

    // Bob's device writes with alice's row ids, in the same org.
    let batch = vec![
        insert(
            1,
            "connections",
            "conn-1",
            json!({"id": "conn-1", "label": "Hijacked"}),
        ),
        // Alice's thread as a parent does not count for bob.
        insert(
            2,
            "turns",
            "turn-bob",
            json!({"id": "turn-bob", "threadId": "thread-1"}),
        ),
        update(3, "threads", "thread-1", "title", Some(json!("Hijacked"))),
        delete(4, "threads", "thread-1"),
    ];
    assert_eq!(push_through(&app, &bob, &batch).await.unwrap(), 4);

    let connection = row(&app, &alice, "connections", "id", "conn-1")
        .await
        .unwrap();
    assert_eq!(connection["label"], "Codex");
    assert_eq!(connection["user_id"], alice.user_id.to_string());
    let thread = row(&app, &alice, "threads", "id", "thread-1")
        .await
        .unwrap();
    assert_eq!(thread["title"], "Original");
    assert!(row(&app, &alice, "turns", "id", "turn-bob").await.is_none());
}

#[sqlx::test(migrations = false)]
async fn pull_pages_and_is_scoped_to_the_user(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    let other = common::enrolled(&admin, &app, "alice").await;
    push_through(&app, &device, &common::filtered_fixture())
        .await
        .unwrap();

    let first = changes::pull(&app, &device, 0, 5).await.unwrap();
    assert_eq!(first.changes.len(), 5);
    assert!(first.more);
    assert_eq!(first.next, 5);
    assert_eq!(
        first.changes.iter().map(|c| c.hub_seq).collect::<Vec<_>>(),
        vec![1, 2, 3, 4, 5]
    );
    assert!(first
        .changes
        .iter()
        .all(|c| c.device_id == device.device_id));
    assert_eq!(first.changes[0].table, "connections");
    assert_eq!(first.changes[0].device_seq, 1);
    assert_eq!(first.changes[1].row_id, "thread-1");

    let rest = changes::pull(&app, &device, first.next, 1000)
        .await
        .unwrap();
    assert_eq!(rest.changes.len(), 12);
    assert!(!rest.more);
    assert_eq!(rest.next, 17);
    assert_eq!(rest.changes[4].op, ChangeOp::Update);
    assert_eq!(rest.changes[4].column.as_deref(), Some("title"));
    assert_eq!(rest.changes[6].op, ChangeOp::Delete);
    assert_eq!(rest.changes[6].value, None);
    assert_eq!(rest.changes[7].column.as_deref(), Some("permission"));
    assert_eq!(
        (rest.changes[8].table.as_str(), rest.changes[8].op),
        ("viewSettings", ChangeOp::Insert)
    );
    assert_eq!(rest.changes[9].column.as_deref(), Some("quietThreads"));
    let truncated = rest
        .changes
        .iter()
        .find(|c| c.row_id == "item-3")
        .and_then(|c| c.value.as_ref())
        .unwrap();
    assert_eq!(truncated["payload"]["truncated"], true);

    // A page that ends exactly at the last change is not "more".
    let exact = changes::pull(&app, &device, 5, 12).await.unwrap();
    assert_eq!(
        (exact.changes.len(), exact.more, exact.next),
        (12, false, 17)
    );
    // Nothing after the end: an empty page keeps the cursor.
    let empty = changes::pull(&app, &device, 17, 1000).await.unwrap();
    assert!(empty.changes.is_empty());
    assert_eq!((empty.next, empty.more), (17, false));
    // A limit of zero is clamped, not an error.
    assert_eq!(
        changes::pull(&app, &device, 0, 0)
            .await
            .unwrap()
            .changes
            .len(),
        1
    );

    // Another user in the same org sees none of it.
    let theirs = changes::pull(&app, &other, 0, 1000).await.unwrap();
    assert!(theirs.changes.is_empty());
    // Their feed is empty, but the cursor still moves to the org's newest change: nothing of
    // theirs lies before it.
    assert_eq!(theirs.next, 17);

    // The same device id's rows are the device's own: the feed is scoped by user, so a second
    // device of the same user would see this device's changes.
    let second = {
        let seeded = b4hub_db::orgs::find_user(&admin, device.org_id, "blove")
            .await
            .unwrap()
            .unwrap();
        let code = b4hub_db::devices::create_enrollment_code(
            &admin,
            device.org_id,
            seeded,
            std::time::Duration::from_secs(600),
        )
        .await
        .unwrap();
        let enrolled = b4hub_db::devices::redeem(&app, &code, "phone", "ios")
            .await
            .unwrap();
        AuthedDevice {
            org_id: enrolled.org_id,
            user_id: enrolled.user_id,
            device_id: enrolled.device_id,
            platform: Platform::Ios,
        }
    };
    let phone = changes::pull(&app, &second, 0, 1000).await.unwrap();
    assert_eq!(phone.changes.len(), 17);
    assert!(phone
        .changes
        .iter()
        .all(|c| c.device_id == device.device_id));
}

#[sqlx::test(migrations = false)]
async fn another_org_sees_nothing_of_the_feed_or_the_mirror(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    let outsider = common::enrolled_in(&admin, &app, "other", "eve").await;
    push_through(&app, &device, &common::filtered_fixture())
        .await
        .unwrap();

    let page = changes::pull(&app, &outsider, 0, 1000).await.unwrap();
    assert!(page.changes.is_empty());
    for table in std::iter::once("changes").chain(SYNCED_TABLES) {
        assert_eq!(count(&app, &outsider, table).await, 0, "{table}");
        // The fixture has no environments or usage (`connection_usage_is_mirrored_and_pulled` covers
        // that table); its draft is deleted, and kept.
        if !["environments", "environmentFolders", "connectionUsage"].contains(&table) {
            assert!(count(&app, &device, table).await > 0, "{table}");
        }
    }
    // No tenant context at all: nothing either.
    for table in std::iter::once("changes")
        .chain(SYNCED_TABLES)
        .chain(["column_clocks", "org_sync_horizons"])
    {
        let n: i64 = sqlx::query_scalar(&format!("SELECT count(*) FROM \"{table}\""))
            .fetch_one(&app.pool)
            .await
            .unwrap();
        assert_eq!(n, 0, "{table}");
    }
    // The outsider reusing the same device sequence numbers and row ids is independent.
    let accepted = push_through(&app, &outsider, &common::filtered_fixture())
        .await
        .unwrap();
    assert_eq!(accepted, 17);
    assert_eq!(count(&app, &outsider, "threads").await, 1);
    assert_eq!(count(&app, &device, "changes").await, 17);
}

/// A connection's usage (plan windows, B4 token totals) is mirrored like any synced row, so a phone
/// pulls it; its JSON documents arrive whole.
#[sqlx::test(migrations = false)]
async fn connection_usage_is_mirrored_and_pulled(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let mac = common::enrolled(&admin, &app, "blove").await;
    thread_fixture(&app, &mac, 1).await;
    let reading = json!({"weekly": {"usedPercent": 87, "windowMinutes": 10080}, "blocked": false,
                         "planType": "promax", "observedAt": "2026-11-02T10:00:00.000Z"});
    push_through(
        &app,
        &mac,
        &[insert(
            3,
            "connectionUsage",
            "conn-1",
            json!({"connectionId": "conn-1", "reading": reading, "updatedAt": "2026-11-02T10:00:01.000Z"}),
        )],
    )
    .await
    .unwrap();
    let stored = row(&app, &mac, "connectionUsage", "connectionId", "conn-1")
        .await
        .unwrap();
    assert_eq!(stored["reading"]["planType"], "promax");
    let tokens = json!({"today": 7, "week": 22, "day": "2026-11-02", "weekStart": "2026-10-26"});
    push_through(
        &app,
        &mac,
        &[update(
            4,
            "connectionUsage",
            "conn-1",
            "tokens",
            Some(tokens.clone()),
        )],
    )
    .await
    .unwrap();
    let stored = row(&app, &mac, "connectionUsage", "connectionId", "conn-1")
        .await
        .unwrap();
    assert_eq!(stored["tokens"], tokens);
    let page = changes::pull(&app, &mac, 0, 100).await.unwrap();
    assert!(page
        .changes
        .iter()
        .any(|change| change.table == "connectionUsage" && change.row_id == "conn-1"));
}

#[sqlx::test(migrations = false)]
async fn mirrored_columns_are_the_macs_columns(pool: PgPool) {
    let (admin, _app) = common::migrated(&pool).await;
    for name in SYNCED_TABLES {
        let spec = table_spec(name).unwrap();
        let mut expected: Vec<String> = spec.columns.iter().map(|c| c.to_string()).collect();
        expected.extend(
            [
                "org_id",
                "user_id",
                "device_id",
                "owner_device_id",
                "deleted_at",
            ]
            .map(String::from),
        );
        expected.sort();
        let mut actual: Vec<String> = sqlx::query_scalar(
            "SELECT column_name::text FROM information_schema.columns \
             WHERE table_schema = 'public' AND table_name = $1",
        )
        .bind(name)
        .fetch_all(&admin.pool)
        .await
        .unwrap();
        actual.sort();
        assert_eq!(actual, expected, "{name}");
        let key_nullable: String = sqlx::query_scalar(
            "SELECT is_nullable::text FROM information_schema.columns \
             WHERE table_schema = 'public' AND table_name = $1 AND column_name = $2",
        )
        .bind(name)
        .bind(spec.key)
        .fetch_one(&admin.pool)
        .await
        .unwrap();
        assert_eq!(key_nullable, "NO", "{name} key");
    }
}

#[sqlx::test(migrations = false)]
async fn row_level_security_is_forced_on_every_sync_table(pool: PgPool) {
    let (admin, _app) = common::migrated(&pool).await;
    for table in std::iter::once("changes")
        .chain(SYNCED_TABLES)
        .chain(["column_clocks"])
    {
        let (enabled, forced): (bool, bool) = sqlx::query_as(
            "SELECT relrowsecurity, relforcerowsecurity FROM pg_class \
             WHERE relname = $1 AND relnamespace = 'public'::regnamespace",
        )
        .bind(table)
        .fetch_one(&admin.pool)
        .await
        .unwrap();
        assert!(enabled && forced, "{table}");
    }
}

#[sqlx::test(migrations = false)]
async fn two_devices_pushing_at_once_all_land_in_one_order(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let alice = common::enrolled(&admin, &app, "alice").await;
    let bob = common::enrolled(&admin, &app, "bob").await;

    let batch_for = |offset: i64| -> Vec<Change> {
        (1..=40)
            .map(|n| {
                insert(
                    n,
                    "connections",
                    &format!("c-{offset}-{n}"),
                    json!({"label": n}),
                )
            })
            .collect()
    };
    let (a, b) = (batch_for(1), batch_for(2));
    let (app_a, app_b) = (app.clone(), app.clone());
    let task_a = tokio::spawn(async move { push_through(&app_a, &alice, &a).await });
    let task_b = tokio::spawn(async move { push_through(&app_b, &bob, &b).await });
    assert_eq!(task_a.await.unwrap().unwrap(), 40);
    assert_eq!(task_b.await.unwrap().unwrap(), 40);

    // Each user reads their own 40, in increasing order.
    for who in [&alice, &bob] {
        let page = changes::pull(&app, who, 0, 1000).await.unwrap();
        assert_eq!(page.changes.len(), 40);
        assert!(page.changes.windows(2).all(|w| w[0].hub_seq < w[1].hub_seq));
    }
    assert_eq!(count(&app, &alice, "changes").await, 80);
}

// ---- Task 5: clocks, ownership, the write rule, per-change rejection, scrubbing ----

const T0: i64 = 1_761_900_000_000;
const MAC_CLOCK: &str = "mac-device";
const PHONE_CLOCK: &str = "phone-device";

/// `change` stamped `offset_ms` after `T0` by the clock of `who`.
fn at(change: Change, offset_ms: i64, who: &str) -> Change {
    Change {
        wall: T0 + offset_ms,
        hlc: Some(Hlc::new((T0 + offset_ms) as u64, 0, who).to_string()),
        ..change
    }
}

fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .unwrap()
        .as_millis() as i64
}

/// A Mac and a phone of one user, and a thread the Mac inserted at `T0 + 100`.
async fn mac_and_phone(admin: &Db, app: &Db) -> (AuthedDevice, AuthedDevice) {
    let mac = common::enrolled(admin, app, "blove").await;
    let phone = common::enrolled_as(admin, app, "blove", "ios").await;
    assert_eq!((mac.user_id, mac.org_id), (phone.user_id, phone.org_id));
    assert_eq!(
        (mac.platform, phone.platform),
        (Platform::Macos, Platform::Ios)
    );
    let batch = vec![
        at(
            insert(
                1,
                "connections",
                "conn-1",
                json!({"id": "conn-1", "label": "Codex"}),
            ),
            50,
            MAC_CLOCK,
        ),
        at(
            insert(
                2,
                "threads",
                "thread-1",
                json!({"id": "thread-1", "connectionId": "conn-1", "title": "Original",
                       "pinned": false, "continuity": "native"}),
            ),
            100,
            MAC_CLOCK,
        ),
    ];
    push_through(app, &mac, &batch).await.unwrap();
    (mac, phone)
}

async fn title(app: &Db, who: &AuthedDevice) -> Value {
    row(app, who, "threads", "id", "thread-1").await.unwrap()["title"].clone()
}

#[sqlx::test(migrations = false)]
async fn phone_title_edit_applies_and_later_mac_edit_wins(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;

    let from_phone = at(
        update(
            1,
            "threads",
            "thread-1",
            "title",
            Some(json!("Phone title")),
        ),
        200,
        PHONE_CLOCK,
    );
    let outcome = changes::push(&app, &phone, &[from_phone]).await.unwrap();
    assert_eq!(
        outcome,
        PushOutcome {
            accepted_through: 1,
            rejected: vec![],
            notifications: vec![],
            withdrawals: vec![],
            refreshes: vec![]
        }
    );
    assert_eq!(title(&app, &mac).await, "Phone title");

    let from_mac = at(
        update(3, "threads", "thread-1", "title", Some(json!("Mac title"))),
        300,
        MAC_CLOCK,
    );
    push_through(&app, &mac, &[from_mac]).await.unwrap();
    assert_eq!(title(&app, &mac).await, "Mac title");
}

/// Deleting a thread on the phone marks it, by clock like its other columns; the hub keeps the row
/// and its turns (the owner's rule: no hard delete on the hub).
#[sqlx::test(migrations = false)]
async fn a_phone_marks_a_thread_deleted_and_the_row_stays(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    let turn = at(
        insert(
            3,
            "turns",
            "turn-1",
            json!({"id": "turn-1", "threadId": "thread-1", "status": "terminal"}),
        ),
        150,
        MAC_CLOCK,
    );
    push_through(&app, &mac, &[turn]).await.unwrap();

    let deleted = at(
        update(
            1,
            "threads",
            "thread-1",
            "userDeletedAt",
            Some(json!("2026-11-02T12:00:00.000Z")),
        ),
        200,
        PHONE_CLOCK,
    );
    let outcome = changes::push(&app, &phone, &[deleted]).await.unwrap();
    assert_eq!(
        outcome,
        PushOutcome {
            accepted_through: 1,
            rejected: vec![],
            notifications: vec![],
            withdrawals: vec![],
            refreshes: vec![]
        }
    );
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["userDeletedAt"], "2026-11-02T12:00:00.000Z");
    assert_eq!(thread["title"], "Original");
    assert!(row(&app, &mac, "turns", "id", "turn-1").await.is_some());

    // An older write by the Mac's clock does not clear it.
    let stale = at(
        update(4, "threads", "thread-1", "userDeletedAt", None),
        180,
        MAC_CLOCK,
    );
    push_through(&app, &mac, &[stale]).await.unwrap();
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["userDeletedAt"], "2026-11-02T12:00:00.000Z");
}

/// The mark is never cleared: an update that sets `userDeletedAt` to null is refused, from the
/// phone or the Mac, however new its clock, and is not recorded.
#[sqlx::test(migrations = false)]
async fn clearing_the_delete_mark_is_refused(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    let mark = at(
        update(
            1,
            "threads",
            "thread-1",
            "userDeletedAt",
            Some(json!("2026-11-02T12:00:00.000Z")),
        ),
        200,
        PHONE_CLOCK,
    );
    push_through(&app, &phone, &[mark]).await.unwrap();

    for (who, seq, value) in [
        (&phone, 2, None),
        (&phone, 3, Some(Value::Null)),
        (&mac, 3, None),
    ] {
        let clear = at(
            update(seq, "threads", "thread-1", "userDeletedAt", value),
            900,
            if who.platform == Platform::Macos {
                MAC_CLOCK
            } else {
                PHONE_CLOCK
            },
        );
        let outcome = changes::push(&app, who, &[clear]).await.unwrap();
        assert_eq!(
            outcome,
            PushOutcome {
                accepted_through: seq,
                rejected: vec![Rejected {
                    device_seq: seq,
                    code: changes::CANNOT_CLEAR
                }],
                notifications: vec![],
                withdrawals: vec![],
                refreshes: vec![]
            }
        );
    }
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["userDeletedAt"], "2026-11-02T12:00:00.000Z");

    // A newer insert of the thread that carries a null mark leaves the mark alone.
    let reinsert = at(
        insert(
            4,
            "threads",
            "thread-1",
            json!({"id": "thread-1", "connectionId": "conn-1", "title": "Again", "userDeletedAt": null}),
        ),
        950,
        MAC_CLOCK,
    );
    push_through(&app, &mac, &[reinsert]).await.unwrap();
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["title"], "Again");
    assert_eq!(thread["userDeletedAt"], "2026-11-02T12:00:00.000Z");
}

#[sqlx::test(migrations = false)]
async fn stale_phone_edit_loses(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;

    let from_mac = at(
        update(3, "threads", "thread-1", "title", Some(json!("Mac title"))),
        500,
        MAC_CLOCK,
    );
    push_through(&app, &mac, &[from_mac]).await.unwrap();

    // The phone edited earlier by its clock but pushed later: it loses, yet stays in the log.
    let stale = at(
        update(1, "threads", "thread-1", "title", Some(json!("Stale"))),
        300,
        PHONE_CLOCK,
    );
    let outcome = changes::push(&app, &phone, &[stale]).await.unwrap();
    assert_eq!(
        outcome,
        PushOutcome {
            accepted_through: 1,
            rejected: vec![],
            notifications: vec![],
            withdrawals: vec![],
            refreshes: vec![]
        }
    );
    assert_eq!(title(&app, &mac).await, "Mac title");
    assert_eq!(count(&app, &mac, "changes").await, 4);
    let page = changes::pull(&app, &mac, 0, 1000).await.unwrap();
    assert_eq!(page.changes.last().unwrap().value, Some(json!("Stale")));
}

#[sqlx::test(migrations = false)]
async fn phone_cannot_write_mac_only_columns(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    let before = count(&app, &mac, "changes").await;

    let batch = vec![
        at(
            update(
                1,
                "threads",
                "thread-1",
                "continuity",
                Some(json!("forged")),
            ),
            200,
            PHONE_CLOCK,
        ),
        at(
            insert(
                2,
                "turns",
                "turn-p",
                json!({"id": "turn-p", "threadId": "thread-1"}),
            ),
            210,
            PHONE_CLOCK,
        ),
        // A phone cannot write environmentId (clocked, but Mac-only), delete, or touch a table the
        // list does not name.
        at(
            update(
                3,
                "threads",
                "thread-1",
                "environmentId",
                Some(json!("p-1")),
            ),
            220,
            PHONE_CLOCK,
        ),
        at(delete(4, "threads", "thread-1"), 230, PHONE_CLOCK),
        at(
            update(5, "connections", "conn-1", "label", Some(json!("Forged"))),
            240,
            PHONE_CLOCK,
        ),
        // A writable column in the same batch still applies.
        at(
            update(6, "threads", "thread-1", "pinned", Some(json!(true))),
            250,
            PHONE_CLOCK,
        ),
    ];
    let outcome = changes::push(&app, &phone, &batch).await.unwrap();
    assert_eq!(outcome.accepted_through, 6);
    assert_eq!(
        outcome.rejected,
        (1..=5)
            .map(|device_seq| Rejected {
                device_seq,
                code: "column_not_writable"
            })
            .collect::<Vec<_>>()
    );
    // Only the writable change reached the log; the refused ones are invisible to other devices.
    assert_eq!(count(&app, &mac, "changes").await, before + 1);
    assert!(row(&app, &mac, "turns", "id", "turn-p").await.is_none());
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["continuity"], "native");
    assert_eq!(thread["pinned"], true);
    assert_eq!(thread["environmentId"], Value::Null);

    // The same changes from the Mac work.
    let from_mac: Vec<Change> = batch
        .into_iter()
        .take(3)
        .enumerate()
        .map(|(n, change)| Change {
            device_seq: 10 + n as i64,
            ..change
        })
        .collect();
    let outcome = changes::push(&app, &mac, &from_mac).await.unwrap();
    assert!(outcome.rejected.is_empty());
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["continuity"], "forged");
    assert_eq!(thread["environmentId"], "p-1");
    assert!(row(&app, &mac, "turns", "id", "turn-p").await.is_some());
}

#[sqlx::test(migrations = false)]
async fn a_phone_may_insert_a_draft_and_clear_it(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    let batch = vec![
        at(
            insert(
                1,
                "drafts",
                "thread-1",
                json!({"threadId": "thread-1", "text": "hello", "updatedAt": "t"}),
            ),
            200,
            PHONE_CLOCK,
        ),
        at(
            update(2, "drafts", "thread-1", "text", Some(json!(""))),
            210,
            PHONE_CLOCK,
        ),
    ];
    let outcome = changes::push(&app, &phone, &batch).await.unwrap();
    assert!(outcome.rejected.is_empty());
    let draft = row(&app, &mac, "drafts", "threadId", "thread-1")
        .await
        .unwrap();
    assert_eq!(draft["text"], "", "cleared, not NULL and not deleted");
}

#[sqlx::test(migrations = false)]
async fn an_insert_counts_per_clocked_column_at_its_clock(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    let rename = at(
        update(
            1,
            "threads",
            "thread-1",
            "title",
            Some(json!("Phone title")),
        ),
        400,
        PHONE_CLOCK,
    );
    push_through(&app, &phone, &[rename]).await.unwrap();

    // The Mac re-sends the whole row, stamped before the phone's edit: the title keeps the
    // phone's value, the unclocked columns take the insert's.
    let resend = at(
        insert(
            3,
            "threads",
            "thread-1",
            json!({"id": "thread-1", "connectionId": "conn-1", "title": "Old",
                   "continuity": "resumed", "pinned": true}),
        ),
        300,
        MAC_CLOCK,
    );
    push_through(&app, &mac, &[resend]).await.unwrap();
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["title"], "Phone title");
    assert_eq!(thread["continuity"], "resumed");
    assert_eq!(
        thread["pinned"], true,
        "pinned was last clocked at the first insert"
    );

    // Stamped after it, the insert's title wins.
    let resend = at(
        insert(
            4,
            "threads",
            "thread-1",
            json!({"id": "thread-1", "connectionId": "conn-1", "title": "Newest"}),
        ),
        500,
        MAC_CLOCK,
    );
    push_through(&app, &mac, &[resend]).await.unwrap();
    assert_eq!(title(&app, &mac).await, "Newest");
}

#[sqlx::test(migrations = false)]
async fn a_change_without_a_clock_gets_the_wall_derived_one(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let mac = common::enrolled(&admin, &app, "blove").await;
    let bare = insert(1, "connections", "c", json!({"id": "c"}));
    push_through(&app, &mac, std::slice::from_ref(&bare))
        .await
        .unwrap();
    let page = changes::pull(&app, &mac, 0, 10).await.unwrap();
    assert_eq!(
        page.changes[0].hlc,
        Hlc::derived(bare.wall, &mac.device_id.to_string()).to_string()
    );
}

#[sqlx::test(migrations = false)]
async fn a_malformed_clock_is_rejected_and_the_rest_lands(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    let before = count(&app, &mac, "changes").await;
    let good = at(
        update(1, "threads", "thread-1", "title", Some(json!("Fine"))),
        200,
        PHONE_CLOCK,
    );
    let bad = |seq, hlc: &str| Change {
        hlc: Some(hlc.into()),
        ..update(seq, "threads", "thread-1", "pinned", Some(json!(true)))
    };
    let batch = vec![
        good,
        bad(2, "garbage"),
        bad(3, "0192E0F1A2B3-0000-dev"),
        bad(4, ""),
    ];
    let outcome = changes::push(&app, &phone, &batch).await.unwrap();
    assert_eq!(outcome.accepted_through, 4);
    assert_eq!(
        outcome.rejected,
        (2..=4)
            .map(|device_seq| Rejected {
                device_seq,
                code: "invalid_clock"
            })
            .collect::<Vec<_>>()
    );
    assert_eq!(count(&app, &mac, "changes").await, before + 1);
    assert_eq!(title(&app, &mac).await, "Fine");
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["pinned"], false);
}

#[sqlx::test(migrations = false)]
async fn push_clamps_a_clock_far_ahead(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;

    let now = now_ms();
    let hour_ahead = Hlc::new((now + 3_600_000) as u64, 5, PHONE_CLOCK);
    let ahead = Change {
        hlc: Some(hour_ahead.to_string()),
        wall: now,
        ..update(
            1,
            "threads",
            "thread-1",
            "title",
            Some(json!("From the future")),
        )
    };
    // Ten seconds inside the limit: kept as sent.
    let edge = Hlc::new((now + 290_000) as u64, 1, PHONE_CLOCK);
    let at_edge = Change {
        hlc: Some(edge.to_string()),
        ..update(2, "threads", "thread-1", "pinned", Some(json!(true)))
    };
    push_through(&app, &phone, &[ahead, at_edge]).await.unwrap();
    let stored = changes::pull(&app, &mac, 0, 1000).await.unwrap();
    let kept: Vec<&str> = stored.changes[2..].iter().map(|c| c.hlc.as_str()).collect();
    let clamped = Hlc::parse(kept[0]).unwrap();
    assert!(clamped.millis() as i64 <= now_ms() + 1_000, "{clamped}");
    assert!(clamped.millis() as i64 >= now, "{clamped}");
    assert_eq!((clamped.counter(), clamped.device_id()), (0, PHONE_CLOCK));
    assert_eq!(kept[1], edge.as_str());

    // The clamped clock cannot beat the Mac's next honest edit.
    let honest = at(
        update(3, "threads", "thread-1", "title", Some(json!("Mac title"))),
        0,
        MAC_CLOCK,
    );
    let honest = Change {
        hlc: Some(Hlc::new((now_ms() + 5_000) as u64, 0, MAC_CLOCK).to_string()),
        ..honest
    };
    push_through(&app, &mac, &[honest]).await.unwrap();
    assert_eq!(title(&app, &mac).await, "Mac title");
}

#[sqlx::test(migrations = false)]
async fn connection_secrets_are_scrubbed_even_if_sent(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let mac = common::enrolled(&admin, &app, "blove").await;
    let insert_with_secrets = insert(
        1,
        "connections",
        "conn-1",
        json!({"id": "conn-1", "kind": "codex", "label": "Codex",
               "target": "/usr/bin/codex", "authReference": "secret:x", "localServerId": "ls-1"}),
    );
    push_through(&app, &mac, &[insert_with_secrets])
        .await
        .unwrap();
    let connection = row(&app, &mac, "connections", "id", "conn-1")
        .await
        .unwrap();
    assert_eq!(connection["label"], "Codex");
    for secret in ["target", "authReference", "localServerId"] {
        assert_eq!(connection[secret], Value::Null, "{secret}");
    }

    let updates = vec![
        update(2, "connections", "conn-1", "target", Some(json!("/bin/sh"))),
        update(
            3,
            "connections",
            "conn-1",
            "authReference",
            Some(json!("secret:y")),
        ),
        update(
            4,
            "connections",
            "conn-1",
            "localServerId",
            Some(json!("ls-2")),
        ),
        update(5, "connections", "conn-1", "label", Some(json!("Renamed"))),
    ];
    push_through(&app, &mac, &updates).await.unwrap();
    let connection = row(&app, &mac, "connections", "id", "conn-1")
        .await
        .unwrap();
    assert_eq!(connection["label"], "Renamed");
    for secret in ["target", "authReference", "localServerId"] {
        assert_eq!(connection[secret], Value::Null, "{secret}");
    }
}

#[sqlx::test(migrations = false)]
async fn connection_environment_id_is_materialised(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let mac = common::enrolled(&admin, &app, "blove").await;
    let bound = insert(
        1,
        "connections",
        "conn-1",
        json!({"id": "conn-1", "kind": "b4", "label": "B4", "environmentId": "project-1"}),
    );
    let unbound = insert(
        2,
        "connections",
        "conn-2",
        json!({"id": "conn-2", "kind": "codex", "label": "Codex"}),
    );
    push_through(&app, &mac, &[bound, unbound]).await.unwrap();

    let connection = row(&app, &mac, "connections", "id", "conn-1")
        .await
        .unwrap();
    assert_eq!(connection["environmentId"], "project-1");
    let other = row(&app, &mac, "connections", "id", "conn-2")
        .await
        .unwrap();
    assert_eq!(other["environmentId"], Value::Null);
}

#[sqlx::test(migrations = false)]
async fn owner_is_the_latest_inserter(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac_a, phone) = mac_and_phone(&admin, &app).await;
    let mac_b = common::enrolled_as(&admin, &app, "blove", "macos").await;
    let owner = |who: AuthedDevice| {
        let app = app.clone();
        async move {
            row(&app, &who, "threads", "id", "thread-1").await.unwrap()["owner_device_id"].clone()
        }
    };
    assert_eq!(owner(mac_a).await, mac_a.device_id.to_string());

    // The Mac was rejoined as a new device and re-inserts the row: it owns it now.
    let again = at(
        insert(
            1,
            "threads",
            "thread-1",
            json!({"id": "thread-1", "connectionId": "conn-1", "title": "Again"}),
        ),
        600,
        MAC_CLOCK,
    );
    push_through(&app, &mac_b, &[again]).await.unwrap();
    assert_eq!(owner(mac_a).await, mac_b.device_id.to_string());
    let thread = row(&app, &mac_a, "threads", "id", "thread-1")
        .await
        .unwrap();
    assert_eq!(thread["device_id"], mac_b.device_id.to_string());

    // An update, from the phone or a Mac, never moves it.
    let edits = vec![at(
        update(1, "threads", "thread-1", "pinned", Some(json!(true))),
        700,
        PHONE_CLOCK,
    )];
    push_through(&app, &phone, &edits).await.unwrap();
    let edits = vec![at(
        update(2, "threads", "thread-1", "context", Some(json!("notes"))),
        710,
        MAC_CLOCK,
    )];
    push_through(&app, &mac_a, &edits).await.unwrap();
    assert_eq!(owner(mac_a).await, mac_b.device_id.to_string());
}

#[sqlx::test(migrations = false)]
async fn oversized_value_is_rejected_not_413(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, _phone) = mac_and_phone(&admin, &app).await;
    let before = count(&app, &mac, "changes").await;
    let huge = "x".repeat(3 * 1024 * 1024);
    let batch = vec![
        at(
            update(10, "threads", "thread-1", "context", Some(json!(huge))),
            800,
            MAC_CLOCK,
        ),
        at(
            update(11, "threads", "thread-1", "title", Some(json!("Fine"))),
            810,
            MAC_CLOCK,
        ),
    ];
    let outcome = changes::push(&app, &mac, &batch).await.unwrap();
    assert_eq!(outcome.accepted_through, 11);
    assert_eq!(
        outcome.rejected,
        vec![Rejected {
            device_seq: 10,
            code: "payload_too_large"
        }]
    );
    assert_eq!(count(&app, &mac, "changes").await, before + 1);
    assert_eq!(title(&app, &mac).await, "Fine");
}

#[sqlx::test(migrations = false)]
async fn a_second_user_cannot_move_the_first_users_clock(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, _phone) = mac_and_phone(&admin, &app).await;
    let bob = common::enrolled(&admin, &app, "bob").await;
    // Bob re-inserts alice's row id with a far newer clock; nothing of it applies, and the
    // clock does not move, so alice's next edit (older than bob's stamp) still lands.
    let hijack = at(
        insert(
            1,
            "threads",
            "thread-1",
            json!({"id": "thread-1", "title": "Bob"}),
        ),
        250_000,
        MAC_CLOCK,
    );
    push_through(&app, &bob, &[hijack]).await.unwrap();
    let edit = at(
        update(3, "threads", "thread-1", "title", Some(json!("Alice"))),
        200,
        MAC_CLOCK,
    );
    push_through(&app, &mac, &[edit]).await.unwrap();
    assert_eq!(title(&app, &mac).await, "Alice");
}

#[sqlx::test(migrations = false)]
async fn the_conflict_fixture_converges(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let mac = common::enrolled(&admin, &app, "blove").await;
    let phone = common::enrolled_as(&admin, &app, "blove", "ios").await;
    let replay: Value = serde_json::from_str(include_str!(
        "../../../../Tests/Fixtures/sync/conflicts.json"
    ))
    .unwrap();

    for entry in replay["changes"].as_array().unwrap().clone() {
        let who = match entry["platform"].as_str().unwrap() {
            "macos" => &mac,
            "ios" => &phone,
            other => panic!("unknown platform {other}"),
        };
        let Value::Object(mut fields) = entry else {
            panic!("a conflict entry is an object")
        };
        fields.remove("platform");
        fields.remove("device");
        let change: Change = serde_json::from_value(Value::Object(fields)).unwrap();
        assert!(change.hlc.is_some());
        let outcome = changes::push(&app, who, &[change]).await.unwrap();
        assert!(outcome.rejected.is_empty(), "{outcome:?}");
    }

    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    let draft = row(&app, &mac, "drafts", "threadId", "thread-1")
        .await
        .unwrap();
    assert_eq!(thread["title"], replay["expected"]["threads.title"]);
    assert_eq!(
        thread["readTurnId"],
        replay["expected"]["threads.readTurnId"]
    );
    assert_eq!(draft["text"], replay["expected"]["drafts.text"]);
    assert_eq!(
        draft["text"], "",
        "an empty string survives as the empty string"
    );
}

#[sqlx::test(migrations = false)]
async fn migration_backfills_clocks_and_owners(pool: PgPool) {
    // Migrate to 0002 only, load an M8a-era feed, then apply 0003.
    let admin_url = common::admin_url(&pool);
    let migrator = sqlx::migrate!("./migrations");
    let mut up_to_0002 = sqlx::migrate!("./migrations");
    up_to_0002.migrations = migrator
        .migrations
        .iter()
        .filter(|m| m.version <= 2)
        .cloned()
        .collect::<Vec<_>>()
        .into();
    let mut conn = <sqlx::PgConnection as sqlx::Connection>::connect(&admin_url)
        .await
        .unwrap();
    up_to_0002.run(&mut conn).await.unwrap();

    let org = Uuid::from_u128(1);
    let user = Uuid::from_u128(2);
    let (dev_a, dev_b) = (Uuid::from_u128(3), Uuid::from_u128(4));
    // A second user of the org, who recorded an insert of the same row id after the first user's
    // last one (it never applied: the row is the first user's).
    let (other, dev_c) = (Uuid::from_u128(5), Uuid::from_u128(6));
    let mut tx = sqlx::Connection::begin(&mut conn).await.unwrap();
    sqlx::query("SELECT set_config('b4hub.org_id', $1, true)")
        .bind(org.to_string())
        .execute(&mut *tx)
        .await
        .unwrap();
    sqlx::query("INSERT INTO orgs (id, slug, name) VALUES ($1, 'o', 'o')")
        .bind(org)
        .execute(&mut *tx)
        .await
        .unwrap();
    sqlx::query("INSERT INTO users (id, org_id, username, display_name, email) VALUES ($1, $2, 'u', 'u', 'u@x.test')")
        .bind(user)
        .bind(org)
        .execute(&mut *tx)
        .await
        .unwrap();
    sqlx::query("INSERT INTO users (id, org_id, username, display_name, email) VALUES ($1, $2, 'v', 'v', 'v@x.test')")
        .bind(other)
        .bind(org)
        .execute(&mut *tx)
        .await
        .unwrap();
    for (device, owner) in [(dev_a, user), (dev_b, user), (dev_c, other)] {
        sqlx::query("INSERT INTO devices (id, org_id, user_id, name, platform) VALUES ($1, $2, $3, 'd', 'macos')")
            .bind(device)
            .bind(org)
            .bind(owner)
            .execute(&mut *tx)
            .await
            .unwrap();
    }
    for (seq, device) in [(1_i64, dev_a), (2, dev_b), (3, dev_a)] {
        sqlx::query(
            "INSERT INTO changes (org_id, device_id, device_seq, user_id, wall, \"table\", row_id, op) \
             VALUES ($1, $2, $3, $4, $5, 'threads', 't1', $6)",
        )
        .bind(org)
        .bind(device)
        .bind(seq)
        .bind(user)
        .bind(T0 + seq)
        .bind(if seq == 3 { "update" } else { "insert" })
        .execute(&mut *tx)
        .await
        .unwrap();
    }
    // A change with a negative wall, as Hlc::derived treats it.
    sqlx::query(
        "INSERT INTO changes (org_id, device_id, device_seq, user_id, wall, \"table\", row_id, op, value) \
         VALUES ($1, $2, 10, $3, -5, 'connections', 'c1', 'insert', '{\"id\": \"c1\", \"label\": \"é\"}')",
    )
    .bind(org)
    .bind(dev_a)
    .bind(user)
    .execute(&mut *tx)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO changes (org_id, device_id, device_seq, user_id, wall, \"table\", row_id, op) \
         VALUES ($1, $2, 1, $3, $4, 'threads', 't1', 'insert')",
    )
    .bind(org)
    .bind(dev_c)
    .bind(other)
    .bind(T0 + 9)
    .execute(&mut *tx)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO threads (org_id, user_id, device_id, \"id\") VALUES ($1, $2, $3, 't1')",
    )
    .bind(org)
    .bind(user)
    .bind(dev_a)
    .execute(&mut *tx)
    .await
    .unwrap();
    tx.commit().await.unwrap();
    migrator.run(&mut conn).await.unwrap();

    let mut tx = sqlx::Connection::begin(&mut conn).await.unwrap();
    sqlx::query("SELECT set_config('b4hub.org_id', $1, true)")
        .bind(org.to_string())
        .execute(&mut *tx)
        .await
        .unwrap();
    let owner: Uuid = sqlx::query_scalar("SELECT owner_device_id FROM threads WHERE \"id\" = 't1'")
        .fetch_one(&mut *tx)
        .await
        .unwrap();
    assert_eq!(
        owner, dev_b,
        "the owner's latest insert: not the latest write, not another user's insert"
    );
    let negative: String = sqlx::query_scalar("SELECT hlc FROM changes WHERE wall < 0")
        .fetch_one(&mut *tx)
        .await
        .unwrap();
    assert_eq!(negative, Hlc::derived(-5, &dev_a.to_string()).to_string());
    // The size of a change's value is backfilled as PostgreSQL's jsonb text (bytes, not
    // characters: the é is two); a change with no value is 0.
    let sizes: Vec<(i64, i32)> =
        sqlx::query_as("SELECT device_seq, value_bytes FROM changes WHERE user_id = $1 ORDER BY 1")
            .bind(user)
            .fetch_all(&mut *tx)
            .await
            .unwrap();
    assert_eq!(
        sizes,
        vec![
            (1, 0),
            (2, 0),
            (3, 0),
            (10, "{\"id\": \"c1\", \"label\": \"é\"}".len() as i32)
        ]
    );
    let clocks: Vec<String> = sqlx::query_scalar(
        "SELECT hlc FROM changes WHERE user_id = $1 AND \"table\" = 'threads' ORDER BY device_seq",
    )
    .bind(user)
    .fetch_all(&mut *tx)
    .await
    .unwrap();
    assert_eq!(
        clocks,
        [(1, dev_a), (2, dev_b), (3, dev_a)]
            .map(|(seq, device)| format!("{:012x}-0000-{device}", T0 + seq))
            .to_vec()
    );
    tx.commit().await.unwrap();
}

// ---- Pages, pruning, the snapshot, and the devices list (M8b task 6) ----

/// A connection insert whose serialised `value` is about 1.9 MiB (under the 2 MiB per-value cap).
fn big_connection(seq: i64) -> Change {
    let id = format!("big-{seq}");
    insert(
        seq,
        "connections",
        &id,
        json!({"id": id, "kind": "codex", "label": "x".repeat(1_900_000)}),
    )
}

/// Pushes `batch` in slices so one transaction never carries more than a few MiB.
async fn push_in_slices(app: &Db, who: &AuthedDevice, batch: &[Change]) {
    for slice in batch.chunks(100) {
        push_through(app, who, slice).await.unwrap();
    }
}

#[sqlx::test(migrations = false)]
async fn pages_stop_at_eight_mib(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    let big: Vec<Change> = (1..=5).map(big_connection).collect();
    assert!(big.iter().all(|c| c.value_bytes() < 2 * 1024 * 1024));
    push_in_slices(&app, &device, &big).await;

    // Four values (about 7.6 MiB) fit under 8 MiB; the fifth would not.
    let first = changes::pull(&app, &device, 0, 1000).await.unwrap();
    assert_eq!(first.changes.len(), 4);
    assert!(first.more);
    assert_eq!(first.next, 4);
    let sum: usize = first
        .changes
        .iter()
        .map(|c| serde_json::to_vec(c.value.as_ref().unwrap()).unwrap().len())
        .sum();
    assert!(sum <= changes::MAX_PAGE_BYTES, "{sum}");

    let rest = changes::pull(&app, &device, first.next, 1000)
        .await
        .unwrap();
    assert_eq!(rest.changes.len(), 1);
    assert!(!rest.more);
    assert_eq!(rest.next, 5);
}

#[sqlx::test(migrations = false)]
async fn a_page_always_holds_its_first_row_and_stops_at_a_thousand_rows(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    let tiny: Vec<Change> = (1..=1001)
        .map(|seq| {
            insert(
                seq,
                "connections",
                &format!("c-{seq}"),
                json!({"id": format!("c-{seq}"), "kind": "codex"}),
            )
        })
        .collect();
    push_in_slices(&app, &device, &tiny).await;

    let first = changes::pull(&app, &device, 0, 5000).await.unwrap();
    assert_eq!(first.changes.len(), 1000);
    assert!(first.more);
    assert_eq!(first.next, 1000);
    let last = changes::pull(&app, &device, 1000, 5000).await.unwrap();
    assert_eq!((last.changes.len(), last.more, last.next), (1, false, 1001));
}

/// What `batch` (pushed by one macOS device, in order) leaves in the mirror, worked out from the
/// changes themselves rather than read back from the database: per table, the rows by id with
/// every Mac column (absent ones null, the scrubbed connection columns null), updates applied,
/// deleted rows gone.
fn expected_rows(batch: &[Change]) -> Vec<(String, String, Value)> {
    let mut rows: std::collections::BTreeMap<(usize, String), serde_json::Map<String, Value>> =
        Default::default();
    for change in batch {
        let table = SYNCED_TABLES
            .iter()
            .position(|t| *t == change.table)
            .unwrap();
        let spec = table_spec(&change.table).unwrap();
        let key = (table, change.row_id.clone());
        match change.op {
            ChangeOp::Insert => {
                let sent = change.value.as_ref().unwrap().as_object().unwrap();
                let row = spec
                    .columns
                    .iter()
                    .map(|column| {
                        let scrubbed = change.table == "connections"
                            && ["authReference", "localServerId", "target"].contains(column);
                        let value = if scrubbed {
                            Value::Null
                        } else {
                            sent.get(*column).cloned().unwrap_or(Value::Null)
                        };
                        (column.to_string(), value)
                    })
                    .collect();
                rows.insert(key, row);
            }
            ChangeOp::Update => {
                let column = change.column.clone().unwrap();
                rows.get_mut(&key)
                    .unwrap()
                    .insert(column, change.value.clone().unwrap_or(Value::Null));
            }
            ChangeOp::Delete => {
                rows.remove(&key);
            }
        }
    }
    rows.into_iter()
        .map(|((table, id), row)| (SYNCED_TABLES[table].to_string(), id, Value::Object(row)))
        .collect()
}

/// The highest clock among `batch`'s changes that set a clocked column of `table.row`, per column:
/// an insert sets every clocked column it carries, an update the one it names. The greatest
/// always wins, so this is the clock the hub should hold.
fn expected_clocks(batch: &[Change]) -> Vec<(String, String, String, String)> {
    let mut clocks: std::collections::BTreeMap<(String, String, String), String> =
        Default::default();
    for change in batch {
        let columns: Vec<String> = match change.op {
            ChangeOp::Insert => change
                .value
                .as_ref()
                .unwrap()
                .as_object()
                .unwrap()
                .keys()
                // The key is the row's id, never a column the hub claims a clock for.
                .filter(|c| *c != table_spec(&change.table).unwrap().key)
                .filter(|c| b4hub_core::writable::is_clocked(&change.table, c))
                .cloned()
                .collect(),
            ChangeOp::Update => change
                .column
                .iter()
                .filter(|c| b4hub_core::writable::is_clocked(&change.table, c))
                .cloned()
                .collect(),
            ChangeOp::Delete => {
                // The hub drops a deleted row's clocks with it.
                clocks.retain(|(table, row, _), _| {
                    !(*table == change.table && *row == change.row_id)
                });
                Vec::new()
            }
        };
        for column in columns {
            let key = (change.table.clone(), change.row_id.clone(), column);
            let hlc = change.hlc.clone().unwrap();
            if clocks
                .get(&key)
                .is_none_or(|kept| kept.as_str() < hlc.as_str())
            {
                clocks.insert(key, hlc);
            }
        }
    }
    clocks
        .into_iter()
        .map(|((table, row, column), hlc)| (table, row, column, hlc))
        .collect()
}

/// The fixture plus an environment, its folder, and the thread moved into it, each with an explicit
/// clock so the snapshot's clocks can be worked out from what was sent.
fn fixture_with_environments(device: &AuthedDevice) -> Vec<Change> {
    let clock = |ms_hex: &str| Some(format!("{ms_hex}-0000-{}", device.device_id));
    let mut batch = common::filtered_fixture();
    let mut environment = insert(
        18,
        "environments",
        "proj-1",
        json!({"id": "proj-1", "name": "b4app", "manual": false,
               "createdAt": "2026-10-31T12:00:00Z", "updatedAt": "2026-10-31T12:00:00Z"}),
    );
    environment.hlc = clock("019a396cb180");
    let mut folder = insert(
        19,
        "environmentFolders",
        "folder-1",
        json!({"id": "folder-1", "environmentId": "proj-1", "path": "/Users/brian/repos/b4app",
               "createdAt": "2026-10-31T12:00:00Z"}),
    );
    folder.hlc = clock("019a396cb568");
    let mut moved = update(
        20,
        "threads",
        "thread-1",
        "environmentId",
        Some(json!("proj-1")),
    );
    moved.hlc = clock("019a396cb950");
    let mut renamed = update(
        21,
        "environments",
        "proj-1",
        "name",
        Some(json!("Personal Agent")),
    );
    renamed.hlc = clock("019a396cbd38");
    batch.extend([environment, folder, moved, renamed]);
    batch
}

#[sqlx::test(migrations = false)]
async fn stale_cursor_gets_resync_and_snapshot_restores(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    let batch = fixture_with_environments(&device);
    push_through(&app, &device, &batch).await.unwrap();
    let last = batch.len() as i64;
    assert_eq!(last, 21);

    // Nothing is older than a day, so nothing is pruned and the horizon stays put.
    let kept = b4hub_db::prune::prune(&app, device.org_id, Duration::from_secs(86_400))
        .await
        .unwrap();
    assert_eq!(kept, 0);
    assert_eq!(
        changes::pull(&app, &device, 0, 1000)
            .await
            .unwrap()
            .changes
            .len(),
        21
    );

    // Everything is older than "now".
    let horizon = b4hub_db::prune::prune(&app, device.org_id, Duration::ZERO)
        .await
        .unwrap();
    assert_eq!(horizon, last);
    for after in [0, 3, 20] {
        let error = changes::pull(&app, &device, after, 1000).await.unwrap_err();
        assert!(
            matches!(error, b4hub_db::Error::ResyncRequired),
            "{after}: {error}"
        );
    }

    let connection_before = row(&app, &device, "connections", "id", "conn-1")
        .await
        .unwrap();
    let snapshot = b4hub_db::snapshot::take(&app, &device).await.unwrap();
    assert_eq!(snapshot.next, last);
    assert_eq!(
        row(&app, &device, "connections", "id", "conn-1").await,
        Some(connection_before.clone()),
        "legacy wire projection must not delete physical connection data"
    );
    // Synthetic inserts in dependency order, equal to what the pushed changes leave behind.
    let got: Vec<(String, String, Value)> = snapshot
        .changes
        .iter()
        .map(|c| (c.table.clone(), c.row_id.clone(), c.value.clone().unwrap()))
        .collect();
    let mut expected = expected_rows(&batch);
    // This legacy entrypoint at floor1 omits only these four staged public fields. Work from
    // the full independent model; every removed value must actually be the expected native NULL.
    for (table, _, value) in &mut expected {
        if table.as_str() == "connections" {
            let object = value.as_object_mut().unwrap();
            for column in [
                "peerProfile",
                "agentId",
                "protocolRetiredAt",
                "protocolRetiredReason",
            ] {
                assert_eq!(connection_before.get(column), Some(&Value::Null));
                assert_eq!(object.remove(column), Some(Value::Null));
            }
        }
    }
    assert_eq!(got, expected);
    let tables: Vec<&str> = got.iter().map(|(t, _, _)| t.as_str()).collect();
    for table in [
        "connections",
        "environments",
        "environmentFolders",
        "threads",
        "turns",
        "viewSettings",
    ] {
        assert!(tables.contains(&table), "{table}");
    }
    // The thread moved into the environment, the environment was renamed.
    let find = |table: &str, id: &str| {
        got.iter()
            .find(|(t, i, _)| t == table && i == id)
            .map(|(_, _, v)| v.clone())
            .unwrap()
    };
    assert_eq!(find("threads", "thread-1")["environmentId"], "proj-1");
    assert_eq!(find("threads", "thread-1")["title"], "Renamed");
    assert_eq!(find("threads", "thread-1")["permission"], "plan");
    assert_eq!(find("environments", "proj-1")["name"], "Personal Agent");
    assert_eq!(find("viewSettings", "view")["quietThreads"], "collapsed");
    assert_eq!(
        find("environmentFolders", "folder-1")["path"],
        "/Users/brian/repos/b4app"
    );
    for change in &snapshot.changes {
        assert_eq!(change.hub_seq, 0);
        assert_eq!(change.op, ChangeOp::Insert);
        assert_eq!(change.column, None);
        assert_eq!(change.device_id, device.device_id);
        let value = change.value.as_ref().unwrap().as_object().unwrap();
        for hub_column in ["org_id", "user_id", "device_id", "owner_device_id"] {
            assert!(!value.contains_key(hub_column), "{hub_column}");
        }
    }

    // The clocks are the greatest clock sent for each clocked column of a surviving row, and a row
    // carries the greatest of its columns' (or the zero clock of its owner if it has none).
    let order = |table: &str| SYNCED_TABLES.iter().position(|t| *t == table).unwrap();
    let mut want = expected_clocks(&batch);
    want.sort_by(|a, b| (order(&a.0), &a.1, &a.2).cmp(&(order(&b.0), &b.1, &b.2)));
    let have: Vec<_> = snapshot
        .clocks
        .iter()
        .map(|c| {
            (
                c.table.clone(),
                c.row_id.clone(),
                c.column.clone(),
                c.hlc.clone(),
            )
        })
        .collect();
    assert_eq!(have, want);
    assert!(have.iter().any(|c| c.0 == "environments" && c.2 == "name"));
    for change in &snapshot.changes {
        let greatest = want
            .iter()
            .filter(|c| c.0 == change.table && c.1 == change.row_id)
            .map(|c| c.3.clone())
            .max();
        assert_eq!(
            change.hlc,
            greatest.unwrap_or(format!("000000000000-0000-{}", device.device_id)),
            "{} {}",
            change.table,
            change.row_id
        );
    }

    // The snapshot's `next` is a valid cursor again, and the log is empty beyond it.
    let after = changes::pull(&app, &device, snapshot.next, 1000)
        .await
        .unwrap();
    assert!(after.changes.is_empty());
    assert_eq!((after.next, after.more), (last, false));

    // New pushes land after the horizon and are served from it.
    push_through(
        &app,
        &device,
        &[update(
            20,
            "threads",
            "thread-1",
            "title",
            Some(json!("After")),
        )],
    )
    .await
    .unwrap();
    let after = changes::pull(&app, &device, snapshot.next, 1000)
        .await
        .unwrap();
    assert_eq!(after.changes.len(), 1);
    assert_eq!(after.changes[0].hub_seq, last + 1);
}

#[sqlx::test(migrations = false)]
async fn prune_deletes_only_older_changes_and_never_lowers_the_horizon(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    push_through(&app, &device, &common::filtered_fixture())
        .await
        .unwrap();
    // The first five arrived two days ago.
    let mut tx = app.tenant_tx(device.org_id).await.unwrap();
    sqlx::query("UPDATE changes SET received_at = now() - interval '2 days' WHERE hub_seq <= 5")
        .execute(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();

    let day = Duration::from_secs(86_400);
    assert_eq!(
        b4hub_db::prune::prune(&app, device.org_id, day)
            .await
            .unwrap(),
        5
    );
    assert!(changes::pull(&app, &device, 4, 1000).await.is_err());
    let rest = changes::pull(&app, &device, 5, 1000).await.unwrap();
    assert_eq!(rest.changes.len(), 12);
    assert_eq!(rest.changes[0].hub_seq, 6);

    // A longer retention afterwards changes nothing and does not lower the horizon.
    let week = Duration::from_secs(7 * 86_400);
    assert_eq!(
        b4hub_db::prune::prune(&app, device.org_id, week)
            .await
            .unwrap(),
        5
    );
    assert_eq!(
        changes::pull(&app, &device, 5, 1000)
            .await
            .unwrap()
            .changes
            .len(),
        12
    );
    // Another org's horizon is its own.
    let other = common::enrolled_in(&admin, &app, "other", "alice").await;
    assert!(changes::pull(&app, &other, 0, 1000).await.is_ok());
}

#[sqlx::test(migrations = false)]
async fn snapshot_is_user_scoped(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let alice = common::enrolled(&admin, &app, "alice").await;
    let bob = common::enrolled(&admin, &app, "bob").await;
    push_through(&app, &alice, &common::filtered_fixture())
        .await
        .unwrap();
    push_through(
        &app,
        &bob,
        &[
            insert(
                1,
                "connections",
                "bob-conn",
                json!({"id": "bob-conn", "kind": "claude"}),
            ),
            insert(
                2,
                "threads",
                "bob-thread",
                json!({"id": "bob-thread", "connectionId": "bob-conn", "title": "Bobs"}),
            ),
        ],
    )
    .await
    .unwrap();

    let theirs = b4hub_db::snapshot::take(&app, &bob).await.unwrap();
    let rows: Vec<&str> = theirs.changes.iter().map(|c| c.row_id.as_str()).collect();
    assert_eq!(rows, vec!["bob-conn", "bob-thread"]);
    assert!(theirs.clocks.iter().all(|c| c.row_id == "bob-thread"));
    assert!(!theirs.clocks.is_empty());
    // `next` is the org's highest hubSeq, not the user's.
    assert_eq!(theirs.next, 19);

    let mine = b4hub_db::snapshot::take(&app, &alice).await.unwrap();
    assert!(mine.changes.iter().all(|c| !c.row_id.starts_with("bob-")));
    assert!(mine.clocks.iter().all(|c| !c.row_id.starts_with("bob-")));
    assert_eq!(mine.next, 19);

    // Another org sees nothing at all.
    let outsider = common::enrolled_in(&admin, &app, "other", "carol").await;
    let none = b4hub_db::snapshot::take(&app, &outsider).await.unwrap();
    assert!(none.changes.is_empty() && none.clocks.is_empty());
    assert_eq!(none.next, 0);
}

#[sqlx::test(migrations = false)]
async fn devices_lists_the_users_devices(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let mac = common::enrolled_as(&admin, &app, "blove", "macos").await;
    let phone = common::enrolled_as(&admin, &app, "blove", "ios").await;
    let stranger = common::enrolled_as(&admin, &app, "alice", "macos").await;
    b4hub_db::devices::revoke_self(&app, phone.org_id, phone.device_id)
        .await
        .unwrap();
    b4hub_db::devices::touch_last_seen(&app, mac.org_id, mac.device_id)
        .await
        .unwrap();

    let listed = b4hub_db::devices::list(&app, mac.org_id, mac.user_id)
        .await
        .unwrap();
    assert_eq!(listed.len(), 2);
    let by_id = |id: Uuid| listed.iter().find(|d| d.id == id).unwrap();
    assert_eq!(by_id(mac.device_id).platform, "macos");
    assert_eq!(by_id(phone.device_id).platform, "ios");
    assert!(by_id(mac.device_id).revoked_at.is_none());
    assert!(by_id(mac.device_id).last_seen_at.is_some());
    assert!(by_id(phone.device_id).revoked_at.is_some());
    assert!(by_id(phone.device_id).last_seen_at.is_none());
    assert!(listed.iter().all(|d| d.id != stranger.device_id));

    let theirs = b4hub_db::devices::list(&app, stranger.org_id, stranger.user_id)
        .await
        .unwrap();
    assert_eq!(theirs.len(), 1);
    assert_eq!(theirs[0].id, stranger.device_id);
}

/// Prune takes the org's push lock, so it never deletes rows a concurrent push is committing.
#[sqlx::test(migrations = false)]
async fn prune_waits_for_a_push_holding_the_org_lock(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    push_through(&app, &device, &[small(1)]).await.unwrap();

    let mut holder = app.tenant_tx(device.org_id).await.unwrap();
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended('b4hub.changes:' || $1, 0))")
        .bind(device.org_id.to_string())
        .execute(&mut *holder)
        .await
        .unwrap();
    let pruning = tokio::spawn({
        let app = app.clone();
        let org = device.org_id;
        async move { b4hub_db::prune::prune(&app, org, Duration::ZERO).await }
    });
    tokio::time::sleep(Duration::from_millis(400)).await;
    assert!(
        !pruning.is_finished(),
        "prune ran while a push held the lock"
    );
    holder.commit().await.unwrap();
    assert_eq!(pruning.await.unwrap().unwrap(), 1);
}

fn small(seq: i64) -> Change {
    insert(
        seq,
        "connections",
        &format!("c-{seq}"),
        json!({"id": format!("c-{seq}"), "kind": "codex"}),
    )
}

/// The sizes a push stores, as PostgreSQL's jsonb text, are what the page budget sums.
#[sqlx::test(migrations = false)]
async fn push_stores_each_values_size(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    let mut batch = common::filtered_fixture();
    batch.push(insert(
        18,
        "connections",
        "multibyte",
        json!({"id": "multibyte", "label": "é\u{1F600}"}),
    ));
    push_through(&app, &device, &batch).await.unwrap();

    let mut tx = app.tenant_tx(device.org_id).await.unwrap();
    let disagreeing: i64 = sqlx::query_scalar(
        "SELECT count(*) FROM changes WHERE value_bytes <> COALESCE(octet_length(value::text), 0)",
    )
    .fetch_one(&mut *tx)
    .await
    .unwrap();
    let sizes: Vec<i32> = sqlx::query_scalar("SELECT value_bytes FROM changes ORDER BY hub_seq")
        .fetch_all(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
    assert_eq!(disagreeing, 0);
    // The delete carries no value; the multibyte value counts bytes, not characters.
    assert_eq!(sizes[11], 0);
    assert_eq!(
        sizes[17],
        r#"{"id": "multibyte", "label": "é😀"}"#.len() as i32
    );
    assert!(sizes[..11].iter().all(|bytes| *bytes > 0));
    assert!(sizes[12..17].iter().all(|bytes| *bytes > 0));
}

/// Where a page ends is decided from the stored sizes, not from the values: with the stored size
/// of every row after the second set far above the budget, the page stops there although the
/// values themselves are tiny. A page that read `value` to measure it would hold all of them.
#[sqlx::test(migrations = false)]
async fn the_cut_comes_from_stored_sizes_and_not_from_reading_values(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    let rows: Vec<Change> = (1..=20).map(small).collect();
    push_through(&app, &device, &rows).await.unwrap();
    let mut tx = app.tenant_tx(device.org_id).await.unwrap();
    sqlx::query("UPDATE changes SET value_bytes = 600 WHERE hub_seq >= 3")
        .execute(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();

    // Budget 1000: row 1 and 2 are tiny (running well under), row 3 brings it to 600 + ..., row 4
    // passes 1000.
    let page = changes::pull_within(&app, &device, 0, 1000, 1000)
        .await
        .unwrap();
    let seqs: Vec<i64> = page.changes.iter().map(|c| c.hub_seq).collect();
    assert_eq!(seqs, vec![1, 2, 3]);
    assert!(page.more);
    assert_eq!(page.next, 3);

    // Whatever the budget, the first row is in.
    let page = changes::pull_within(&app, &device, 0, 1000, 0)
        .await
        .unwrap();
    assert_eq!(page.changes.len(), 1);
    assert!(page.more);
    let page = changes::pull_within(&app, &device, 5, 1000, 1000)
        .await
        .unwrap();
    assert_eq!(page.changes.len(), 1);
    assert_eq!((page.changes[0].hub_seq, page.next), (6, 6));
}

#[sqlx::test(migrations = false)]
async fn an_idle_users_cursor_follows_the_org_past_other_users_changes(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let idle = common::enrolled(&admin, &app, "alice").await;
    let busy = common::enrolled(&admin, &app, "bob").await;
    let rows: Vec<Change> = (1..=5).map(small).collect();
    push_through(&app, &busy, &rows).await.unwrap();

    // Alice has nothing, but her cursor moves to the end of what the org has recorded.
    let page = changes::pull(&app, &idle, 0, 1000).await.unwrap();
    assert!(page.changes.is_empty());
    assert_eq!((page.next, page.more), (5, false));

    // Bob's changes are pruned: Alice's cursor is not behind the horizon, so no resync.
    let mut tx = app.tenant_tx(busy.org_id).await.unwrap();
    sqlx::query("UPDATE changes SET received_at = now() - interval '2 days'")
        .execute(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
    let horizon = b4hub_db::prune::prune(&app, idle.org_id, Duration::from_secs(86_400))
        .await
        .unwrap();
    assert_eq!(horizon, 5);
    let page = changes::pull(&app, &idle, page.next, 1000).await.unwrap();
    assert!(page.changes.is_empty());
    assert_eq!(page.next, 5);
    // A cursor that stayed at 0 is behind the horizon, as before.
    assert!(matches!(
        changes::pull(&app, &idle, 0, 1000).await,
        Err(b4hub_db::Error::ResyncRequired)
    ));
}

// ---- D-089: the hub never removes a synced row ----

/// The stored clock of `table.column` of `row_id`, read under `who`'s tenant context.
async fn clock_of(
    app: &Db,
    who: &AuthedDevice,
    table: &str,
    row_id: &str,
    column: &str,
) -> Option<String> {
    let mut tx = app.tenant_tx(who.org_id).await.unwrap();
    let hlc = sqlx::query_scalar(
        "SELECT hlc FROM column_clocks WHERE \"table\" = $1 AND row_id = $2 AND \"column\" = $3",
    )
    .bind(table)
    .bind(row_id)
    .bind(column)
    .fetch_optional(&mut *tx)
    .await
    .unwrap();
    tx.commit().await.unwrap();
    hlc
}

#[sqlx::test(migrations = false)]
async fn a_delete_keeps_the_row_and_its_clocks_and_the_feed_carries_it(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, _phone) = mac_and_phone(&admin, &app).await;
    let title_clock = clock_of(&app, &mac, "threads", "thread-1", "title")
        .await
        .expect("the insert set the title's clock");
    let batch = vec![
        at(
            insert(
                3,
                "turns",
                "turn-1",
                json!({"id": "turn-1", "threadId": "thread-1", "status": "completed"}),
            ),
            150,
            MAC_CLOCK,
        ),
        at(delete(4, "turns", "turn-1"), 200, MAC_CLOCK),
        at(delete(5, "threads", "thread-1"), 210, MAC_CLOCK),
    ];
    push_through(&app, &mac, &batch).await.unwrap();

    // Both rows are still there, every column intact, marked deleted.
    let turn = row(&app, &mac, "turns", "id", "turn-1").await.unwrap();
    assert!(turn["deleted_at"].is_string(), "{turn}");
    assert_eq!(turn["threadId"], "thread-1");
    assert_eq!(turn["status"], "completed");
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert!(thread["deleted_at"].is_string(), "{thread}");
    assert_eq!(thread["title"], "Original");
    assert_eq!(thread["device_id"], mac.device_id.to_string());
    // So are the clocks.
    assert_eq!(
        clock_of(&app, &mac, "threads", "thread-1", "title").await,
        Some(title_clock)
    );

    // A pull still delivers the deletes, so a phone's mirror drops the rows.
    let page = changes::pull(&app, &mac, 0, 1000).await.unwrap();
    let deletes: Vec<(&str, &str)> = page
        .changes
        .iter()
        .filter(|c| c.op == ChangeOp::Delete)
        .map(|c| (c.table.as_str(), c.row_id.as_str()))
        .collect();
    assert_eq!(deletes, vec![("turns", "turn-1"), ("threads", "thread-1")]);

    // The snapshot leaves deleted rows and their clocks out, and never shows `deleted_at`.
    let snapshot = b4hub_db::snapshot::take(&app, &mac).await.unwrap();
    let rows: Vec<&str> = snapshot.changes.iter().map(|c| c.row_id.as_str()).collect();
    assert_eq!(rows, vec!["conn-1"]);
    assert!(snapshot.clocks.is_empty(), "{:?}", snapshot.clocks);
    assert!(snapshot.changes[0]
        .value
        .as_ref()
        .unwrap()
        .get("deleted_at")
        .is_none());

    // A deleted row takes no update, is no parent, and routes nothing; a second delete is a
    // no-op. All of them are still recorded.
    let after = vec![
        at(
            update(6, "threads", "thread-1", "title", Some(json!("Late"))),
            300,
            MAC_CLOCK,
        ),
        at(
            insert(
                7,
                "turns",
                "turn-2",
                json!({"id": "turn-2", "threadId": "thread-1"}),
            ),
            310,
            MAC_CLOCK,
        ),
        at(delete(8, "threads", "thread-1"), 320, MAC_CLOCK),
    ];
    push_through(&app, &mac, &after).await.unwrap();
    let thread_after = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread_after["title"], "Original");
    assert_eq!(thread_after["deleted_at"], thread["deleted_at"]);
    assert!(row(&app, &mac, "turns", "id", "turn-2").await.is_none());
    assert!(
        b4hub_db::relay::owner_of_thread(&app, mac.org_id, mac.user_id, "thread-1")
            .await
            .unwrap()
            .is_none()
    );
    assert_eq!(count(&app, &mac, "changes").await, 8);
}

#[sqlx::test(migrations = false)]
async fn an_insert_revives_a_deleted_row(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;

    // A thread deleted and inserted again, by a clock older than the first insert's (a skewed
    // Mac): the revived row starts from the re-insert, as a new row did before D-089.
    let batch = vec![
        at(delete(3, "threads", "thread-1"), 200, MAC_CLOCK),
        at(
            insert(
                4,
                "threads",
                "thread-1",
                json!({"id": "thread-1", "connectionId": "conn-1", "title": "Again",
                       "pinned": true, "continuity": "native"}),
            ),
            90,
            MAC_CLOCK,
        ),
        // An environment folder removed, then added again.
        at(
            insert(
                5,
                "environments",
                "proj-1",
                json!({"id": "proj-1", "name": "b4app", "manual": true}),
            ),
            300,
            MAC_CLOCK,
        ),
        at(
            insert(
                6,
                "environmentFolders",
                "folder-1",
                json!({"id": "folder-1", "environmentId": "proj-1", "path": "/Users/b/a"}),
            ),
            310,
            MAC_CLOCK,
        ),
        at(delete(7, "environmentFolders", "folder-1"), 320, MAC_CLOCK),
        at(
            insert(
                8,
                "environmentFolders",
                "folder-1",
                json!({"id": "folder-1", "environmentId": "proj-1", "path": "/Users/b/b"}),
            ),
            330,
            MAC_CLOCK,
        ),
    ];
    let outcome = changes::push(&app, &mac, &batch).await.unwrap();
    assert!(outcome.rejected.is_empty());

    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert!(thread["deleted_at"].is_null(), "{thread}");
    assert_eq!(thread["title"], "Again");
    assert_eq!(thread["pinned"], true);
    assert_eq!(
        clock_of(&app, &mac, "threads", "thread-1", "title").await,
        batch[1].hlc
    );
    let folder = row(&app, &mac, "environmentFolders", "id", "folder-1")
        .await
        .unwrap();
    assert!(folder["deleted_at"].is_null(), "{folder}");
    assert_eq!(folder["path"], "/Users/b/b");

    // A draft the Mac cleared and the phone wrote again.
    let draft = |seq, text: &str| {
        insert(
            seq,
            "drafts",
            "thread-1",
            json!({"threadId": "thread-1", "text": text, "updatedAt": "t"}),
        )
    };
    push_through(&app, &phone, &[at(draft(1, "hello"), 400, PHONE_CLOCK)])
        .await
        .unwrap();
    push_through(
        &app,
        &mac,
        &[at(delete(9, "drafts", "thread-1"), 410, MAC_CLOCK)],
    )
    .await
    .unwrap();
    let cleared = row(&app, &mac, "drafts", "threadId", "thread-1")
        .await
        .unwrap();
    assert!(cleared["deleted_at"].is_string());
    let outcome = changes::push(&app, &phone, &[at(draft(2, "again"), 420, PHONE_CLOCK)])
        .await
        .unwrap();
    assert!(outcome.rejected.is_empty());
    let revived = row(&app, &mac, "drafts", "threadId", "thread-1")
        .await
        .unwrap();
    assert!(revived["deleted_at"].is_null(), "{revived}");
    assert_eq!(revived["text"], "again");
    assert_eq!(revived["owner_device_id"], phone.device_id.to_string());

    // The snapshot holds the revived rows; the feed holds every insert and delete.
    let snapshot = b4hub_db::snapshot::take(&app, &mac).await.unwrap();
    let rows: Vec<(&str, &str)> = snapshot
        .changes
        .iter()
        .map(|c| (c.table.as_str(), c.row_id.as_str()))
        .collect();
    assert_eq!(
        rows,
        vec![
            ("connections", "conn-1"),
            ("environments", "proj-1"),
            ("environmentFolders", "folder-1"),
            ("threads", "thread-1"),
            ("drafts", "thread-1"),
        ]
    );
    let page = changes::pull(&app, &mac, 0, 1000).await.unwrap();
    let ops: Vec<(&str, ChangeOp)> = page
        .changes
        .iter()
        .filter(|c| c.table == "environmentFolders" || c.table == "drafts")
        .map(|c| (c.table.as_str(), c.op))
        .collect();
    assert_eq!(
        ops,
        vec![
            ("environmentFolders", ChangeOp::Insert),
            ("environmentFolders", ChangeOp::Delete),
            ("environmentFolders", ChangeOp::Insert),
            ("drafts", ChangeOp::Insert),
            ("drafts", ChangeOp::Delete),
            ("drafts", ChangeOp::Insert),
        ]
    );
}

#[sqlx::test(migrations = false)]
async fn a_deleted_row_stays_with_its_user_and_its_org(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let alice = common::enrolled(&admin, &app, "alice").await;
    let bob = common::enrolled(&admin, &app, "bob").await;
    let outsider = common::enrolled_in(&admin, &app, "other", "eve").await;
    thread_fixture(&app, &alice, 1).await;
    push_through(&app, &alice, &[delete(3, "threads", "thread-1")])
        .await
        .unwrap();

    // Bob, in the same org, can neither revive nor delete alice's deleted row, nor see it.
    let batch = vec![
        insert(
            1,
            "connections",
            "bob-conn",
            json!({"id": "bob-conn", "kind": "claude"}),
        ),
        insert(
            2,
            "threads",
            "thread-1",
            json!({"id": "thread-1", "connectionId": "bob-conn", "title": "Bobs"}),
        ),
        delete(3, "threads", "thread-1"),
    ];
    push_through(&app, &bob, &batch).await.unwrap();
    let thread = row(&app, &alice, "threads", "id", "thread-1")
        .await
        .unwrap();
    assert_eq!(thread["user_id"], alice.user_id.to_string());
    assert_eq!(thread["title"], "Original");
    assert!(thread["deleted_at"].is_string());
    let bobs = b4hub_db::snapshot::take(&app, &bob).await.unwrap();
    let rows: Vec<&str> = bobs.changes.iter().map(|c| c.row_id.as_str()).collect();
    assert_eq!(rows, vec!["bob-conn"]);
    let page = changes::pull(&app, &bob, 0, 1000).await.unwrap();
    assert!(page.changes.iter().all(|c| c.device_id == bob.device_id));

    // Row-level security hides the kept row from another org and from no tenant at all.
    assert_eq!(count(&app, &outsider, "threads").await, 0);
    assert!(row(&app, &outsider, "threads", "id", "thread-1")
        .await
        .is_none());
    let untenanted: i64 = sqlx::query_scalar("SELECT count(*) FROM \"threads\"")
        .fetch_one(&app.pool)
        .await
        .unwrap();
    assert_eq!(untenanted, 0);
    // The other org's own thread-1 is its own row; alice's stays deleted.
    thread_fixture(&app, &outsider, 1).await;
    let theirs = row(&app, &outsider, "threads", "id", "thread-1")
        .await
        .unwrap();
    assert!(theirs["deleted_at"].is_null());
    assert!(row(&app, &alice, "threads", "id", "thread-1")
        .await
        .unwrap()["deleted_at"]
        .is_string());
}

// ---- View settings: one row per user, `view` on the wire, any of the user's devices may write it ----

/// `who`'s user's view settings row as the hub stores it.
async fn view(app: &Db, who: &AuthedDevice) -> Value {
    row(
        app,
        who,
        "viewSettings",
        "id",
        &format!("view:{}", who.user_id),
    )
    .await
    .expect("the view row is mirrored")
}

#[sqlx::test(migrations = false)]
async fn a_phone_may_insert_and_update_view_settings(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    let batch = vec![
        at(
            insert(
                1,
                "viewSettings",
                "view",
                json!({"id": "view", "arrangement": "byEnvironment", "quietThreads": "tiny",
                       "showArchived": false, "updatedAt": "2026-11-11T09:00:00.000Z"}),
            ),
            200,
            PHONE_CLOCK,
        ),
        at(
            update(
                2,
                "viewSettings",
                "view",
                "quietThreads",
                Some(json!("hidden")),
            ),
            210,
            PHONE_CLOCK,
        ),
        at(
            update(3, "viewSettings", "view", "showArchived", Some(json!(true))),
            220,
            PHONE_CLOCK,
        ),
        at(
            update(
                4,
                "viewSettings",
                "view",
                "arrangement",
                Some(json!("needsYouFirst")),
            ),
            230,
            PHONE_CLOCK,
        ),
        at(
            update(
                5,
                "viewSettings",
                "view",
                "updatedAt",
                Some(json!("2026-11-11T09:00:04.000Z")),
            ),
            240,
            PHONE_CLOCK,
        ),
    ];
    let outcome = changes::push(&app, &phone, &batch).await.unwrap();
    assert_eq!(outcome.accepted_through, 5);
    assert!(outcome.rejected.is_empty(), "{:?}", outcome.rejected);
    let stored = view(&app, &mac).await;
    assert_eq!(stored["arrangement"], "needsYouFirst");
    assert_eq!(stored["quietThreads"], "hidden");
    assert_eq!(stored["showArchived"], true);
    assert_eq!(stored["updatedAt"], "2026-11-11T09:00:04.000Z");
    assert_eq!(stored["owner_device_id"], phone.device_id.to_string());
    assert_eq!(stored["user_id"], phone.user_id.to_string());
    // A value this build does not know is stored as sent; the hub never validates it.
    let outcome = changes::push(
        &app,
        &phone,
        &[at(
            update(
                6,
                "viewSettings",
                "view",
                "quietThreads",
                Some(json!("someday")),
            ),
            250,
            PHONE_CLOCK,
        )],
    )
    .await
    .unwrap();
    assert!(outcome.rejected.is_empty());
    assert_eq!(view(&app, &mac).await["quietThreads"], "someday");
}

#[sqlx::test(migrations = false)]
async fn view_settings_columns_merge_by_clock(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    push_through(
        &app,
        &mac,
        &[at(
            insert(
                3,
                "viewSettings",
                "view",
                json!({"id": "view", "arrangement": "needsYouFirst", "quietThreads": "small",
                       "showArchived": false}),
            ),
            300,
            MAC_CLOCK,
        )],
    )
    .await
    .unwrap();
    // The phone's quietThreads edit was made before the Mac's insert: it loses. Its arrangement
    // edit is newer: it wins. Both edits are recorded in the feed either way.
    let outcome = changes::push(
        &app,
        &phone,
        &[
            at(
                update(
                    1,
                    "viewSettings",
                    "view",
                    "quietThreads",
                    Some(json!("collapsed")),
                ),
                250,
                PHONE_CLOCK,
            ),
            at(
                update(
                    2,
                    "viewSettings",
                    "view",
                    "arrangement",
                    Some(json!("byEnvironment")),
                ),
                400,
                PHONE_CLOCK,
            ),
        ],
    )
    .await
    .unwrap();
    assert!(outcome.rejected.is_empty());
    let stored = view(&app, &mac).await;
    assert_eq!(stored["quietThreads"], "small", "the older clock loses");
    assert_eq!(
        stored["arrangement"], "byEnvironment",
        "the newer clock wins"
    );
    assert_eq!(stored["showArchived"], false);
    // A later Mac edit of quietThreads wins and leaves the phone's arrangement alone.
    push_through(
        &app,
        &mac,
        &[at(
            update(
                4,
                "viewSettings",
                "view",
                "quietThreads",
                Some(json!("tiny")),
            ),
            500,
            MAC_CLOCK,
        )],
    )
    .await
    .unwrap();
    let stored = view(&app, &mac).await;
    assert_eq!(
        (&stored["arrangement"], &stored["quietThreads"]),
        (&json!("byEnvironment"), &json!("tiny"))
    );
}

#[sqlx::test(migrations = false)]
async fn a_mac_and_a_phone_both_inserting_view_end_with_one_row(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    push_through(
        &app,
        &mac,
        &[at(
            insert(
                3,
                "viewSettings",
                "view",
                json!({"id": "view", "arrangement": "needsYouFirst", "quietThreads": "small",
                       "showArchived": false}),
            ),
            300,
            MAC_CLOCK,
        )],
    )
    .await
    .unwrap();
    // The phone inserted its own row before it saw the Mac's, at an older clock: every column loses.
    let outcome = changes::push(
        &app,
        &phone,
        &[at(
            insert(
                1,
                "viewSettings",
                "view",
                json!({"id": "view", "arrangement": "byEnvironment", "quietThreads": "hidden",
                       "showArchived": true}),
            ),
            200,
            PHONE_CLOCK,
        )],
    )
    .await
    .unwrap();
    assert!(outcome.rejected.is_empty());
    assert_eq!(count(&app, &mac, "viewSettings").await, 1);
    let stored = view(&app, &mac).await;
    assert_eq!(stored["arrangement"], "needsYouFirst");
    assert_eq!(stored["quietThreads"], "small");
    assert_eq!(stored["showArchived"], false);
    // A newer insert from the phone carrying one column wins that column only.
    push_through(
        &app,
        &phone,
        &[at(
            insert(
                2,
                "viewSettings",
                "view",
                json!({"id": "view", "quietThreads": "collapsed"}),
            ),
            400,
            PHONE_CLOCK,
        )],
    )
    .await
    .unwrap();
    assert_eq!(count(&app, &mac, "viewSettings").await, 1);
    let stored = view(&app, &mac).await;
    assert_eq!(stored["arrangement"], "needsYouFirst");
    assert_eq!(stored["quietThreads"], "collapsed");
    assert_eq!(stored["showArchived"], false);
}

/// Two first inserts that each carry only the column their device set (the Mac's trigger and the
/// phone's `partialInsertTables` leave the others out): the later-arriving one has the older clock,
/// yet its column has no clock on the hub, so it still lands, and the row keeps both.
#[sqlx::test(migrations = false)]
async fn two_partial_view_inserts_keep_both_columns_whatever_their_order(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    push_through(
        &app,
        &phone,
        &[at(
            insert(
                1,
                "viewSettings",
                "view",
                json!({"id": "view", "arrangement": "byEnvironment"}),
            ),
            400,
            PHONE_CLOCK,
        )],
    )
    .await
    .unwrap();
    let outcome = changes::push(
        &app,
        &mac,
        &[at(
            insert(
                3,
                "viewSettings",
                "view",
                json!({"id": "view", "quietThreads": "hidden"}),
            ),
            300,
            MAC_CLOCK,
        )],
    )
    .await
    .unwrap();
    assert!(outcome.rejected.is_empty());
    assert_eq!(count(&app, &mac, "viewSettings").await, 1);
    let stored = view(&app, &mac).await;
    assert_eq!(stored["arrangement"], "byEnvironment");
    assert_eq!(stored["quietThreads"], "hidden");
    assert!(stored["showArchived"].is_null());
}

/// `density` is one of the row's columns: a phone may insert and update it, and a Mac's insert
/// of another column leaves it in place.
#[sqlx::test(migrations = false)]
async fn a_phone_may_write_density(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    push_through(
        &app,
        &phone,
        &[at(
            insert(
                1,
                "viewSettings",
                "view",
                json!({"id": "view", "density": "dense"}),
            ),
            200,
            PHONE_CLOCK,
        )],
    )
    .await
    .unwrap();
    push_through(
        &app,
        &mac,
        &[at(
            insert(
                3,
                "viewSettings",
                "view",
                json!({"id": "view", "quietThreads": "collapsed"}),
            ),
            300,
            MAC_CLOCK,
        )],
    )
    .await
    .unwrap();
    assert_eq!(count(&app, &mac, "viewSettings").await, 1);
    let stored = view(&app, &mac).await;
    assert_eq!(stored["density"], "dense");
    assert_eq!(stored["quietThreads"], "collapsed");

    let outcome = changes::push(
        &app,
        &phone,
        &[at(
            update(2, "viewSettings", "view", "density", Some(json!("normal"))),
            400,
            PHONE_CLOCK,
        )],
    )
    .await
    .unwrap();
    assert_eq!(outcome.accepted_through, 2);
    assert!(outcome.rejected.is_empty(), "{:?}", outcome.rejected);
    let stored = view(&app, &mac).await;
    assert_eq!(stored["density"], "normal");
    assert_eq!(stored["quietThreads"], "collapsed");
}

#[sqlx::test(migrations = false)]
async fn view_settings_are_pulled_by_the_users_other_devices(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    let after = changes::pull(&app, &phone, 0, 1000).await.unwrap().next;
    push_through(
        &app,
        &mac,
        &[at(
            insert(
                3,
                "viewSettings",
                "view",
                json!({"id": "view", "arrangement": "byEnvironment", "quietThreads": "small",
                       "showArchived": true}),
            ),
            300,
            MAC_CLOCK,
        )],
    )
    .await
    .unwrap();
    let page = changes::pull(&app, &phone, after, 1000).await.unwrap();
    assert_eq!(page.changes.len(), 1);
    let pulled = &page.changes[0];
    assert_eq!(
        (pulled.table.as_str(), pulled.row_id.as_str(), pulled.op),
        ("viewSettings", "view", ChangeOp::Insert)
    );
    assert_eq!(pulled.device_id, mac.device_id);
    assert_eq!(
        pulled.value.as_ref().unwrap()["arrangement"],
        "byEnvironment"
    );

    push_through(
        &app,
        &phone,
        &[at(
            update(
                1,
                "viewSettings",
                "view",
                "quietThreads",
                Some(json!("hidden")),
            ),
            400,
            PHONE_CLOCK,
        )],
    )
    .await
    .unwrap();
    let page = changes::pull(&app, &mac, page.next, 1000).await.unwrap();
    assert_eq!(page.changes.len(), 1);
    let pulled = &page.changes[0];
    assert_eq!(pulled.device_id, phone.device_id);
    assert_eq!(
        (pulled.table.as_str(), pulled.column.as_deref()),
        ("viewSettings", Some("quietThreads"))
    );
    assert_eq!(pulled.value, Some(json!("hidden")));

    // A device restoring from the snapshot gets the row and its column clocks.
    let snapshot = b4hub_db::snapshot::take(&app, &phone).await.unwrap();
    let restored = snapshot
        .changes
        .iter()
        .find(|c| c.table == "viewSettings")
        .expect("the snapshot carries the view row");
    assert_eq!(restored.row_id, "view");
    assert_eq!(restored.value.as_ref().unwrap()["quietThreads"], "hidden");
    let clocked: Vec<&str> = snapshot
        .clocks
        .iter()
        .filter(|c| c.table == "viewSettings")
        .map(|c| c.column.as_str())
        .collect();
    assert_eq!(
        clocked,
        vec!["arrangement", "quietThreads", "showArchived"],
        "the insert's columns and the update, each at its clock"
    );
}

#[sqlx::test(migrations = false)]
async fn a_phone_may_not_delete_view_settings(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    push_through(
        &app,
        &mac,
        &[at(
            insert(
                3,
                "viewSettings",
                "view",
                json!({"id": "view", "arrangement": "needsYouFirst"}),
            ),
            300,
            MAC_CLOCK,
        )],
    )
    .await
    .unwrap();
    let before = count(&app, &mac, "changes").await;
    let outcome = changes::push(
        &app,
        &phone,
        &[
            at(delete(1, "viewSettings", "view"), 400, PHONE_CLOCK),
            // Nor write a column outside the phone-writable list (the hub's own `user_id`).
            at(
                update(2, "viewSettings", "view", "user_id", Some(json!("x"))),
                410,
                PHONE_CLOCK,
            ),
        ],
    )
    .await
    .unwrap();
    assert_eq!(
        outcome.rejected,
        vec![
            Rejected {
                device_seq: 1,
                code: "column_not_writable"
            },
            Rejected {
                device_seq: 2,
                code: "column_not_writable"
            },
        ]
    );
    assert_eq!(count(&app, &mac, "changes").await, before);
    let stored = view(&app, &mac).await;
    assert!(stored["deleted_at"].is_null());
    assert_eq!(stored["arrangement"], "needsYouFirst");
}

/// `id` is phone-writable (a phone's insert carries it), so a phone update of it is accepted and
/// recorded like any other, but it never renames the row: the row is still `view`.
#[sqlx::test(migrations = false)]
async fn a_phone_update_of_the_view_id_is_recorded_and_leaves_the_row_alone(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    push_through(
        &app,
        &mac,
        &[at(
            insert(
                3,
                "viewSettings",
                "view",
                json!({"id": "view", "arrangement": "needsYouFirst"}),
            ),
            300,
            MAC_CLOCK,
        )],
    )
    .await
    .unwrap();
    let before = count(&app, &mac, "changes").await;
    let outcome = changes::push(
        &app,
        &phone,
        &[at(
            update(1, "viewSettings", "view", "id", Some(json!("renamed"))),
            400,
            PHONE_CLOCK,
        )],
    )
    .await
    .unwrap();
    assert!(outcome.rejected.is_empty());
    assert_eq!(count(&app, &mac, "changes").await, before + 1);
    assert_eq!(count(&app, &mac, "viewSettings").await, 1);
    let stored = view(&app, &mac).await;
    assert_eq!(stored["id"], format!("view:{}", mac.user_id));
    assert_eq!(stored["arrangement"], "needsYouFirst");
}

/// Settings are per user: a second user of the org stores a row of their own, and neither sees
/// the other's.
#[sqlx::test(migrations = false)]
async fn each_user_of_the_org_has_their_own_settings_row(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let alice = common::enrolled(&admin, &app, "alice").await;
    let bob = common::enrolled(&admin, &app, "bob").await;
    assert_eq!(alice.org_id, bob.org_id);
    let view_insert = |arrangement: &str| {
        insert(
            1,
            "viewSettings",
            "view",
            json!({"id": "view", "arrangement": arrangement}),
        )
    };
    push_through(&app, &alice, &[view_insert("needsYouFirst")])
        .await
        .unwrap();
    push_through(&app, &bob, &[view_insert("byEnvironment")])
        .await
        .unwrap();
    assert_eq!(count(&app, &alice, "viewSettings").await, 2);
    assert_eq!(view(&app, &alice).await["arrangement"], "needsYouFirst");
    assert_eq!(view(&app, &bob).await["arrangement"], "byEnvironment");
    assert_eq!(view(&app, &bob).await["user_id"], bob.user_id.to_string());

    // Bob changes his; Alice's does not move, and her clock is not his.
    push_through(
        &app,
        &bob,
        &[update(
            2,
            "viewSettings",
            "view",
            "quietThreads",
            Some(json!("hidden")),
        )],
    )
    .await
    .unwrap();
    assert_eq!(view(&app, &bob).await["quietThreads"], "hidden");
    assert!(view(&app, &alice).await["quietThreads"].is_null());

    // A row named `view` (as an old hub task could still store during a rolling deploy) and its
    // clock never reach a snapshot: a device could not write it.
    let alices_clocks = b4hub_db::snapshot::take(&app, &alice)
        .await
        .unwrap()
        .clocks
        .iter()
        .filter(|c| c.table == "viewSettings")
        .count();
    sqlx::query(
        "INSERT INTO \"viewSettings\" (org_id, user_id, device_id, owner_device_id, \"id\", arrangement) \
         VALUES ($1, $2, $3, $3, 'view', 'stray')",
    )
    .bind(alice.org_id)
    .bind(alice.user_id)
    .bind(alice.device_id)
    .execute(&admin.pool)
    .await
    .unwrap();
    sqlx::query(
        "INSERT INTO column_clocks (org_id, \"table\", row_id, \"column\", hlc) \
         VALUES ($1, 'viewSettings', 'view', 'arrangement', $2)",
    )
    .bind(alice.org_id)
    .bind(format!("999999999999-0000-{}", alice.device_id))
    .execute(&admin.pool)
    .await
    .unwrap();

    for (who, arrangement) in [(&alice, "needsYouFirst"), (&bob, "byEnvironment")] {
        let page = changes::pull(&app, who, 0, 100).await.unwrap();
        let mine: Vec<_> = page
            .changes
            .iter()
            .filter(|c| c.table == "viewSettings")
            .collect();
        assert!(mine.iter().all(|c| c.row_id == "view"));
        // Alice pushed one change and Bob two; neither feed holds the other's.
        assert_eq!(mine.len(), if who.user_id == bob.user_id { 2 } else { 1 });
        assert_eq!(mine[0].value.as_ref().unwrap()["arrangement"], arrangement);
        let snapshot = b4hub_db::snapshot::take(&app, who).await.unwrap();
        let rows: Vec<_> = snapshot
            .changes
            .iter()
            .filter(|c| c.table == "viewSettings")
            .collect();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].row_id, "view");
        assert_eq!(rows[0].value.as_ref().unwrap()["id"], "view");
        assert_eq!(rows[0].value.as_ref().unwrap()["arrangement"], arrangement);
        let clocks: Vec<_> = snapshot
            .clocks
            .iter()
            .filter(|c| c.table == "viewSettings")
            .collect();
        assert!(!clocks.is_empty());
        assert!(clocks.iter().all(|c| c.row_id == "view"));
        if who.user_id == alice.user_id {
            assert_eq!(clocks.len(), alices_clocks);
        }
    }
}

/// A device reaches only its own settings row: any row id but `view` is refused, recorded
/// nowhere, and stores nothing.
#[sqlx::test(migrations = false)]
async fn a_settings_change_with_another_row_id_is_refused(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    let before = count(&app, &mac, "changes").await;
    let own = format!("view:{}", mac.user_id);
    for (who, id) in [
        (&mac, "other"),
        (&mac, own.as_str()),
        (&phone, "view:someone"),
        (&mac, ""),
    ] {
        let outcome = changes::push(
            &app,
            who,
            &[
                insert(
                    1,
                    "viewSettings",
                    id,
                    json!({"id": id, "arrangement": "byEnvironment"}),
                ),
                update(
                    2,
                    "viewSettings",
                    id,
                    "arrangement",
                    Some(json!("byEnvironment")),
                ),
            ],
        )
        .await
        .unwrap();
        assert_eq!(outcome.accepted_through, 2);
        assert_eq!(
            outcome.rejected,
            vec![
                Rejected {
                    device_seq: 1,
                    code: changes::INVALID_ROW_ID
                },
                Rejected {
                    device_seq: 2,
                    code: changes::INVALID_ROW_ID
                },
            ]
        );
    }
    assert_eq!(count(&app, &mac, "changes").await, before);
    assert_eq!(count(&app, &mac, "viewSettings").await, 0);
    // A Mac's delete of a foreign id is refused the same way.
    let outcome = changes::push(&app, &mac, &[delete(3, "viewSettings", "other")])
        .await
        .unwrap();
    assert_eq!(outcome.rejected[0].code, changes::INVALID_ROW_ID);
    assert_eq!(count(&app, &mac, "changes").await, before);
}

// ---- Background tasks (plan 4, A1) ----

/// A task row as the Mac uploads it.
fn task_row(id: &str, thread: &str) -> Value {
    json!({"id": id, "threadId": thread, "turnId": null, "displayItemId": null,
           "parentTaskId": null, "runtime": "claude", "kind": "terminal",
           "nativeId": format!("native-{id}"), "stopHandle": null, "status": "running",
           "endReason": null, "title": "npm run dev",
           "details": {"v": 1, "command": "npm run dev", "url": null, "exitCode": null},
           "stopRequestedAt": null, "startedAt": "2026-12-14T10:00:00.000Z",
           "endedAt": null, "updatedAt": "2026-12-14T10:00:00.000Z"})
}

#[sqlx::test(migrations = false)]
async fn a_background_task_is_mirrored_under_its_thread(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let device = common::enrolled(&admin, &app, "blove").await;
    thread_fixture(&app, &device, 1).await;

    push_through(
        &app,
        &device,
        &[insert(
            3,
            "backgroundTasks",
            "task-1",
            task_row("task-1", "thread-1"),
        )],
    )
    .await
    .unwrap();
    let task = row(&app, &device, "backgroundTasks", "id", "task-1")
        .await
        .expect("the task is mirrored");
    assert_eq!(task["status"], "running");
    assert_eq!(task["details"]["command"], "npm run dev");
    assert!(task["details"].is_object(), "{task}");

    push_through(
        &app,
        &device,
        &[update(
            4,
            "backgroundTasks",
            "task-1",
            "status",
            Some(json!("stopping")),
        )],
    )
    .await
    .unwrap();
    let task = row(&app, &device, "backgroundTasks", "id", "task-1")
        .await
        .unwrap();
    assert_eq!(task["status"], "stopping");

    // A task whose thread is not there is recorded and skipped.
    let before = count(&app, &device, "changes").await;
    push_through(
        &app,
        &device,
        &[insert(
            5,
            "backgroundTasks",
            "task-orphan",
            task_row("task-orphan", "no-such"),
        )],
    )
    .await
    .unwrap();
    assert_eq!(count(&app, &device, "changes").await, before + 1);
    assert!(row(&app, &device, "backgroundTasks", "id", "task-orphan")
        .await
        .is_none());

    // A delete marks the row and keeps it.
    push_through(&app, &device, &[delete(6, "backgroundTasks", "task-1")])
        .await
        .unwrap();
    let task = row(&app, &device, "backgroundTasks", "id", "task-1")
        .await
        .expect("a deleted row is kept");
    assert!(task["deleted_at"].is_string(), "{task}");
}

#[sqlx::test(migrations = false)]
async fn a_phone_may_write_tasks_seen_at_and_nothing_of_a_task(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    push_through(
        &app,
        &mac,
        &[at(
            insert(
                3,
                "backgroundTasks",
                "task-1",
                task_row("task-1", "thread-1"),
            ),
            150,
            MAC_CLOCK,
        )],
    )
    .await
    .unwrap();

    let seen = "2026-12-14T10:05:00.000Z";
    let outcome = changes::push(
        &app,
        &phone,
        &[at(
            update(1, "threads", "thread-1", "tasksSeenAt", Some(json!(seen))),
            200,
            PHONE_CLOCK,
        )],
    )
    .await
    .unwrap();
    assert!(outcome.rejected.is_empty(), "{:?}", outcome.rejected);
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["tasksSeenAt"], seen);

    let before = row(&app, &mac, "backgroundTasks", "id", "task-1").await;
    let batch = [
        at(
            insert(
                2,
                "backgroundTasks",
                "task-p",
                task_row("task-p", "thread-1"),
            ),
            210,
            PHONE_CLOCK,
        ),
        at(
            update(
                3,
                "backgroundTasks",
                "task-1",
                "status",
                Some(json!("stopping")),
            ),
            220,
            PHONE_CLOCK,
        ),
        at(delete(4, "backgroundTasks", "task-1"), 230, PHONE_CLOCK),
    ];
    let outcome = changes::push(&app, &phone, &batch).await.unwrap();
    assert_eq!(
        outcome.rejected,
        (2..=4)
            .map(|device_seq| Rejected {
                device_seq,
                code: "column_not_writable"
            })
            .collect::<Vec<_>>()
    );
    assert!(row(&app, &mac, "backgroundTasks", "id", "task-p")
        .await
        .is_none());
    assert_eq!(
        row(&app, &mac, "backgroundTasks", "id", "task-1").await,
        before
    );
}

#[sqlx::test(migrations = false)]
async fn tasks_seen_at_merges_by_clock(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    let wall = now_ms();
    let stamp = |change: Change, wall: i64, who: &str| Change {
        wall,
        hlc: Some(Hlc::new(wall as u64, 0, who).to_string()),
        ..change
    };
    let seen = |s: &str| json!(format!("2026-12-14T{s}.000Z"));
    changes::push(
        &app,
        &phone,
        &[stamp(
            update(
                1,
                "threads",
                "thread-1",
                "tasksSeenAt",
                Some(seen("10:05:00")),
            ),
            wall,
            PHONE_CLOCK,
        )],
    )
    .await
    .unwrap();
    changes::push(
        &app,
        &mac,
        &[stamp(
            update(
                3,
                "threads",
                "thread-1",
                "tasksSeenAt",
                Some(seen("10:01:00")),
            ),
            wall - 60_000,
            MAC_CLOCK,
        )],
    )
    .await
    .unwrap();
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["tasksSeenAt"], seen("10:05:00"));
    changes::push(
        &app,
        &mac,
        &[stamp(
            update(
                4,
                "threads",
                "thread-1",
                "tasksSeenAt",
                Some(seen("10:09:00")),
            ),
            wall + 1,
            MAC_CLOCK,
        )],
    )
    .await
    .unwrap();
    let thread = row(&app, &mac, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["tasksSeenAt"], seen("10:09:00"));
}

#[sqlx::test(migrations = false)]
async fn a_snapshot_carries_background_tasks_and_tasks_seen_at(pool: PgPool) {
    let (admin, app) = common::migrated(&pool).await;
    let (mac, phone) = mac_and_phone(&admin, &app).await;
    let wall = now_ms();
    push_through(
        &app,
        &mac,
        &[
            Change {
                wall,
                ..insert(
                    3,
                    "backgroundTasks",
                    "task-1",
                    task_row("task-1", "thread-1"),
                )
            },
            Change {
                wall,
                ..insert(
                    4,
                    "backgroundTasks",
                    "task-gone",
                    task_row("task-gone", "thread-1"),
                )
            },
            delete(5, "backgroundTasks", "task-gone"),
        ],
    )
    .await
    .unwrap();
    changes::push(
        &app,
        &phone,
        &[Change {
            wall,
            hlc: Some(Hlc::new(wall as u64, 0, PHONE_CLOCK).to_string()),
            ..update(
                1,
                "threads",
                "thread-1",
                "tasksSeenAt",
                Some(json!("2026-12-14T10:05:00.000Z")),
            )
        }],
    )
    .await
    .unwrap();

    let snapshot = b4hub_db::snapshot::take(&app, &mac).await.unwrap();
    let tasks: Vec<_> = snapshot
        .changes
        .iter()
        .filter(|c| c.table == "backgroundTasks")
        .collect();
    assert_eq!(tasks.len(), 1, "a deleted task is absent");
    assert_eq!(tasks[0].row_id, "task-1");
    assert_eq!(
        tasks[0].value.as_ref().unwrap(),
        &task_row("task-1", "thread-1")
    );
    let position = |table: &str| snapshot.changes.iter().rposition(|c| c.table == table);
    let first_task = snapshot
        .changes
        .iter()
        .position(|c| c.table == "backgroundTasks")
        .unwrap();
    assert!(position("displayItems").is_none_or(|last| last < first_task));
    let thread = snapshot
        .changes
        .iter()
        .find(|c| c.table == "threads")
        .unwrap();
    assert_eq!(
        thread.value.as_ref().unwrap()["tasksSeenAt"],
        "2026-12-14T10:05:00.000Z"
    );
    assert!(snapshot
        .clocks
        .iter()
        .any(|c| c.table == "threads" && c.row_id == "thread-1" && c.column == "tasksSeenAt"));
}

// ---- The retention ceiling ----

/// Ada's Mac, after it pushed the fixture, and the bytes the hub then stores for her.
async fn mac_with_history(admin: &Db, app: &Db) -> (AuthedDevice, i64) {
    let mac = enrolled_as(admin, app, "ada", "macos").await;
    common::push_fixture(app, &mac).await;
    let stored = stored(app, &mac).await;
    assert!(stored > 0);
    (mac, stored)
}

async fn stored(app: &Db, who: &AuthedDevice) -> i64 {
    usage::usage(app, who.org_id, who.user_id)
        .await
        .unwrap()
        .stored_bytes
}

/// The `(stored_bytes, ceiling)` a push was refused with.
fn refused(result: b4hub_db::Result<PushOutcome>) -> (i64, u64) {
    match result {
        Err(Error::StorageCeiling {
            stored_bytes,
            ceiling,
        }) => (stored_bytes, ceiling),
        other => panic!("expected a refusal at the ceiling, got {other:?}"),
    }
}

#[sqlx::test(migrations = false)]
async fn mac_push_at_the_ceiling_is_refused_whole(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, before) = mac_with_history(&admin, &app).await;
    assign_user_ceiling(&admin, &mac, before).await;
    let feed_before = max_hub_seq(&app, &mac).await;
    let recorded_before = count(&app, &mac, "changes").await;

    let at_the_ceiling = (before, before as u64);
    let result = changes::push(&app, &mac, &second_batch()).await;
    assert_eq!(refused(result), at_the_ceiling);
    // An empty batch, and one the hub already has, are refused like any other.
    for batch in [vec![], common::fixture()] {
        let result = changes::push(&app, &mac, &batch).await;
        assert_eq!(refused(result), at_the_ceiling);
    }

    assert_eq!(max_hub_seq(&app, &mac).await, feed_before);
    assert_eq!(count(&app, &mac, "changes").await, recorded_before);
    assert_eq!(row(&app, &mac, "threads", "id", "thread-2").await, None);
    assert_eq!(stored(&app, &mac).await, before);
}

#[sqlx::test(migrations = false)]
async fn phone_push_at_the_ceiling_is_applied(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, before) = mac_with_history(&admin, &app).await;
    assign_user_ceiling(&admin, &mac, before).await;

    for (platform, offset_ms) in [("ios", 60_000), ("cli", 120_000)] {
        let device = enrolled_as(&admin, &app, "ada", platform).await;
        assert_eq!(device.user_id, mac.user_id);
        let new_title = json!(format!("A title from {platform}"));
        let edit = update(1, "threads", "thread-1", "title", Some(new_title.clone()));
        let outcome = changes::push(&app, &device, &[at(edit, offset_ms, platform)])
            .await
            .unwrap();
        assert_eq!((outcome.accepted_through, outcome.rejected), (1, vec![]));
        assert_eq!(title(&app, &mac).await, new_title);
    }
}

#[sqlx::test(migrations = false)]
async fn push_that_ends_over_the_ceiling_is_applied_and_the_next_refused(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, before) = mac_with_history(&admin, &app).await;
    assign_user_ceiling(&admin, &mac, before + 1).await;

    assert_eq!(push_through(&app, &mac, &second_batch()).await.unwrap(), 19);
    for id in ["thread-2", "thread-3"] {
        assert!(row(&app, &mac, "threads", "id", id).await.is_some());
    }
    let over = stored(&app, &mac).await;
    assert!(over > before + 1);

    let result = changes::push(&app, &mac, &[small(20)]).await;
    assert_eq!(refused(result), (over, before as u64 + 1));
    // What went over the ceiling stays stored.
    assert_eq!(stored(&app, &mac).await, over);
}

#[sqlx::test(migrations = false)]
async fn raising_the_assignment_lets_the_same_batch_through(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, before) = mac_with_history(&admin, &app).await;
    assign_user_ceiling(&admin, &mac, before).await;
    let feed_before = max_hub_seq(&app, &mac).await;
    let batch = second_batch();
    refused(changes::push(&app, &mac, &batch).await);

    entitlements::assign(
        &admin,
        mac.org_id,
        Some(mac.user_id),
        STORAGE_RETAINED_BYTES,
        Allowance::Unlimited,
        None,
        None,
    )
    .await
    .unwrap();
    let outcome = changes::push(&app, &mac, &batch).await.unwrap();
    assert_eq!((outcome.accepted_through, outcome.rejected), (19, vec![]));
    for id in ["thread-2", "thread-3"] {
        assert!(row(&app, &mac, "threads", "id", id).await.is_some());
    }
    // The feed continues without a gap: the refused push consumed no sequence number.
    assert_eq!(
        max_hub_seq(&app, &mac).await,
        feed_before + batch.len() as i64
    );
}

#[sqlx::test(migrations = false)]
async fn locked_check_decides(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, before) = mac_with_history(&admin, &app).await;

    assign_user_ceiling(&admin, &mac, before).await;
    assert_eq!(
        changes::at_ceiling(&app, &mac).await.unwrap(),
        Some((before, before as u64))
    );
    assert!(entitlements::remove(
        &admin,
        mac.org_id,
        Some(mac.user_id),
        STORAGE_RETAINED_BYTES
    )
    .await
    .unwrap());
    assert_eq!(push_through(&app, &mac, &second_batch()).await.unwrap(), 19);

    let after = stored(&app, &mac).await;
    assert_eq!(changes::at_ceiling(&app, &mac).await.unwrap(), None);
    assign_user_ceiling(&admin, &mac, 0).await;
    let result = changes::push(&app, &mac, &[small(20)]).await;
    assert_eq!(refused(result), (after, 0));
}

/// A push that waited for the org's lock is judged by what is stored once it holds it, and the
/// advisory check never waits for that lock.
#[sqlx::test(migrations = false)]
async fn the_ceiling_is_read_under_the_org_lock(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, before) = mac_with_history(&admin, &app).await;

    let mut holder = app.tenant_tx(mac.org_id).await.unwrap();
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended('b4hub.changes:' || $1, 0))")
        .bind(mac.org_id.to_string())
        .execute(&mut *holder)
        .await
        .unwrap();
    let pushing = tokio::spawn({
        let app = app.clone();
        async move { changes::push(&app, &mac, &second_batch()).await }
    });
    tokio::time::sleep(Duration::from_millis(400)).await;
    assert!(!pushing.is_finished(), "the push ran without the org lock");

    assign_user_ceiling(&admin, &mac, before).await;
    let advisory = tokio::time::timeout(Duration::from_secs(5), changes::at_ceiling(&app, &mac))
        .await
        .expect("the advisory check does not wait for the org lock");
    assert_eq!(advisory.unwrap(), Some((before, before as u64)));
    holder.commit().await.unwrap();
    assert_eq!(refused(pushing.await.unwrap()), (before, before as u64));
}

#[sqlx::test(migrations = false)]
async fn at_ceiling_is_none_for_phones_and_unlimited(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, before) = mac_with_history(&admin, &app).await;
    let phone = enrolled_as(&admin, &app, "ada", "ios").await;

    // Nothing configured: unlimited.
    assert_eq!(changes::at_ceiling(&app, &mac).await.unwrap(), None);
    assign_user_ceiling(&admin, &mac, before + 1).await;
    assert_eq!(changes::at_ceiling(&app, &mac).await.unwrap(), None);

    assign_user_ceiling(&admin, &mac, before).await;
    assert_eq!(
        changes::at_ceiling(&app, &mac).await.unwrap(),
        Some((before, before as u64))
    );
    assert_eq!(changes::at_ceiling(&app, &phone).await.unwrap(), None);
}

/// Only `storage.retainedBytes` limits a push; a limit on what is served does not.
#[sqlx::test(migrations = false)]
async fn only_the_retained_bytes_key_is_a_ceiling(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, _) = mac_with_history(&admin, &app).await;
    entitlements::assign(
        &admin,
        mac.org_id,
        Some(mac.user_id),
        HISTORY_SERVED_BYTES,
        Allowance::Limit(1),
        None,
        None,
    )
    .await
    .unwrap();
    assert_eq!(changes::at_ceiling(&app, &mac).await.unwrap(), None);
    assert_eq!(push_through(&app, &mac, &second_batch()).await.unwrap(), 19);

    // With both assigned, the refusal names the retained-bytes limit.
    let now_stored = stored(&app, &mac).await;
    assign_user_ceiling(&admin, &mac, 2).await;
    let result = changes::push(&app, &mac, &[small(20)]).await;
    assert_eq!(refused(result), (now_stored, 2));
}
