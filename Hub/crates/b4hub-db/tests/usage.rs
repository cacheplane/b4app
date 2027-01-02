//! Per-user stored bytes: what the metering triggers record through the real push path, and the
//! read, recount and ranking of it, against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::time::Duration;

use b4hub_core::change::Change;
use b4hub_core::hlc::Hlc;
use b4hub_db::accounts::{self, Deletion, DeviceSpec, Identity, Principal, SealedAppleTokens};
use b4hub_db::devices::{self, AuthedDevice, Platform};
use b4hub_db::usage::{ProjectTotals, ProjectUsage};
use b4hub_db::{changes, usage, Db};
use common::{enrolled, enrolled_in, insert, migrated, row, sum_row_bytes, update};
use serde_json::{json, Value};
use sqlx::PgPool;

/// What the hub records for `who`.
async fn recorded(app: &Db, who: &AuthedDevice) -> i64 {
    usage::usage(app, who.org_id, who.user_id)
        .await
        .unwrap()
        .stored_bytes
}

/// Pushes `batch`, none of which may be refused outright.
async fn push(app: &Db, who: &AuthedDevice, batch: &[Change]) {
    let outcome = changes::push(app, who, batch).await.unwrap();
    assert!(outcome.rejected.is_empty(), "{:?}", outcome.rejected);
}

/// A connection, a thread and one message in it, as changes 1 to 3.
fn message() -> Vec<Change> {
    vec![
        insert(1, "connections", "conn-1", json!({"id": "conn-1"})),
        insert(
            2,
            "threads",
            "thread-1",
            json!({"id": "thread-1", "connectionId": "conn-1", "title": "Original", "pinned": true}),
        ),
        insert(
            3,
            "displayItems",
            "item-1",
            json!({"id": "item-1", "threadId": "thread-1", "payload": ""}),
        ),
    ]
}

#[sqlx::test(migrations = false)]
async fn insert_update_delete_and_revive_move_usage_by_the_row_change(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let before = usage::usage(&app, d.org_id, d.user_id).await.unwrap();
    assert_eq!((before.stored_bytes, before.recounted_at), (0, None));
    let mut previous = 0;
    for step in common::lifecycle_batches() {
        push(&app, &d, &step).await;
        let now = recorded(&app, &d).await;
        assert_eq!(now, sum_row_bytes(&admin, &d).await);
        // Every step changes the row's size, a delete included: the row stays and is counted.
        assert_ne!(now, previous);
        assert!(now > 0);
        previous = now;
    }
}

#[sqlx::test(migrations = false)]
async fn repeated_updates_count_the_final_size_once(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &message()).await;
    let empty = recorded(&app, &d).await;

    // A reply streams in over 199 updates, then is cut down to 10 bytes.
    let sizes: Vec<usize> = (1..200).map(|n| n * 50).chain([10]).collect();
    let written: usize = sizes.iter().sum();
    let updates: Vec<Change> = (4..)
        .zip(&sizes)
        .map(|(seq, size)| {
            let payload = Some(json!("x".repeat(*size)));
            update(seq, "displayItems", "item-1", "payload", payload)
        })
        .collect();
    assert_eq!(updates.len(), 200);
    let (last, growing) = updates.split_last().unwrap();
    for batch in growing.chunks(40) {
        push(&app, &d, batch).await;
    }
    // Stored strings grow byte for byte with the payload, which began empty.
    assert_eq!(recorded(&app, &d).await, empty + 199 * 50);
    assert_eq!(recorded(&app, &d).await, sum_row_bytes(&admin, &d).await);

    push(&app, &d, std::slice::from_ref(last)).await;
    let end = recorded(&app, &d).await;
    assert_eq!(end, empty + 10);
    assert_eq!(end, sum_row_bytes(&admin, &d).await);
    assert!(end * 100 < i64::try_from(written).unwrap());
}

