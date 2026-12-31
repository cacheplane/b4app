//! Each thread's last activity and transcript size (`thread_window`): what the trigger and the
//! push path record, and the backfill, against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use b4hub_core::change::Change;
use b4hub_db::accounts::{self, Deletion, DeviceSpec, Identity, Principal, SealedAppleTokens};
use b4hub_db::devices::{self, AuthedDevice, Platform};
use b4hub_db::window::{self, ThreadNumbers};
use b4hub_db::{changes, Db};
use common::{delete, enrolled, enrolled_in, insert, migrated, update};
use serde_json::{json, Value};
use sqlx::PgPool;

/// `12:<minute>` on the day every test here happens.
fn at(minute: u32) -> String {
    format!("2026-12-30T12:{minute:02}:00Z")
}

/// Pushes `batch`, none of which may be refused outright.
async fn push(app: &Db, who: &AuthedDevice, batch: &[Change]) {
    let outcome = changes::push(app, who, batch).await.unwrap();
    assert!(outcome.rejected.is_empty(), "{:?}", outcome.rejected);
}

/// A connection and the thread `id` on it, created at 12:00, as changes `seq` and `seq + 1`.
fn thread(seq: i64, id: &str) -> [Change; 2] {
    [
        insert(seq, "connections", "conn-1", json!({"id": "conn-1"})),
        insert(
            seq + 1,
            "threads",
            id,
            json!({
                "id": id, "connectionId": "conn-1", "title": "Original",
                "createdAt": at(0), "updatedAt": at(0),
            }),
        ),
    ]
}

fn item(seq: i64, id: &str, thread: &str, payload: Value) -> Change {
    insert(
        seq,
        "displayItems",
        id,
        json!({"id": id, "threadId": thread, "payload": payload}),
    )
}

async fn numbers(db: &Db, who: &AuthedDevice) -> Vec<ThreadNumbers> {
    window::numbers(db, who.org_id, who.user_id).await.unwrap()
}

/// The numbers of the thread `id`, which must have a row.
async fn of(db: &Db, who: &AuthedDevice, id: &str) -> ThreadNumbers {
    numbers(db, who)
        .await
        .into_iter()
        .find(|n| n.thread_id == id)
        .unwrap_or_else(|| panic!("{id} has no row"))
}

/// The size of the item `id`, as the hub measures it.
async fn item_bytes(admin: &Db, id: &str) -> i64 {
    sqlx::query_scalar(
        "SELECT b4hub_row_bytes(to_jsonb(d)) FROM \"displayItems\" d WHERE \"id\" = $1",
    )
    .bind(id)
    .fetch_one(&admin.pool)
    .await
    .unwrap()
}

#[sqlx::test(migrations = false)]
async fn an_item_moves_its_threads_bytes(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let bytes = || async { of(&app, &d, "thread-1").await.transcript_bytes };
    push(&app, &d, &thread(1, "thread-1")).await;
    push(&app, &d, &[item(3, "item-1", "thread-1", json!("short"))]).await;
    let short = item_bytes(&admin, "item-1").await;
    assert!(short > 0);
    assert_eq!(bytes().await, short);

    let longer = json!("rather longer than it was");
    push(
        &app,
        &d,
        &[update(4, "displayItems", "item-1", "payload", Some(longer))],
    )
    .await;
    let long = item_bytes(&admin, "item-1").await;
    assert!(long > short);
    assert_eq!(bytes().await, long);

    // The row stays, marked deleted, and no longer counts; inserting it again revives it.
    push(&app, &d, &[delete(5, "displayItems", "item-1")]).await;
    assert_eq!(bytes().await, 0);
    push(&app, &d, &[item(6, "item-1", "thread-1", json!("back"))]).await;
    assert_eq!(bytes().await, item_bytes(&admin, "item-1").await);
}

#[sqlx::test(migrations = false)]
async fn an_item_that_changes_thread_takes_its_bytes_along(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &thread(1, "thread-1")).await;
    push(&app, &d, &thread(3, "thread-2")).await;
    push(&app, &d, &[item(5, "item-1", "thread-1", json!("text"))]).await;
    let before = item_bytes(&admin, "item-1").await;

    // The two ids are as long as each other, so the row's own size does not change.
    let moved = update(
        6,
        "displayItems",
        "item-1",
        "threadId",
        Some(json!("thread-2")),
    );
    push(&app, &d, &[moved]).await;
    assert_eq!(item_bytes(&admin, "item-1").await, before);
    assert_eq!(of(&app, &d, "thread-1").await.transcript_bytes, 0);
    assert_eq!(of(&app, &d, "thread-2").await.transcript_bytes, before);
}

#[sqlx::test(migrations = false)]
async fn a_thread_with_no_items_has_a_row_of_zero(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &thread(1, "thread-1")).await;
    assert_eq!(
        numbers(&app, &d).await,
        [ThreadNumbers {
            thread_id: "thread-1".into(),
            last_activity: at(0),
            transcript_bytes: 0,
            served: true,
        }]
    );
}

