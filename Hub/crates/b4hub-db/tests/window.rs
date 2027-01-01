//! Each thread's last activity and transcript size (`thread_window`): what the trigger and the
//! push path record, the first recompute after the migration, and which threads are then served, against a real PostgreSQL.
//! Run with `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::time::Duration;

use b4hub_core::change::{
    Change, Page, StoredChange, TranscriptPage, WindowEntry, MAX_PAGE_BYTES, MAX_PULL_LIMIT,
};
use b4hub_core::entitlements::{Allowance, HISTORY_SERVED_BYTES, HISTORY_SERVED_DAYS};
use b4hub_core::protocol::ClientProtocol;
use b4hub_core::window::cutoff;
use b4hub_db::accounts::{self, Deletion, DeviceSpec, Identity, Principal, SealedAppleTokens};
use b4hub_db::devices::{self, AuthedDevice, Platform};
use b4hub_db::window::{self, Recomputed, ThreadNumbers, Transition, WindowDrift};
use b4hub_db::{changes, entitlements, orgs, snapshot, Db, Error};
use common::{delete, enrolled, enrolled_as, enrolled_in, insert, migrated, update};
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

/// The migration measures nothing. Until the first recompute a thread's size is only what was
/// written since, and afterwards it is exact and stays so.
#[sqlx::test(migrations = false)]
async fn the_first_recompute_fills_what_the_migration_left(pool: PgPool) {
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
    assert!(numbers(&app, &d).await.is_empty());

    // Items stored before the migration are deleted, shrunk and moved, on threads with no row and
    // then on ones with a size of nothing: no size goes below zero.
    let stored = item_bytes(&admin, "two").await;
    let quiet = json!("quiet");
    for change in [
        delete(1, "displayItems", "one"),
        update(2, "displayItems", "two", "payload", Some(json!("less"))),
        update(3, "displayItems", "two", "threadId", Some(quiet)),
        update(4, "displayItems", "two", "threadId", Some(json!("busy"))),
        delete(5, "displayItems", "two"),
        item(6, "one", "busy", json!("text")),
        item(7, "two", "busy", json!("more text")),
    ] {
        push(&app, &d, &[change]).await;
        for thread in numbers(&app, &d).await {
            assert!(thread.transcript_bytes >= 0, "{thread:?}");
        }
    }
    assert_eq!(item_bytes(&admin, "two").await, stored);
    sqlx::query("DELETE FROM thread_window WHERE thread_id = 'quiet'")
        .execute(&admin.pool)
        .await
        .unwrap();
    let recomputed = window::recompute(&app, d.org_id, now()).await.unwrap();
    assert!(recomputed.transitions.is_empty());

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
    // Nothing is left to correct, and the trigger keeps an exact size exact.
    push(&app, &d, &[delete(8, "displayItems", "one")]).await;
    assert_eq!(
        of(&app, &d, "busy").await.transcript_bytes,
        item_bytes(&admin, "two").await
    );
    assert_eq!(
        window::recompute(&app, d.org_id, now()).await.unwrap(),
        Recomputed::default()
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

// ---- Which threads are served ----

/// Now, in Unix seconds. A push decides by the real clock, so the tests that push against a limit
/// of days date their rows from it.
fn now() -> i64 {
    let elapsed = std::time::SystemTime::now().duration_since(std::time::UNIX_EPOCH);
    i64::try_from(elapsed.unwrap().as_secs()).unwrap()
}

/// The thread `id`, on a connection of its own, last active `days` before `now` and holding one
/// item, as changes `seq` to
/// `seq + 2`.
fn aged(seq: i64, id: &str, now: i64, days: u64) -> Vec<Change> {
    let created = cutoff(now, days);
    let connection = format!("conn-{id}");
    let row = json!({"id": id, "connectionId": connection, "createdAt": created});
    vec![
        insert(seq, "connections", &connection, json!({"id": connection})),
        insert(seq + 1, "threads", id, row),
        item(seq + 2, &format!("item-{id}"), id, json!("text")),
    ]
}

async fn assign(admin: &Db, who: &AuthedDevice, key: &str, value: i64) {
    let value = Allowance::from_stored(Some(value));
    entitlements::assign(admin, who.org_id, Some(who.user_id), key, value, None, None)
        .await
        .unwrap();
}

async fn decide(app: &Db, who: &AuthedDevice, now: i64) -> Vec<Transition> {
    let mut tx = app.tenant_tx(who.org_id).await.unwrap();
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended('b4hub.changes:' || $1, 0))")
        .bind(who.org_id.to_string())
        .execute(&mut *tx)
        .await
        .unwrap();
    let transitions = window::decide(&mut tx, who.org_id, who.user_id, now)
        .await
        .unwrap();
    tx.commit().await.unwrap();
    transitions
}

fn to(thread: &str, served: bool) -> Transition {
    Transition {
        thread_id: thread.into(),
        served,
    }
}

/// Every thread of the user as `(id, served, changed_seq)`, by id.
async fn states(admin: &Db, who: &AuthedDevice) -> Vec<(String, bool, Option<i64>)> {
    sqlx::query_as(
        "SELECT thread_id, served, changed_seq FROM thread_window \
         WHERE org_id = $1 AND user_id = $2 ORDER BY thread_id COLLATE \"C\"",
    )
    .bind(who.org_id)
    .bind(who.user_id)
    .fetch_all(&admin.pool)
    .await
    .unwrap()
}

/// Whether the thread `id` is served, and the sequence of its last change of state.
async fn state(admin: &Db, who: &AuthedDevice, id: &str) -> (bool, Option<i64>) {
    states(admin, who)
        .await
        .into_iter()
        .find(|(thread, _, _)| thread == id)
        .map(|(_, served, seq)| (served, seq))
        .unwrap_or_else(|| panic!("{id} has no row"))
}

/// Overwrites one column of the thread's row, as the superuser.
async fn overwrite(admin: &Db, who: &AuthedDevice, id: &str, assignment: &str) {
    let changed = sqlx::query(&format!(
        "UPDATE thread_window SET {assignment} WHERE org_id = $1 AND thread_id = $2"
    ))
    .bind(who.org_id)
    .bind(id)
    .execute(&admin.pool)
    .await
    .unwrap();
    assert_eq!(changed.rows_affected(), 1);
}

#[sqlx::test(migrations = false)]
async fn an_item_fills_in_an_unknown_activity(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &thread(1, "thread-1")).await;
    for change in [
        item(3, "item-1", "thread-1", json!("text")),
        // Neither of these names the thread.
        update(4, "displayItems", "item-1", "payload", Some(json!("more"))),
        delete(5, "displayItems", "item-1"),
    ] {
        overwrite(&admin, &d, "thread-1", "last_activity = ''").await;
        push(&app, &d, &[change]).await;
        assert_eq!(of(&app, &d, "thread-1").await.last_activity, at(0));
    }
}