#[sqlx::test(migrations = false)]
async fn an_update_of_the_same_size_leaves_the_usage_row_alone(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &message()).await;
    let bytes = sum_row_bytes(&admin, &d).await;
    // The transaction that last wrote the row, and where that version of it is.
    let version = || async {
        sqlx::query_as::<_, (String, String)>(
            "SELECT xmin::text, ctid::text FROM user_usage WHERE user_id = $1",
        )
        .bind(d.user_id)
        .fetch_one(&admin.pool)
        .await
        .unwrap()
    };
    let title = |seq, text: &str| update(seq, "threads", "thread-1", "title", Some(json!(text)));

    let before = version().await;
    push(&app, &d, &[title(4, "Modified")]).await;
    let thread = row(&app, &d, "threads", "id", "thread-1").await.unwrap();
    assert_eq!(thread["title"], "Modified");
    assert_eq!(sum_row_bytes(&admin, &d).await, bytes);
    assert_eq!(version().await, before);
    assert!(usage::recount(&app, d.org_id).await.unwrap().is_empty());

    // One byte more is written.
    let before = version().await;
    push(&app, &d, &[title(5, "Modified.")]).await;
    assert_ne!(version().await, before);
    assert_eq!(recorded(&app, &d).await, bytes + 1);
}

#[sqlx::test(migrations = false)]
async fn skipped_lost_and_duplicate_changes_move_nothing(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = enrolled(&admin, &app, "ada").await;
    let grace = enrolled(&admin, &app, "grace").await;
    assert_eq!(ada.org_id, grace.org_id);
    push(&app, &ada, &message()).await;
    let short = update(4, "displayItems", "item-1", "payload", Some(json!("short")));
    push(&app, &ada, std::slice::from_ref(&short)).await;
    let long = json!("a much longer payload");
    let grow = update(5, "displayItems", "item-1", "payload", Some(long.clone()));
    push(&app, &ada, &[grow]).await;
    let before = recorded(&app, &ada).await;
    assert_eq!(before, sum_row_bytes(&admin, &ada).await);
    let thread = || async { row(&app, &ada, "threads", "id", "thread-1").await.unwrap() };

    // A value the column type refuses rolls back to its savepoint.
    let refused = json!("not a boolean, and long enough to notice");
    push(
        &app,
        &ada,
        &[update(6, "threads", "thread-1", "pinned", Some(refused))],
    )
    .await;
    assert_eq!(thread().await["pinned"], true);
    assert_eq!(recorded(&app, &ada).await, before);

    // An edit with an older clock than the title's loses.
    let stale = Change {
        hlc: Some(Hlc::new(1_000, 0, "mac").to_string()),
        ..update(
            7,
            "threads",
            "thread-1",
            "title",
            Some(json!("A stale and longer title")),
        )
    };
    push(&app, &ada, &[stale]).await;
    assert_eq!(thread().await["title"], "Original");
    assert_eq!(recorded(&app, &ada).await, before);

    // A colleague writes with ada's row ids: neither user's usage moves.
    push(
        &app,
        &grace,
        &[
            insert(
                1,
                "connections",
                "conn-1",
                json!({"id": "conn-1", "label": "Taken"}),
            ),
            update(2, "threads", "thread-1", "title", Some(json!("Taken over"))),
            common::delete(3, "threads", "thread-1"),
        ],
    )
    .await;
    assert_eq!(recorded(&app, &ada).await, before);
    assert_eq!(recorded(&app, &grace).await, 0);

    // The first payload pushed again would shrink the row if it were applied again.
    push(&app, &ada, &[short]).await;
    let item = row(&app, &ada, "displayItems", "id", "item-1").await;
    assert_eq!(item.unwrap()["payload"], long);
    assert_eq!(recorded(&app, &ada).await, before);
    assert_eq!(before, sum_row_bytes(&admin, &ada).await);
}

#[sqlx::test(migrations = false)]
async fn usage_is_per_user_within_an_org(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = enrolled(&admin, &app, "ada").await;
    let grace = enrolled(&admin, &app, "grace").await;
    assert_eq!(ada.org_id, grace.org_id);
    push(&app, &ada, &message()).await;
    let ada_bytes = recorded(&app, &ada).await;
    assert_eq!(ada_bytes, sum_row_bytes(&admin, &ada).await);
    assert_eq!(recorded(&app, &grace).await, 0);

    let connection = json!({"id": "conn-2", "label": "Grace's"});
    push(
        &app,
        &grace,
        &[insert(1, "connections", "conn-2", connection)],
    )
    .await;
    let grace_bytes = recorded(&app, &grace).await;
    assert!(grace_bytes > 0);
    assert_eq!(grace_bytes, sum_row_bytes(&admin, &grace).await);
    assert_eq!(recorded(&app, &ada).await, ada_bytes);

    // Another org never sees them.
    let other = enrolled_in(&admin, &app, "elsewhere", "eve").await;
    let across = usage::usage(&app, other.org_id, ada.user_id).await.unwrap();
    assert_eq!((across.stored_bytes, across.recounted_at), (0, None));
}