#[sqlx::test(migrations = false)]
async fn activity_is_the_mirrors(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let activity = || async { of(&app, &d, "thread-1").await.last_activity };
    let turn = |seq, id: &str, created, updated| {
        insert(
            seq,
            "turns",
            id,
            json!({
                "id": id, "threadId": "thread-1",
                "createdAt": at(created), "updatedAt": at(updated),
            }),
        )
    };
    push(&app, &d, &thread(1, "thread-1")).await;
    push(&app, &d, &[turn(3, "turn-a", 1, 9)]).await;
    assert_eq!(activity().await, at(9));
    // The latest turn is the one created last, though the other was updated after it.
    push(&app, &d, &[turn(4, "turn-b", 2, 3)]).await;
    assert_eq!(activity().await, at(3));
    let request = json!({
        "id": "request-1", "threadId": "thread-1", "createdAt": at(4), "updatedAt": at(5),
    });
    push(
        &app,
        &d,
        &[insert(5, "runtimeRequests", "request-1", request)],
    )
    .await;
    assert_eq!(activity().await, at(5));

    // Renaming and pinning are not activity, though they move the thread's own `updatedAt`.
    push(
        &app,
        &d,
        &[
            update(6, "threads", "thread-1", "title", Some(json!("Renamed"))),
            update(7, "threads", "thread-1", "pinned", Some(json!(true))),
            update(8, "threads", "thread-1", "updatedAt", Some(json!(at(30)))),
        ],
    )
    .await;
    assert_eq!(activity().await, at(5));

    // An update or a delete names only its row, not the thread.
    push(
        &app,
        &d,
        &[update(
            9,
            "turns",
            "turn-b",
            "updatedAt",
            Some(json!(at(7))),
        )],
    )
    .await;
    assert_eq!(activity().await, at(7));
    let requested = update(
        10,
        "runtimeRequests",
        "request-1",
        "updatedAt",
        Some(json!(at(8))),
    );
    push(&app, &d, &[requested]).await;
    assert_eq!(activity().await, at(8));
    // A deleted row is gone from the mirror, so it is not activity here either.
    push(&app, &d, &[delete(11, "runtimeRequests", "request-1")]).await;
    assert_eq!(activity().await, at(7));
    push(&app, &d, &[delete(12, "turns", "turn-b")]).await;
    assert_eq!(activity().await, at(9));
}

#[sqlx::test(migrations = false)]
async fn a_write_with_no_tenant_changes_nothing(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &thread(1, "thread-1")).await;
    push(&app, &d, &[item(3, "item-1", "thread-1", json!("short"))]).await;
    let before = numbers(&app, &d).await;
    let size = item_bytes(&admin, "item-1").await;

    let updated = sqlx::query("UPDATE \"displayItems\" SET \"payload\" = '\"much longer text\"'")
        .execute(&admin.pool)
        .await
        .unwrap()
        .rows_affected();
    assert_eq!(updated, 1);
    // The write did change the item's size, so unchanged numbers mean it was not counted.
    assert_ne!(item_bytes(&admin, "item-1").await, size);
    assert_eq!(numbers(&app, &d).await, before);
}

#[sqlx::test(migrations = false)]
async fn backfill_matches_a_recount(pool: PgPool) {
    let (admin, app, d) = common::migrated_through_then_pushed(&pool, 27).await;
    // Beside the bare rows already there (a thread marked deleted, with nothing in it): a thread
    // with two turns, two requests and two items, one of each kind but the turns deleted, and a
    // thread with one turn only. Written directly, because today's push needs the new table.
    let mut tx = admin.pool.begin().await.unwrap();
    for (table, columns, rows) in [
        (
            "threads",
            "\"id\", \"createdAt\"",
            "('busy', '2026-12-30T12:00:00Z'), ('quiet', '2026-12-30T12:01:00Z')",
        ),
        (
            "turns",
            "\"id\", \"threadId\", \"createdAt\", \"updatedAt\"",
            "('a', 'busy', '2026-12-30T12:01:00Z', '2026-12-30T12:09:00Z'), \
             ('b', 'busy', '2026-12-30T12:02:00Z', '2026-12-30T12:03:00Z'), \
             ('c', 'quiet', '2026-12-30T12:02:00Z', '2026-12-30T12:04:00Z')",
        ),
        (
            "runtimeRequests",
            "\"id\", \"threadId\", \"updatedAt\", deleted_at",
            "('kept', 'busy', '2026-12-30T12:05:00Z', NULL::timestamptz), \
             ('gone', 'busy', '2026-12-30T12:20:00Z', now())",
        ),
        (
            "displayItems",
            "\"id\", \"threadId\", \"payload\", deleted_at",
            "('one', 'busy', '\"text\"'::jsonb, NULL::timestamptz), \
             ('two', 'busy', '\"more text\"'::jsonb, NULL), \
             ('gone', 'busy', '\"deleted\"'::jsonb, now())",
        ),
    ] {
        sqlx::query(&format!(
            "INSERT INTO \"{table}\" (org_id, user_id, device_id, owner_device_id, {columns}) \
             SELECT $1, $2, $3, $3, v.* FROM (VALUES {rows}) v"
        ))
        .bind(d.org_id)
        .bind(d.user_id)
        .bind(d.device_id)
        .execute(&mut *tx)
        .await
        .unwrap();
    }
    tx.commit().await.unwrap();

    common::migrate_to_latest(&pool).await;

    let transcript = item_bytes(&admin, "one").await + item_bytes(&admin, "two").await;
    let expected = |thread: &str, activity: String, bytes| ThreadNumbers {
        thread_id: thread.into(),
        last_activity: activity,
        transcript_bytes: bytes,
        served: true,
    };
    assert_eq!(
        numbers(&app, &d).await,
        [
            expected(&format!("bare-{}", d.user_id), String::new(), 0),
            expected("busy", at(5), transcript),
            expected("quiet", at(4), 0),
        ]
    );
    let unforced: Vec<String> = sqlx::query_scalar(
        "SELECT relname::text FROM pg_class WHERE relnamespace = 'public'::regnamespace \
         AND relkind = 'r' AND relrowsecurity AND NOT relforcerowsecurity",
    )
    .fetch_all(&admin.pool)
    .await
    .unwrap();
    assert!(unforced.is_empty(), "{unforced:?}");
}