#[sqlx::test(migrations = false)]
async fn nothing_set_stamps_nothing(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let now = now();
    push(&app, &d, &aged(1, "old", now, 4_000)).await;
    push(&app, &d, &aged(4, "new", now, 0)).await;
    // Not even a deleted thread: with no limit nothing differs from a hub without the window.
    push(&app, &d, &aged(7, "deleted", now, 0)).await;
    push(&app, &d, &[delete(10, "threads", "deleted")]).await;
    assert_eq!(
        states(&admin, &d).await,
        ["deleted", "new", "old"].map(|id| (id.to_string(), true, None))
    );
}

#[sqlx::test(migrations = false)]
async fn a_push_over_the_budget_withholds_the_tail(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let now = now();
    push(&app, &d, &aged(1, "a", now, 3)).await;
    let size = of(&app, &d, "a").await.transcript_bytes;
    assign(&admin, &d, HISTORY_SERVED_BYTES, size * 5 / 2).await;

    let mut batch = aged(4, "b", now, 2);
    batch.extend(aged(7, "c", now, 1));
    push(&app, &d, &batch).await;
    let (served, seq) = state(&admin, &d, "a").await;
    assert!(!served);
    assert!(seq.unwrap() > common::max_hub_seq(&app, &d).await);
    assert_eq!(state(&admin, &d, "b").await, (true, None));
    assert_eq!(state(&admin, &d, "c").await, (true, None));
    // The sequence is the feed's own, so the next change comes after the stamp.
    push(&app, &d, &[item(10, "item-2", "c", json!("text"))]).await;
    assert!(common::max_hub_seq(&app, &d).await > seq.unwrap());
}

#[sqlx::test(migrations = false)]
async fn activity_on_an_older_thread_restores_it_in_that_push(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let now = now();
    push(&app, &d, &aged(1, "thread-1", now, 40)).await;
    assign(&admin, &d, HISTORY_SERVED_DAYS, 30).await;
    assert_eq!(decide(&app, &d, now).await, [to("thread-1", false)]);
    let (served, withheld_at) = state(&admin, &d, "thread-1").await;
    assert!(!served);

    let today = cutoff(now, 0);
    let turn = json!({
        "id": "turn-1", "threadId": "thread-1", "createdAt": today, "updatedAt": today,
    });
    push(&app, &d, &[insert(4, "turns", "turn-1", turn)]).await;
    let (served, restored_at) = state(&admin, &d, "thread-1").await;
    assert!(served);
    assert!(restored_at > withheld_at);
    assert!(restored_at.unwrap() > common::max_hub_seq(&app, &d).await);
}

#[sqlx::test(migrations = false)]
async fn a_pin_from_the_phone_restores_when_it_fits_and_not_when_it_does_not(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let mac = enrolled(&admin, &app, "ada").await;
    let phone = enrolled_as(&admin, &app, "ada", "ios").await;
    let now = now();
    push(&app, &mac, &aged(1, "small", now, 40)).await;
    push(&app, &mac, &aged(4, "large", now, 40)).await;
    let more = item(7, "item-2", "large", json!("x".repeat(4_000)));
    push(&app, &mac, &[more]).await;
    let size = of(&app, &mac, "small").await.transcript_bytes;
    assign(&admin, &mac, HISTORY_SERVED_DAYS, 30).await;
    assign(&admin, &mac, HISTORY_SERVED_BYTES, size * 2).await;
    assert_eq!(
        decide(&app, &mac, now).await,
        [to("large", false), to("small", false)]
    );
    let large = state(&admin, &mac, "large").await;

    let pin = |seq, id| update(seq, "threads", id, "pinned", Some(json!(true)));
    push(&app, &phone, &[pin(1, "small")]).await;
    assert!(state(&admin, &mac, "small").await.0);
    push(&app, &phone, &[pin(2, "large")]).await;
    assert_eq!(state(&admin, &mac, "large").await, large);
    assert!(state(&admin, &mac, "small").await.0);
}