#[sqlx::test(migrations = false)]
async fn recount_corrects_and_reports_drift(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let other = enrolled_in(&admin, &app, "elsewhere", "eve").await;
    changes::push(&app, &d, &common::fixture()).await.unwrap();
    assert!(usage::recount(&app, d.org_id).await.unwrap().is_empty());
    // A recount stamps the users it found right, too.
    let checked = usage::usage(&app, d.org_id, d.user_id).await.unwrap();
    let recounted_at = checked.recounted_at.unwrap();
    // `2026-12-30T10:15:30.123456Z`, just now.
    assert_eq!(recounted_at.len(), 27, "{recounted_at}");
    assert!(recounted_at.ends_with('Z'), "{recounted_at}");
    let just_now: bool =
        sqlx::query_scalar("SELECT $1::timestamptz BETWEEN now() - interval '5 minutes' AND now()")
            .bind(&recounted_at)
            .fetch_one(&admin.pool)
            .await
            .unwrap();
    assert!(just_now, "{recounted_at}");

    common::set_stored_bytes(&app, &d, 7).await;
    common::set_stored_bytes(&app, &other, 8).await;
    let drift = usage::recount(&app, d.org_id).await.unwrap();
    assert_eq!(drift.len(), 1);
    assert_eq!(drift[0].user_id, d.user_id);
    assert_eq!(drift[0].recorded, 7);
    assert_eq!(drift[0].actual, sum_row_bytes(&admin, &d).await);
    let corrected = usage::usage(&app, d.org_id, d.user_id).await.unwrap();
    assert_eq!(corrected.stored_bytes, drift[0].actual);
    assert!(corrected.recounted_at.unwrap() > recounted_at);
    // The other org was not recounted.
    let untouched = usage::usage(&app, other.org_id, other.user_id)
        .await
        .unwrap();
    assert_eq!((untouched.stored_bytes, untouched.recounted_at), (8, None));
}

/// The hub's own pass: an org recounted within the time given is left alone, drift and all, and one
/// recounted longer ago, or never, is counted.
#[sqlx::test(migrations = false)]
async fn a_recount_if_stale_leaves_a_fresh_org_alone(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    changes::push(&app, &d, &common::fixture()).await.unwrap();
    let actual = sum_row_bytes(&admin, &d).await;
    let hour = Duration::from_secs(3600);

    // Never recounted: counted, with nothing to correct.
    let first = usage::recount_if_stale(&app, d.org_id, hour).await.unwrap();
    assert_eq!(first.map(|drift| drift.len()), Some(0));
    let stamped = usage::usage(&app, d.org_id, d.user_id).await.unwrap();

    // Fresh: not counted, so the drift and the time stay.
    common::set_stored_bytes(&app, &d, 7).await;
    assert!(usage::recount_if_stale(&app, d.org_id, hour)
        .await
        .unwrap()
        .is_none());
    let left = usage::usage(&app, d.org_id, d.user_id).await.unwrap();
    assert_eq!(
        (left.stored_bytes, &left.recounted_at),
        (7, &stamped.recounted_at)
    );

    // Two hours on it is stale.
    sqlx::query("UPDATE user_usage SET recounted_at = now() - interval '2 hours'")
        .execute(&admin.pool)
        .await
        .unwrap();
    let drift = usage::recount_if_stale(&app, d.org_id, hour)
        .await
        .unwrap()
        .unwrap();
    assert_eq!(
        (drift.len(), drift[0].recorded, drift[0].actual),
        (1, 7, actual)
    );
    // An operator's recount counts whatever the age.
    common::set_stored_bytes(&app, &d, 9).await;
    assert_eq!(usage::recount(&app, d.org_id).await.unwrap().len(), 1);
}