#[sqlx::test(migrations = false)]
async fn another_org_cannot_see_or_write_the_window(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let mine = enrolled(&admin, &app, "ada").await;
    let theirs = enrolled_in(&admin, &app, "elsewhere", "bob").await;
    push(&app, &mine, &thread(1, "thread-1")).await;
    let before = numbers(&app, &mine).await;
    assert_eq!(before.len(), 1);
    // The owner here bypasses row-level security, so the query must name the org itself.
    for db in [&app, &admin] {
        assert!(numbers(db, &theirs).await.is_empty());
        assert!(window::numbers(db, theirs.org_id, mine.user_id)
            .await
            .unwrap()
            .is_empty());
    }

    let mut tx = app.tenant_tx(theirs.org_id).await.unwrap();
    let touched = sqlx::query("UPDATE thread_window SET transcript_bytes = 9 WHERE org_id = $1")
        .bind(mine.org_id)
        .execute(&mut *tx)
        .await
        .unwrap()
        .rows_affected();
    assert_eq!(touched, 0);
    let error = sqlx::query(
        "INSERT INTO thread_window (org_id, user_id, thread_id) VALUES ($1, $2, 'thread-2')",
    )
    .bind(mine.org_id)
    .bind(mine.user_id)
    .execute(&mut *tx)
    .await
    .unwrap_err();
    assert!(
        error.to_string().contains("row-level security policy"),
        "{error}"
    );
    drop(tx);
    // Without a tenant there is nothing to see.
    let untenanted: i64 = sqlx::query_scalar("SELECT count(*) FROM thread_window")
        .fetch_one(&app.pool)
        .await
        .unwrap();
    assert_eq!(untenanted, 0);

    // The same thread id in another org is a row of its own.
    push(&app, &theirs, &thread(1, "thread-1")).await;
    push(
        &app,
        &theirs,
        &[item(3, "item-1", "thread-1", json!("text"))],
    )
    .await;
    assert!(of(&app, &theirs, "thread-1").await.transcript_bytes > 0);
    assert_eq!(numbers(&app, &mine).await, before);
}

#[sqlx::test(migrations = false)]
async fn deleting_the_org_removes_it(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let kept = enrolled(&admin, &app, "ada").await;
    push(&app, &kept, &thread(1, "thread-1")).await;
    let created = accounts::create_personal(
        &app,
        Identity::Passkey {
            credential_id: b"doomed".to_vec(),
            passkey_json: json!({}),
            user_handle: b"doomed".to_vec(),
            name: "passkey".into(),
        },
        DeviceSpec {
            name: "Mac".into(),
            platform: Platform::Macos,
        },
    )
    .await
    .unwrap();
    let doomed = devices::authenticate(&app, &created.token)
        .await
        .unwrap()
        .unwrap();
    push(&app, &doomed, &thread(1, "thread-1")).await;
    assert_eq!(
        common::count_rows_any_tenant(&admin, "thread_window").await,
        2
    );

    let deletion =
        accounts::delete_user(&app, Principal::from(doomed), &SealedAppleTokens(vec![])).await;
    assert_eq!(deletion.unwrap(), Deletion::Deleted);
    assert_eq!(
        common::count_rows_any_tenant(&admin, "thread_window").await,
        1
    );
    assert_eq!(numbers(&app, &kept).await.len(), 1);
}