#[sqlx::test(migrations = false)]
async fn a_user_deleted_thread_is_withheld(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let now = now();
    assign(&admin, &d, HISTORY_SERVED_DAYS, 30).await;
    push(&app, &d, &aged(1, "by-user", now, 0)).await;
    push(&app, &d, &aged(4, "by-hub", now, 0)).await;
    push(&app, &d, &aged(7, "kept", now, 0)).await;
    assert!(states(&admin, &d)
        .await
        .iter()
        .all(|(_, served, _)| *served));

    let deleted_at = Some(json!(cutoff(now, 0)));
    push(
        &app,
        &d,
        &[
            update(10, "threads", "by-user", "userDeletedAt", deleted_at),
            delete(11, "threads", "by-hub"),
        ],
    )
    .await;
    assert!(!state(&admin, &d, "by-user").await.0);
    assert!(!state(&admin, &d, "by-hub").await.0);
    assert_eq!(state(&admin, &d, "kept").await, (true, None));
}

#[sqlx::test(migrations = false)]
async fn removing_the_assignment_restores_everything_on_the_next_decide(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let now = now();
    push(&app, &d, &aged(1, "old", now, 40)).await;
    push(&app, &d, &aged(4, "new", now, 0)).await;
    push(&app, &d, &aged(7, "deleted", now, 0)).await;
    push(&app, &d, &[delete(10, "threads", "deleted")]).await;
    assign(&admin, &d, HISTORY_SERVED_DAYS, 30).await;
    assert_eq!(
        decide(&app, &d, now).await,
        [to("deleted", false), to("old", false)]
    );
    let withheld_at = state(&admin, &d, "old").await.1;

    entitlements::remove(&admin, d.org_id, Some(d.user_id), HISTORY_SERVED_DAYS)
        .await
        .unwrap();
    // The deleted one too, or it would stay withheld from an account that has no limit.
    assert_eq!(
        decide(&app, &d, now).await,
        [to("deleted", true), to("old", true)]
    );
    assert!(state(&admin, &d, "old").await.1 > withheld_at);
    assert_eq!(state(&admin, &d, "new").await, (true, None));
    assert!(decide(&app, &d, now).await.is_empty());
}

#[sqlx::test(migrations = false)]
async fn decide_is_quiet_when_nothing_changes(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let now = now();
    for (seq, id, days) in [(1, "a", 40), (4, "b", 2), (7, "c", 1)] {
        push(&app, &d, &aged(seq, id, now, days)).await;
    }
    let size = of(&app, &d, "a").await.transcript_bytes;
    assign(&admin, &d, HISTORY_SERVED_DAYS, 30).await;
    assign(&admin, &d, HISTORY_SERVED_BYTES, size * 3 / 2).await;
    assert_eq!(
        decide(&app, &d, now).await,
        [to("a", false), to("b", false)]
    );
    let before = states(&admin, &d).await;
    assert!(decide(&app, &d, now).await.is_empty());
    assert_eq!(states(&admin, &d).await, before);
}

#[sqlx::test(migrations = false)]
async fn unknown_activity_counts_as_recent(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let now = now();
    push(&app, &d, &aged(1, "known", now, 40)).await;
    push(&app, &d, &aged(4, "unknown", now, 40)).await;
    // As the trigger leaves a thread that no push on this release has refreshed.
    overwrite(&admin, &d, "unknown", "last_activity = ''").await;
    assign(&admin, &d, HISTORY_SERVED_DAYS, 0).await;
    assert_eq!(decide(&app, &d, now).await, [to("known", false)]);
    assert_eq!(state(&admin, &d, "unknown").await, (true, None));
}

#[sqlx::test(migrations = false)]
async fn recompute_corrects_and_reports_bytes(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let now = now();
    push(&app, &d, &aged(1, "a", now, 1)).await;
    push(&app, &d, &aged(4, "b", now, 1)).await;
    push(&app, &d, &[item(7, "gone", "a", json!("deleted"))]).await;
    push(&app, &d, &[delete(8, "displayItems", "gone")]).await;
    let right = numbers(&app, &d).await;
    assert_eq!(
        window::recompute(&app, d.org_id, now).await.unwrap(),
        Recomputed::default()
    );

    overwrite(&admin, &d, "a", "transcript_bytes = -7").await;
    overwrite(&admin, &d, "b", "last_activity = ''").await;
    assert_eq!(
        window::recompute(&app, d.org_id, now).await.unwrap().drift,
        [WindowDrift {
            user_id: d.user_id,
            thread_id: "a".into(),
            recorded_bytes: -7,
            actual_bytes: right[0].transcript_bytes,
        }]
    );
    assert_eq!(numbers(&app, &d).await, right);
    assert_eq!(
        window::recompute(&app, d.org_id, now).await.unwrap(),
        Recomputed::default()
    );
}

/// As the hub's own role, which runs the daily pass, with nothing to correct.
#[sqlx::test(migrations = false)]
async fn recompute_marks_its_org_measured(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let one = enrolled_in(&admin, &app, "one", "ada").await;
    let two = enrolled_in(&admin, &app, "two", "grace").await;
    // As the migration left the orgs that existed.
    sqlx::query("UPDATE orgs SET window_recomputed_at = NULL")
        .execute(&admin.pool)
        .await
        .unwrap();
    assert_eq!(orgs::unmeasured(&admin).await.unwrap(), ["one", "two"]);
    assert!(!orgs::is_measured(&admin, one.org_id).await.unwrap());

    assert_eq!(
        window::recompute(&app, one.org_id, now()).await.unwrap(),
        Recomputed::default()
    );
    assert!(orgs::is_measured(&admin, one.org_id).await.unwrap());
    assert!(!orgs::is_measured(&admin, two.org_id).await.unwrap());
    assert_eq!(orgs::unmeasured(&admin).await.unwrap(), ["two"]);
}