#[sqlx::test(migrations = false)]
async fn recount_creates_a_missing_row_and_zeroes_an_empty_user(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let missing = enrolled(&admin, &app, "ada").await;
    let empty = enrolled(&admin, &app, "grace").await;
    let untouched = enrolled(&admin, &app, "joan").await;
    push(&app, &missing, &message()).await;
    sqlx::query("DELETE FROM user_usage WHERE user_id = $1")
        .bind(missing.user_id)
        .execute(&admin.pool)
        .await
        .unwrap();
    common::set_stored_bytes(&app, &empty, -5).await;
    // Drift below zero is read as it is.
    assert_eq!(recorded(&app, &empty).await, -5);

    let drift = usage::recount(&app, missing.org_id).await.unwrap();
    assert_eq!(drift.len(), 2);
    let of = |who: &AuthedDevice| {
        let found = drift.iter().find(|d| d.user_id == who.user_id).unwrap();
        (found.recorded, found.actual)
    };
    let actual = sum_row_bytes(&admin, &missing).await;
    assert!(actual > 0);
    assert_eq!(of(&missing), (0, actual));
    assert_eq!(of(&empty), (-5, 0));

    for (who, bytes) in [(&missing, actual), (&empty, 0)] {
        let usage = usage::usage(&app, who.org_id, who.user_id).await.unwrap();
        assert_eq!(usage.stored_bytes, bytes);
        assert!(usage.recounted_at.is_some());
    }
    // A user with neither rows nor usage gets no row.
    assert_eq!(recorded(&app, &untouched).await, 0);
    assert_eq!(common::count_rows_any_tenant(&admin, "user_usage").await, 2);
    assert!(usage::recount(&app, missing.org_id)
        .await
        .unwrap()
        .is_empty());
}

#[sqlx::test(migrations = false)]
async fn recount_waits_for_a_push_holding_the_org_lock(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    push(&app, &d, &message()).await;

    // Stands in for a push in flight: it holds the lock with a metered write not yet committed.
    let mut holder = app.tenant_tx(d.org_id).await.unwrap();
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended('b4hub.changes:' || $1, 0))")
        .bind(d.org_id.to_string())
        .execute(&mut *holder)
        .await
        .unwrap();
    common::insert_bare_row(&mut holder, &d, "environments").await;
    let recounting = tokio::spawn({
        let (app, org) = (app.clone(), d.org_id);
        async move { usage::recount(&app, org).await }
    });
    tokio::time::sleep(Duration::from_millis(400)).await;
    assert!(!recounting.is_finished(), "recounted during a push");
    holder.commit().await.unwrap();
    // It then counts what the push wrote, so it finds nothing wrong.
    assert!(recounting.await.unwrap().unwrap().is_empty());
    assert_eq!(recorded(&app, &d).await, sum_row_bytes(&admin, &d).await);
}

#[sqlx::test(migrations = false)]
async fn largest_orders_across_orgs_and_truncates(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    assert!(usage::largest(&app, 10).await.unwrap().is_empty());
    let mut expected = Vec::new();
    for (org, username, bytes) in [
        ("one", "ada", 300),
        ("two", "grace", 500),
        ("one", "joan", 400),
        ("three", "eve", 100),
    ] {
        let who = enrolled_in(&admin, &app, org, username).await;
        common::set_stored_bytes(&app, &who, bytes).await;
        expected.push((org.to_string(), who.user_id, username.to_string(), bytes));
    }
    expected.sort_by_key(|(_, _, _, bytes)| -bytes);
    for limit in [10, 4, 2, 0] {
        let found: Vec<_> = usage::largest(&app, limit)
            .await
            .unwrap()
            .into_iter()
            .map(|l| (l.org_slug, l.user_id, l.username, l.stored_bytes))
            .collect();
        assert_eq!(found, expected[..limit.min(4)], "limit {limit}");
    }
}

