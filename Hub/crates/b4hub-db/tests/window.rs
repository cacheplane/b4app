//! Each thread's last activity and transcript size (`thread_window`): what the trigger and the
//! push path record, the backfill, and which threads are then served, against a real PostgreSQL.
//! Run with `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use b4hub_core::change::Change;
use b4hub_core::entitlements::{Allowance, HISTORY_SERVED_BYTES, HISTORY_SERVED_DAYS};
use b4hub_core::window::cutoff;
use b4hub_db::accounts::{self, Deletion, DeviceSpec, Identity, Principal, SealedAppleTokens};
use b4hub_db::devices::{self, AuthedDevice, Platform};
use b4hub_db::window::{self, ThreadNumbers, Transition, WindowDrift};
use b4hub_db::{changes, entitlements, Db};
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
    assert!(window::recompute(&app, d.org_id, now)
        .await
        .unwrap()
        .is_empty());

    overwrite(&admin, &d, "a", "transcript_bytes = -7").await;
    overwrite(&admin, &d, "b", "last_activity = ''").await;
    assert_eq!(
        window::recompute(&app, d.org_id, now).await.unwrap(),
        [WindowDrift {
            user_id: d.user_id,
            thread_id: "a".into(),
            recorded_bytes: -7,
            actual_bytes: right[0].transcript_bytes,
        }]
    );
    assert_eq!(numbers(&app, &d).await, right);
    assert!(window::recompute(&app, d.org_id, now)
        .await
        .unwrap()
        .is_empty());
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

    let drift = window::recompute(&app, d.org_id, now).await.unwrap();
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
    window::recompute(&app, ada.org_id, later(31))
        .await
        .unwrap();
    // Every user of the org is decided.
    assert!(!state(&admin, &ada, "adas").await.0);
    assert!(!state(&admin, &bob, "bobs").await.0);
}