/// The hub's own pass: an org recomputed within the time given is left alone, and one recomputed
/// longer ago, or never measured, is recomputed.
#[sqlx::test(migrations = false)]
async fn a_recompute_if_stale_leaves_a_fresh_org_alone(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &aged(1, "a", now(), 1)).await;
    overwrite(&admin, &d, "a", "transcript_bytes = 7").await;
    let hour = Duration::from_secs(3600);
    let age = async |sql: &str| {
        sqlx::query(&format!("UPDATE orgs SET window_recomputed_at = {sql}"))
            .execute(&admin.pool)
            .await
            .unwrap();
    };

    // A new org starts measured, just now: nothing is read, so the wrong size stays.
    assert!(window::recompute_if_stale(&app, d.org_id, now(), hour)
        .await
        .unwrap()
        .is_none());

    age("now() - interval '2 hours'").await;
    let stale = window::recompute_if_stale(&app, d.org_id, now(), hour)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(stale.drift.len(), 1);
    assert_eq!(stale.drift[0].recorded_bytes, 7);
    // Which made it fresh again.
    assert!(window::recompute_if_stale(&app, d.org_id, now(), hour)
        .await
        .unwrap()
        .is_none());

    age("NULL").await;
    let unmeasured = window::recompute_if_stale(&app, d.org_id, now(), hour).await;
    assert_eq!(unmeasured.unwrap(), Some(Recomputed::default()));
    assert!(orgs::is_measured(&admin, d.org_id).await.unwrap());
}

/// The drift is found before the size it is corrected to is refused, so the failure is a late one.
#[sqlx::test(migrations = false)]
async fn a_recompute_that_fails_leaves_its_org_unmeasured(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &aged(1, "a", now(), 1)).await;
    overwrite(&admin, &d, "a", "transcript_bytes = -7").await;
    for statement in [
        "UPDATE orgs SET window_recomputed_at = NULL",
        "ALTER TABLE thread_window ADD CONSTRAINT refuse CHECK (transcript_bytes IN (-7, 0))",
    ] {
        sqlx::query(statement).execute(&admin.pool).await.unwrap();
    }
    assert!(window::recompute(&app, d.org_id, now()).await.is_err());
    assert!(!orgs::is_measured(&admin, d.org_id).await.unwrap());
}

#[sqlx::test(migrations = false)]
async fn recompute_creates_a_missing_row(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let now = now();
    push(&app, &d, &aged(1, "thread-1", now, 1)).await;
    let right = numbers(&app, &d).await;
    sqlx::query("DELETE FROM thread_window")
        .execute(&admin.pool)
        .await
        .unwrap();
    // Without a row the thread is not decided, whatever the limit.
    assign(&admin, &d, HISTORY_SERVED_BYTES, 0).await;
    assert!(decide(&app, &d, now).await.is_empty());
    entitlements::remove(&admin, d.org_id, Some(d.user_id), HISTORY_SERVED_BYTES)
        .await
        .unwrap();

    let drift = window::recompute(&app, d.org_id, now).await.unwrap().drift;
    assert_eq!(drift.len(), 1);
    assert_eq!(drift[0].recorded_bytes, 0);
    assert_eq!(numbers(&app, &d).await, right);
}

#[sqlx::test(migrations = false)]
async fn recompute_ages_a_thread_out(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = enrolled(&admin, &app, "ada").await;
    let bob = enrolled(&admin, &app, "bob").await;
    let now = now();
    for (who, id) in [(&ada, "adas"), (&bob, "bobs")] {
        assign(&admin, who, HISTORY_SERVED_DAYS, 30).await;
        push(&app, who, &aged(1, id, now, 0)).await;
    }
    let later = |days: i64| now + days * 86_400;
    window::recompute(&app, ada.org_id, later(30))
        .await
        .unwrap();
    assert_eq!(state(&admin, &ada, "adas").await, (true, None));
    let recomputed = window::recompute(&app, ada.org_id, later(31))
        .await
        .unwrap();
    let mut left = [(ada.user_id, "adas"), (bob.user_id, "bobs")].map(|(user, id)| {
        let thread_id = id.to_string();
        (
            user,
            Transition {
                thread_id,
                served: false,
            },
        )
    });
    left.sort_by_key(|(user, _)| *user);
    assert_eq!(recomputed.transitions, left);
    assert!(recomputed.drift.is_empty());
    // Every user of the org is decided.
    assert!(!state(&admin, &ada, "adas").await.0);
    assert!(!state(&admin, &bob, "bobs").await.0);
}

// ---- What pulls and snapshots leave out ----

/// A turn of `thread`, as old as the thread [`aged`] makes, so it is not new activity.
fn aged_turn(seq: i64, id: &str, thread: &str, now: i64, days: u64) -> Change {
    let at = cutoff(now, days);
    let row = json!({"id": id, "threadId": thread, "createdAt": at, "updatedAt": at});
    insert(seq, "turns", id, row)
}

/// A user with a limit of 30 days and two threads, each with a turn and an item: `new`, and `old`,
/// which is withheld. Returns the Mac that pushed them and the time they are dated from.
async fn one_withheld(admin: &Db, app: &Db) -> (AuthedDevice, i64) {
    let mac = enrolled(admin, app, "ada").await;
    let now = now();
    let mut batch = aged(1, "old", now, 40);
    batch.push(aged_turn(4, "turn-old", "old", now, 40));
    batch.extend(aged(5, "new", now, 1));
    batch.push(aged_turn(8, "turn-new", "new", now, 1));
    push(app, &mac, &batch).await;
    assign(admin, &mac, HISTORY_SERVED_DAYS, 30).await;
    assert_eq!(decide(app, &mac, now).await, [to("old", false)]);
    (mac, now)
}

async fn pull(app: &Db, who: &AuthedDevice, after: i64) -> Page {
    changes::pull(app, who, after, 1000).await.unwrap()
}