#[sqlx::test(migrations = false)]
async fn deleting_the_account_removes_usage(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let kept = enrolled(&admin, &app, "ada").await;
    push(&app, &kept, &message()).await;
    let kept_bytes = recorded(&app, &kept).await;

    let created = accounts::create_personal(
        &app,
        Identity::Passkey {
            credential_id: b"gone".to_vec(),
            passkey_json: Value::Null,
            user_handle: b"handle".to_vec(),
            name: "iCloud Keychain".into(),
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
    push(&app, &doomed, &message()).await;
    assert!(recorded(&app, &doomed).await > 0);
    assert_eq!(common::count_rows_any_tenant(&admin, "user_usage").await, 2);

    let deletion =
        accounts::delete_user(&app, Principal::from(doomed), &SealedAppleTokens(vec![])).await;
    assert_eq!(deletion.unwrap(), Deletion::Deleted);
    assert_eq!(common::count_rows_any_tenant(&admin, "user_usage").await, 1);
    assert_eq!(recorded(&app, &kept).await, kept_bytes);
    assert_eq!(usage::largest(&app, 10).await.unwrap().len(), 1);
}

/// The project server's table of totals, as its `Preview/hub/schema.sql` makes it.
async fn install_project_usage(admin: &Db) {
    sqlx::raw_sql(
        "CREATE SCHEMA b4projects; \
         CREATE TABLE b4projects.usage ( \
             org_id uuid NOT NULL, \
             owner_id uuid NOT NULL, \
             project_count bigint NOT NULL DEFAULT 0, \
             retained_bytes bigint NOT NULL DEFAULT 0, \
             PRIMARY KEY (org_id, owner_id)); \
         ALTER TABLE b4projects.usage ENABLE ROW LEVEL SECURITY; \
         ALTER TABLE b4projects.usage FORCE ROW LEVEL SECURITY; \
         CREATE POLICY tenant_isolation ON b4projects.usage USING \
             (org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid); \
         GRANT USAGE ON SCHEMA b4projects TO b4hub_app; \
         GRANT SELECT ON b4projects.usage TO b4hub_app;",
    )
    .execute(&admin.pool)
    .await
    .unwrap();
}

#[sqlx::test(migrations = false)]
async fn project_usage_is_the_owners_own_and_absent_without_the_schema(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = enrolled(&admin, &app, "ada").await;
    let grace = enrolled(&admin, &app, "grace").await;
    let eve = enrolled_in(&admin, &app, "other", "eve").await;
    let read = |who: &AuthedDevice| {
        let (app, org_id, user_id) = (app.clone(), who.org_id, who.user_id);
        async move { usage::project_usage(&app, org_id, user_id).await.unwrap() }
    };
    assert_eq!(read(&ada).await, ProjectTotals::NotInstalled);

    install_project_usage(&admin).await;
    for (who, count, retained_bytes) in [(&ada, 3_i64, 4096_i64), (&eve, 5, 7)] {
        sqlx::query("INSERT INTO b4projects.usage VALUES ($1, $2, $3, $4)")
            .bind(who.org_id)
            .bind(who.user_id)
            .bind(count)
            .bind(retained_bytes)
            .execute(&admin.pool)
            .await
            .unwrap();
    }
    for (who, count, retained_bytes) in [(&ada, 3, 4096), (&grace, 0, 0), (&eve, 5, 7)] {
        let expected = ProjectUsage {
            count,
            retained_bytes,
        };
        assert_eq!(read(who).await, ProjectTotals::Known(expected));
    }
}

#[sqlx::test(migrations = false)]
async fn project_usage_says_when_this_role_may_not_read_it(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let ada = enrolled(&admin, &app, "ada").await;
    install_project_usage(&admin).await;
    let known = ProjectTotals::Known(ProjectUsage {
        count: 0,
        retained_bytes: 0,
    });
    // Neither right is enough alone.
    for (change, expected) in [
        (
            "REVOKE USAGE ON SCHEMA b4projects",
            ProjectTotals::NotReadable,
        ),
        (
            "REVOKE SELECT ON b4projects.usage",
            ProjectTotals::NotReadable,
        ),
        (
            "GRANT USAGE ON SCHEMA b4projects",
            ProjectTotals::NotReadable,
        ),
        ("GRANT SELECT ON b4projects.usage", known),
    ] {
        let to = if change.starts_with("GRANT") {
            "TO"
        } else {
            "FROM"
        };
        sqlx::query(&format!("{change} {to} b4hub_app"))
            .execute(&admin.pool)
            .await
            .unwrap();
        let read = usage::project_usage(&app, ada.org_id, ada.user_id).await;
        assert_eq!(read.unwrap(), expected, "{change}");
    }
    // A schema of that name without the table is not an install.
    sqlx::raw_sql("DROP TABLE b4projects.usage; REVOKE USAGE ON SCHEMA b4projects FROM b4hub_app;")
        .execute(&admin.pool)
        .await
        .unwrap();
    let read = usage::project_usage(&app, ada.org_id, ada.user_id).await;
    assert_eq!(read.unwrap(), ProjectTotals::NotInstalled);
}

/// The hand-made table above, and the one in `accounts_cli.rs`, stand in for the real one.
#[test]
fn the_project_usage_fixture_has_the_columns_of_the_real_table() {
    let schema = include_str!("../../../../Preview/hub/schema.sql");
    let (_, rest) = schema
        .split_once("CREATE TABLE b4projects.usage (")
        .expect("schema.sql makes the table");
    let (body, _) = rest.split_once("\n);").unwrap();
    let columns: Vec<&str> = body
        .lines()
        .filter_map(|line| line.split_whitespace().next())
        .filter(|name| !matches!(*name, "PRIMARY" | "--"))
        .collect();
    assert_eq!(
        columns,
        ["org_id", "owner_id", "project_count", "retained_bytes"]
    );
}