/// The row ids of the changes of `table`, in order.
fn ids<'a>(changes: &'a [StoredChange], table: &str) -> Vec<&'a str> {
    changes
        .iter()
        .filter(|change| change.table == table)
        .map(|change| change.row_id.as_str())
        .collect()
}

fn entry(thread: &str, served: bool, has_transcript: bool) -> WindowEntry {
    WindowEntry {
        thread_id: thread.into(),
        served,
        has_transcript,
    }
}

#[sqlx::test(migrations = false)]
async fn a_withheld_threads_items_are_left_out_of_a_pull(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, _) = one_withheld(&admin, &app).await;
    // An update and a delete do not name the thread, and are left out all the same.
    push(
        &app,
        &mac,
        &[
            update(9, "displayItems", "item-old", "payload", Some(json!("x"))),
            item(10, "gone-old", "old", json!("text")),
            delete(11, "displayItems", "gone-old"),
            item(12, "gone-new", "new", json!("text")),
            delete(13, "displayItems", "gone-new"),
        ],
    )
    .await;
    let phone = enrolled_as(&admin, &app, "ada", "ios").await;
    let page = pull(&app, &phone, 0).await;
    assert_eq!(
        ids(&page.changes, "displayItems"),
        ["item-new", "gone-new", "gone-new"]
    );
    assert_eq!(ids(&page.changes, "threads"), ["old", "new"]);
    assert_eq!(ids(&page.changes, "turns"), ["turn-old", "turn-new"]);
    assert!(!page.more);
}

#[sqlx::test(migrations = false)]
async fn a_mac_is_filtered_the_same_way(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, _) = one_withheld(&admin, &app).await;
    let phone = enrolled_as(&admin, &app, "ada", "ios").await;
    let page = pull(&app, &mac, 0).await;
    assert_eq!(ids(&page.changes, "displayItems"), ["item-new"]);
    assert_eq!(page, pull(&app, &phone, 0).await);
    assert_eq!(
        snapshot::take(&app, &mac).await.unwrap(),
        snapshot::take(&app, &phone).await.unwrap()
    );
}

#[sqlx::test(migrations = false)]
async fn a_thread_with_no_row_is_served(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, _) = one_withheld(&admin, &app).await;
    sqlx::query("DELETE FROM thread_window")
        .execute(&admin.pool)
        .await
        .unwrap();
    let page = pull(&app, &mac, 0).await;
    assert_eq!(ids(&page.changes, "displayItems"), ["item-old", "item-new"]);
    assert!(page.window.is_empty());
    let whole = snapshot::take(&app, &mac).await.unwrap();
    assert_eq!(
        ids(&whole.changes, "displayItems"),
        ["item-new", "item-old"]
    );
    assert!(whole.window.is_empty());
}

#[sqlx::test(migrations = false)]
async fn the_pull_carries_the_state_change(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, now) = one_withheld(&admin, &app).await;
    // A thread nothing was ever said in is withheld too, and says so.
    let created = cutoff(now, 40);
    let empty = json!({"id": "empty", "connectionId": "conn-old", "createdAt": created});
    push(&app, &mac, &[insert(9, "threads", "empty", empty)]).await;
    let phone = enrolled_as(&admin, &app, "ada", "ios").await;

    let page = pull(&app, &phone, 0).await;
    assert_eq!(
        page.window,
        [entry("empty", false, false), entry("old", false, true)]
    );
    assert_eq!(
        serde_json::to_value(&page).unwrap()["window"][1],
        json!({"threadId": "old", "served": false, "hasTranscript": true})
    );
    let after = pull(&app, &phone, page.next).await;
    assert!(after.changes.is_empty() && after.window.is_empty() && !after.more);
    assert_eq!(after.next, page.next);

    // Another user of the org hears nothing of it.
    let bob = enrolled(&admin, &app, "bob").await;
    assert!(pull(&app, &bob, 0).await.window.is_empty());
    assert!(snapshot::take(&app, &bob).await.unwrap().window.is_empty());
}

/// The thread `empty` with no items, last active 40 days before `now`, withheld by the push that
/// carries it: as [`one_withheld`]'s Mac pushes it, as change 9.
async fn withheld_without_items(app: &Db, mac: &AuthedDevice, now: i64) {
    let row = json!({"id": "empty", "connectionId": "conn-old", "createdAt": cutoff(now, 40)});
    push(app, mac, &[insert(9, "threads", "empty", row)]).await;
}

#[sqlx::test(migrations = false)]
async fn a_withheld_threads_first_and_last_items_are_reported(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, now) = one_withheld(&admin, &app).await;
    withheld_without_items(&app, &mac, now).await;
    let first = pull(&app, &mac, 0).await;
    assert!(first.window.contains(&entry("empty", false, false)));

    // The items come in a later push than the row.
    push(&app, &mac, &[item(10, "one", "empty", json!("text"))]).await;
    let stamp = state(&admin, &mac, "empty").await.1.unwrap();
    assert!(stamp > common::max_hub_seq(&app, &mac).await);
    let second = pull(&app, &mac, first.next).await;
    assert_eq!(second.window, [entry("empty", false, true)]);
    assert!(second.changes.is_empty());

    // More of a transcript that is known of says nothing new.
    push(&app, &mac, &[item(11, "two", "empty", json!("text"))]).await;
    push(&app, &mac, &[delete(12, "displayItems", "one")]).await;
    assert_eq!(state(&admin, &mac, "empty").await, (false, Some(stamp)));
    let third = pull(&app, &mac, second.next).await;
    assert!(third.window.is_empty());

    push(&app, &mac, &[delete(13, "displayItems", "two")]).await;
    let fourth = pull(&app, &mac, third.next).await;
    assert_eq!(fourth.window, [entry("empty", false, false)]);

    // One that comes and goes in the same push changed nothing.
    let stamp = state(&admin, &mac, "empty").await;
    let batch = [
        item(14, "three", "empty", json!("text")),
        delete(15, "displayItems", "three"),
    ];
    push(&app, &mac, &batch).await;
    assert_eq!(state(&admin, &mac, "empty").await, stamp);
}

#[sqlx::test(migrations = false)]
async fn a_size_corrected_across_zero_is_reported(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, now) = one_withheld(&admin, &app).await;
    withheld_without_items(&app, &mac, now).await;
    let cursor = pull(&app, &mac, 0).await.next;
    // As a write with no tenant leaves it: the trigger counts nothing.
    sqlx::query(
        "INSERT INTO \"displayItems\" \
             (org_id, user_id, device_id, owner_device_id, \"id\", \"threadId\") \
         VALUES ($1, $2, $3, $3, 'one', 'empty')",
    )
    .bind(mac.org_id)
    .bind(mac.user_id)
    .bind(mac.device_id)
    .execute(&admin.pool)
    .await
    .unwrap();

    let recomputed = window::recompute(&app, mac.org_id, now).await.unwrap();
    assert_eq!(recomputed.drift.len(), 1);
    // It neither began nor stopped being served.
    assert!(recomputed.transitions.is_empty());
    let page = pull(&app, &mac, cursor).await;
    assert_eq!(page.window, [entry("empty", false, true)]);

    // A correction that does not cross zero is not news to a device.
    let before = state(&admin, &mac, "empty").await;
    overwrite(&admin, &mac, "empty", "transcript_bytes = 7").await;
    let recomputed = window::recompute(&app, mac.org_id, now).await.unwrap();
    assert_eq!(recomputed.drift.len(), 1);
    assert_eq!(state(&admin, &mac, "empty").await, before);
}

#[sqlx::test(migrations = false)]
async fn a_restored_thread_is_reported_available(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, now) = one_withheld(&admin, &app).await;
    let phone = enrolled_as(&admin, &app, "ada", "ios").await;
    let cursor = pull(&app, &phone, 0).await.next;

    push(&app, &mac, &[aged_turn(9, "turn-2", "old", now, 0)]).await;
    let page = pull(&app, &phone, cursor).await;
    assert_eq!(page.window, [entry("old", true, true)]);
    assert_eq!(ids(&page.changes, "turns"), ["turn-2"]);

    // A snapshot already holds the transcript, so neither it nor a pull after it reports the
    // thread again.
    let whole = snapshot::take(&app, &phone).await.unwrap();
    assert_eq!(
        ids(&whole.changes, "displayItems"),
        ["item-new", "item-old"]
    );
    assert!(whole.window.is_empty());
    assert!(pull(&app, &phone, whole.next).await.window.is_empty());
}

#[sqlx::test(migrations = false)]
async fn removing_the_limit_reports_every_withheld_thread_available(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, now) = one_withheld(&admin, &app).await;
    let cursor = pull(&app, &mac, 0).await.next;
    entitlements::remove(&admin, mac.org_id, Some(mac.user_id), HISTORY_SERVED_DAYS)
        .await
        .unwrap();
    decide(&app, &mac, now).await;
    assert_eq!(
        pull(&app, &mac, cursor).await.window,
        [entry("old", true, true)]
    );
}

#[sqlx::test(migrations = false)]
async fn a_page_that_filters_to_nothing_still_advances(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, _) = one_withheld(&admin, &app).await;
    let start = pull(&app, &mac, 0).await.next;
    push(
        &app,
        &mac,
        &[
            item(9, "more-1", "old", json!("text")),
            item(10, "more-2", "old", json!("text")),
            item(11, "more-3", "new", json!("text")),
        ],
    )
    .await;
    let phone = enrolled_as(&admin, &app, "ada", "ios").await;

    let page = changes::pull(&app, &phone, start, 2).await.unwrap();
    assert!(page.changes.is_empty() && page.window.is_empty());
    assert!(page.more);
    assert_eq!(page.next, common::max_hub_seq(&app, &mac).await - 1);
    let rest = changes::pull(&app, &phone, page.next, 2).await.unwrap();
    assert_eq!(ids(&rest.changes, "displayItems"), ["more-3"]);
    assert!(!rest.more);

    // A page that loses only its last change passes that one too.
    let page = changes::pull(&app, &phone, 0, 3).await.unwrap();
    assert_eq!(ids(&page.changes, "threads"), ["old"]);
    assert!(page.more);
    assert!(page.next > page.changes.last().unwrap().hub_seq);
}

#[sqlx::test(migrations = false)]
async fn a_state_change_waits_for_the_page_that_reaches_it(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, _) = one_withheld(&admin, &app).await;
    push(&app, &mac, &[item(9, "item-2", "new", json!("text"))]).await;
    let stamp = state(&admin, &mac, "old").await.1.unwrap();

    let first = changes::pull(&app, &mac, 0, 4).await.unwrap();
    assert!(first.more && first.next < stamp);
    assert!(first.window.is_empty());
    let rest = pull(&app, &mac, first.next).await;
    assert_eq!(rest.window, [entry("old", false, true)]);
}

#[sqlx::test(migrations = false)]
async fn next_covers_a_state_change_newer_than_every_change(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let now = now();
    assign(&admin, &d, HISTORY_SERVED_DAYS, 30).await;
    push(&app, &d, &aged(1, "thread-1", now, 0)).await;
    let newest = common::max_hub_seq(&app, &d).await;
    assert!(pull(&app, &d, newest).await.window.is_empty());

    window::recompute(&app, d.org_id, now + 31 * 86_400)
        .await
        .unwrap();
    let stamp = state(&admin, &d, "thread-1").await.1.unwrap();
    assert!(stamp > newest);
    let page = pull(&app, &d, newest).await;
    assert!(page.changes.is_empty() && !page.more);
    assert_eq!(page.window, [entry("thread-1", false, true)]);
    assert!(page.next >= stamp);
    let after = pull(&app, &d, page.next).await;
    assert!(after.changes.is_empty() && after.window.is_empty());
}

#[sqlx::test(migrations = false)]
async fn the_snapshot_leaves_out_withheld_transcripts_and_lists_them(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, now) = one_withheld(&admin, &app).await;
    push(&app, &mac, &aged(9, "older", now, 50)).await;
    let phone = enrolled_as(&admin, &app, "ada", "ios").await;
    let whole = snapshot::take(&app, &phone).await.unwrap();
    assert_eq!(ids(&whole.changes, "displayItems"), ["item-new"]);
    assert_eq!(ids(&whole.changes, "threads"), ["new", "old", "older"]);
    assert_eq!(ids(&whole.changes, "turns"), ["turn-new", "turn-old"]);
    assert_eq!(
        whole.window,
        [entry("old", false, true), entry("older", false, true)]
    );
    // The snapshot is up to date with the states it lists.
    let after = pull(&app, &phone, whole.next).await;
    assert!(after.changes.is_empty() && after.window.is_empty());
}

#[sqlx::test(migrations = false)]
async fn unlimited_responses_have_no_window_field(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &aged(1, "old", now(), 4_000)).await;
    let page = pull(&app, &d, 0).await;
    let whole = snapshot::take(&app, &d).await.unwrap();
    assert_eq!(ids(&page.changes, "displayItems"), ["item-old"]);
    assert_eq!(ids(&whole.changes, "displayItems"), ["item-old"]);
    let newest = common::max_hub_seq(&app, &d).await;
    assert_eq!((page.next, whole.next), (newest, newest));
    for body in [
        serde_json::to_value(&page).unwrap(),
        serde_json::to_value(&whole).unwrap(),
    ] {
        assert!(body.get("window").is_none(), "{body}");
    }
}

// ---- One thread's transcript ----

/// An item of `thread` at `sequence`.
fn item_at(seq: i64, id: &str, thread: &str, sequence: Value) -> Change {
    let row = json!({"id": id, "threadId": thread, "sequence": sequence, "payload": "text"});
    insert(seq, "displayItems", id, row)
}

async fn transcript_after(
    app: &Db,
    who: &AuthedDevice,
    thread: &str,
    after: Option<(i64, String)>,
    limit: usize,
    max_bytes: usize,
) -> b4hub_db::Result<TranscriptPage> {
    let client = ClientProtocol::LEGACY;
    window::transcript(app, who, thread, after, limit, max_bytes, client).await
}

/// The first page of the thread's transcript, within the limits the route uses.
async fn transcript(
    app: &Db,
    who: &AuthedDevice,
    thread: &str,
) -> b4hub_db::Result<TranscriptPage> {
    transcript_after(app, who, thread, None, MAX_PULL_LIMIT, MAX_PAGE_BYTES).await
}

/// Every page of the thread's transcript, each asked for with the last change of the one before.
async fn transcript_pages(
    app: &Db,
    who: &AuthedDevice,
    thread: &str,
    limit: usize,
    max_bytes: usize,
) -> Vec<TranscriptPage> {
    let mut pages: Vec<TranscriptPage> = Vec::new();
    loop {
        let after = pages.last().map(|page| {
            let last = page
                .changes
                .last()
                .expect("a page before another is not empty");
            let sequence = last.value.as_ref().unwrap()["sequence"].as_i64();
            (sequence.unwrap_or(0), last.row_id.clone())
        });
        let page = transcript_after(app, who, thread, after, limit, max_bytes)
            .await
            .unwrap();
        let more = page.more;
        pages.push(page);
        if !more {
            return pages;
        }
        assert!(pages.len() < 20, "the pages do not end");
    }
}

#[sqlx::test(migrations = false)]
async fn it_returns_the_threads_items_as_inserts_in_order(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &thread(1, "thread-1")).await;
    push(&app, &d, &thread(3, "thread-2")).await;
    push(
        &app,
        &d,
        &[
            item_at(5, "a", "thread-1", json!(10)),
            item_at(6, "z", "thread-1", json!(2)),
            item_at(7, "b", "thread-1", json!(2)),
            item_at(8, "B", "thread-1", json!(2)),
            item_at(9, "other", "thread-2", json!(1)),
        ],
    )
    .await;
    let phone = enrolled_as(&admin, &app, "ada", "ios").await;
    let page = transcript(&app, &phone, "thread-1").await.unwrap();
    assert!(!page.more);
    // By number, then by id bytewise.
    assert_eq!(ids(&page.changes, "displayItems"), ["B", "b", "z", "a"]);

    // Each is the change the snapshot has for the row.
    let whole = snapshot::take(&app, &phone).await.unwrap();
    for change in &page.changes {
        let same = whole
            .changes
            .iter()
            .find(|c| c.table == "displayItems" && c.row_id == change.row_id);
        assert_eq!(Some(change), same);
    }

    // A thread nothing was said in has an empty transcript, not an error.
    push(&app, &d, &thread(10, "thread-3")).await;
    let empty = transcript(&app, &phone, "thread-3").await.unwrap();
    assert!(empty.changes.is_empty() && !empty.more);
}

#[sqlx::test(migrations = false)]
async fn it_pages(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &thread(1, "thread-1")).await;
    // Pages break between items of one sequence, and an item with none counts as at 0.
    push(
        &app,
        &d,
        &[
            item_at(3, "a", "thread-1", json!(1)),
            item_at(4, "b", "thread-1", json!(1)),
            item_at(5, "c", "thread-1", json!(1)),
            item_at(6, "d", "thread-1", json!(2)),
            item_at(7, "e", "thread-1", Value::Null),
        ],
    )
    .await;
    let pages = transcript_pages(&app, &d, "thread-1", 2, MAX_PAGE_BYTES).await;
    let found: Vec<_> = pages
        .iter()
        .map(|page| (ids(&page.changes, "displayItems"), page.more))
        .collect();
    assert_eq!(
        found,
        [
            (vec!["e", "a"], true),
            (vec!["b", "c"], true),
            (vec!["d"], false)
        ]
    );
}

#[sqlx::test(migrations = false)]
async fn a_page_stops_at_the_byte_budget_but_holds_at_least_one(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &thread(1, "thread-1")).await;
    let batch: Vec<_> = (1..=3)
        .map(|n| item_at(n + 2, &format!("item-{n}"), "thread-1", json!(n)))
        .collect();
    push(&app, &d, &batch).await;
    let whole = transcript(&app, &d, "thread-1").await.unwrap();
    // The three are of one size, measured as PostgreSQL writes the value.
    let size: i32 = sqlx::query_scalar("SELECT octet_length($1::jsonb::text)")
        .bind(whole.changes[0].value.as_ref())
        .fetch_one(&admin.pool)
        .await
        .unwrap();
    let size = usize::try_from(size).unwrap();

    for (budget, counts) in [
        (1, vec![1, 1, 1]),
        (2 * size - 1, vec![1, 1, 1]),
        (2 * size, vec![2, 1]),
        (3 * size, vec![3]),
    ] {
        let pages = transcript_pages(&app, &d, "thread-1", 1000, budget).await;
        let found: Vec<_> = pages.iter().map(|page| page.changes.len()).collect();
        assert_eq!(found, counts, "a budget of {budget}");
        let changes: Vec<_> = pages.into_iter().flat_map(|page| page.changes).collect();
        assert_eq!(changes, whole.changes);
    }
}

#[sqlx::test(migrations = false)]
async fn deleted_items_are_left_out(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &thread(1, "thread-1")).await;
    push(
        &app,
        &d,
        &[
            item_at(3, "kept", "thread-1", json!(1)),
            item_at(4, "gone", "thread-1", json!(2)),
            delete(5, "displayItems", "gone"),
        ],
    )
    .await;
    let page = transcript(&app, &d, "thread-1").await.unwrap();
    assert_eq!(ids(&page.changes, "displayItems"), ["kept"]);
}

#[sqlx::test(migrations = false)]
async fn a_withheld_thread_is_refused(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, now) = one_withheld(&admin, &app).await;
    let refused = transcript(&app, &mac, "old").await;
    assert!(
        matches!(refused, Err(Error::TranscriptWithheld)),
        "{refused:?}"
    );
    let new = transcript(&app, &mac, "new").await.unwrap();
    assert_eq!(ids(&new.changes, "displayItems"), ["item-new"]);

    // Served again, it is there whole.
    push(&app, &mac, &[aged_turn(9, "turn-2", "old", now, 0)]).await;
    let old = transcript(&app, &mac, "old").await.unwrap();
    assert_eq!(ids(&old.changes, "displayItems"), ["item-old"]);
}

#[sqlx::test(migrations = false)]
async fn the_transcript_of_a_thread_with_no_row_is_served(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, _) = one_withheld(&admin, &app).await;
    sqlx::query("DELETE FROM thread_window")
        .execute(&admin.pool)
        .await
        .unwrap();
    let old = transcript(&app, &mac, "old").await.unwrap();
    assert_eq!(ids(&old.changes, "displayItems"), ["item-old"]);
}

async fn assert_not_found(db: &Db, who: &AuthedDevice, thread: &str) {
    let found = transcript(db, who, thread).await;
    assert!(
        matches!(found, Err(Error::ThreadNotFound)),
        "{thread}: {found:?}"
    );
}

#[sqlx::test(migrations = false)]
async fn an_unknown_thread_and_another_users_thread_are_not_found(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (mac, _) = one_withheld(&admin, &app).await;
    assert_not_found(&app, &mac, "nothing").await;
    // Not even that the thread is withheld is told to another user.
    let bob = enrolled(&admin, &app, "bob").await;
    assert_not_found(&app, &bob, "new").await;
    assert_not_found(&app, &bob, "old").await;
}

#[sqlx::test(migrations = false)]
async fn a_deleted_thread_is_not_found(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &aged(1, "removed", now(), 0)).await;
    push(&app, &d, &aged(4, "binned", now(), 0)).await;
    let binned = update(7, "threads", "binned", "userDeletedAt", Some(json!(at(1))));
    push(&app, &d, &[binned, delete(8, "threads", "removed")]).await;
    assert_not_found(&app, &d, "removed").await;
    assert_not_found(&app, &d, "binned").await;
}

#[sqlx::test(migrations = false)]
async fn another_org_is_not_found(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let (_, _) = one_withheld(&admin, &app).await;
    let theirs = enrolled_in(&admin, &app, "elsewhere", "bob").await;
    // The owner here bypasses row-level security, so the query must name the org itself.
    for db in [&app, &admin] {
        assert_not_found(db, &theirs, "new").await;
        assert_not_found(db, &theirs, "old").await;
    }
}
