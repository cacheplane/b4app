//! Entitlement assignments and per-user usage against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use std::time::Duration;

use b4hub_core::entitlements::{
    Allowance, Source, KEYS, PROJECTS_COUNT, PROJECTS_RETAINED_BYTES, STORAGE_RETAINED_BYTES,
};
use b4hub_db::{entitlements, Db, Error};
use common::{enrolled, enrolled_in, migrated};
use serde_json::{json, Value};
use sqlx::PgPool;

/// Stores `value` as the hub's default map, whatever its shape.
async fn store_defaults(admin: &Db, value: Value) {
    sqlx::query(
        "INSERT INTO hub_settings (key, value) VALUES ('default_entitlements', $1) \
         ON CONFLICT (key) DO UPDATE SET value = EXCLUDED.value",
    )
    .bind(value)
    .execute(&admin.pool)
    .await
    .unwrap();
}

async fn stored_defaults(admin: &Db) -> Value {
    sqlx::query_scalar("SELECT value FROM hub_settings WHERE key = 'default_entitlements'")
        .fetch_one(&admin.pool)
        .await
        .unwrap()
}

#[sqlx::test(migrations = false)]
async fn new_tables_are_tenant_tables(pool: PgPool) {
    let _ = migrated(&pool).await;
    for table in ["entitlement_assignments", "user_usage"] {
        let (enabled, forced): (bool, bool) = sqlx::query_as(
            "SELECT relrowsecurity, relforcerowsecurity FROM pg_class WHERE relname = $1",
        )
        .bind(table)
        .fetch_one(&pool)
        .await
        .unwrap();
        assert!(enabled && forced, "{table} must be forced row-secured");
    }
}

#[sqlx::test(migrations = false)]
async fn every_synced_table_is_metered(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let device = enrolled(&admin, &app, "ada").await;
    let mut expected = 0;
    for table in b4hub_core::change::SYNCED_TABLES {
        let mut tx = app.tenant_tx(device.org_id).await.unwrap();
        common::insert_bare_row(&mut tx, &device, table).await;
        tx.commit().await.unwrap();
        let actual = common::sum_row_bytes(&admin, &device).await;
        assert!(actual > expected, "{table}");
        expected = actual;
        assert_eq!(
            common::stored_bytes(&app, &device).await,
            expected,
            "{table}"
        );
    }
}

#[sqlx::test(migrations = false)]
async fn write_with_no_tenant_neither_fails_nor_counts(pool: PgPool) {
    // As an unprivileged owner with FORCE lifted on "threads" only, exactly as a later data
    // migration would.
    let (admin, app) = migrated(&pool).await;
    let device = enrolled(&admin, &app, "ada").await;
    common::push_fixture(&app, &device).await;
    let before = common::stored_bytes(&app, &device).await;
    assert_eq!(before, common::sum_row_bytes(&admin, &device).await);
    common::owner_touches_a_thread_without_tenant(&admin, &device).await;
    assert_eq!(common::stored_bytes(&app, &device).await, before);
    // The write did change the stored size, so an unchanged count means it was not counted.
    assert_ne!(common::sum_row_bytes(&admin, &device).await, before);
}

#[sqlx::test(migrations = false)]
async fn backfill_matches_the_size_function(pool: PgPool) {
    // Migrate through 0026, store rows in every synced table, then apply 0027 and compare.
    let (admin, app, device) = common::migrated_through_then_pushed(&pool, 26).await;
    // A second user of the same org has rows too: usage is per user.
    let colleague = enrolled(&admin, &app, "grace").await;
    let mut tx = admin.pool.begin().await.unwrap();
    common::insert_bare_row(&mut tx, &colleague, "environments").await;
    tx.commit().await.unwrap();

    common::migrate_to_latest(&pool).await;

    for who in [&device, &colleague] {
        let actual = common::sum_row_bytes(&admin, who).await;
        assert!(actual > 0);
        assert_eq!(common::stored_bytes(&app, who).await, actual);
    }
    let unstamped: i64 =
        sqlx::query_scalar("SELECT count(*) FROM user_usage WHERE recounted_at IS NULL")
            .fetch_one(&admin.pool)
            .await
            .unwrap();
    assert_eq!(unstamped, 0);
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
async fn a_lock_not_granted_in_time_fails_the_migration_whole(pool: PgPool) {
    let (admin, app, device) = common::migrated_through_then_pushed(&pool, 26).await;
    // A long read of one synced table, as a slow query or a backup holds it.
    let mut reader = admin.pool.begin().await.unwrap();
    sqlx::query("SELECT count(*) FROM \"threads\"")
        .execute(&mut *reader)
        .await
        .unwrap();
    let error = tokio::time::timeout(
        Duration::from_secs(60),
        common::try_migrate_to_latest(&pool),
    )
    .await
    .expect("the migration waits no longer than its lock timeout")
    .unwrap_err();
    assert!(
        error
            .to_string()
            .contains("canceling statement due to lock timeout"),
        "{error}"
    );
    let status = b4hub_db::migrate::status(&admin).await.unwrap();
    assert_eq!((status.applied.last(), status.pending), (Some(&26), 3));

    // Once the reader is gone, running it again is all it takes.
    reader.rollback().await.unwrap();
    common::migrate_to_latest(&pool).await;
    assert_eq!(
        common::stored_bytes(&app, &device).await,
        common::sum_row_bytes(&admin, &device).await
    );
}

#[sqlx::test(migrations = false)]
async fn nothing_configured_is_each_keys_fallback(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let all = entitlements::effective(&app, d.org_id, d.user_id)
        .await
        .unwrap();
    let resolved: Vec<_> = all.iter().map(|e| (e.key, e.allowance, e.source)).collect();
    assert_eq!(
        resolved,
        [
            ("history.servedDays", Allowance::Unlimited, Source::Fallback),
            (
                "history.servedBytes",
                Allowance::Unlimited,
                Source::Fallback
            ),
            (
                "storage.retainedBytes",
                Allowance::Unlimited,
                Source::Fallback
            ),
            ("projects.count", Allowance::Limit(32), Source::Fallback),
            (
                "projects.retainedBytes",
                Allowance::Limit(134_217_728),
                Source::Fallback
            ),
        ]
    );
    assert!(entitlements::defaults(&app).await.unwrap().is_empty());
    // Signing up wrote nothing.
    assert_eq!(
        common::count_rows_any_tenant(&admin, "entitlement_assignments").await,
        0
    );
}

#[sqlx::test(migrations = false)]
async fn a_user_assignment_overrides_the_project_count(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    entitlements::assign(
        &admin,
        d.org_id,
        Some(d.user_id),
        "projects.count",
        Allowance::Limit(5),
        None,
        None,
    )
    .await
    .unwrap();
    let all = entitlements::effective(&app, d.org_id, d.user_id)
        .await
        .unwrap();
    let count = all.iter().find(|e| e.key == "projects.count").unwrap();
    assert_eq!(
        (count.allowance, count.source),
        (Allowance::Limit(5), Source::User)
    );

    // The same answer inside a caller's own transaction, which other crates read it in. The other
    // project key keeps its fallback.
    let mut tx = app.tenant_tx(d.org_id).await.unwrap();
    for (key, expected) in [
        (PROJECTS_COUNT, Allowance::Limit(5)),
        (PROJECTS_RETAINED_BYTES, Allowance::Limit(134_217_728)),
    ] {
        let allowance = entitlements::effective_in(&mut tx, d.org_id, d.user_id, key)
            .await
            .unwrap();
        assert_eq!(allowance, expected, "{key}");
    }
}

#[sqlx::test(migrations = false)]
async fn user_over_org_over_default(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let key = STORAGE_RETAINED_BYTES;
    entitlements::set_default(&admin, key, Some(Allowance::Limit(300)))
        .await
        .unwrap();
    assert_eq!(
        common::retained(&app, &d).await,
        (Allowance::Limit(300), Source::Default)
    );
    entitlements::assign(
        &admin,
        d.org_id,
        None,
        key,
        Allowance::Limit(200),
        None,
        None,
    )
    .await
    .unwrap();
    assert_eq!(
        common::retained(&app, &d).await,
        (Allowance::Limit(200), Source::Org)
    );
    entitlements::assign(
        &admin,
        d.org_id,
        Some(d.user_id),
        key,
        Allowance::Limit(100),
        None,
        None,
    )
    .await
    .unwrap();
    assert_eq!(
        common::retained(&app, &d).await,
        (Allowance::Limit(100), Source::User)
    );
    // A colleague has the org's value, not ada's.
    let colleague = enrolled(&admin, &app, "grace").await;
    assert_eq!(
        common::retained(&app, &colleague).await,
        (Allowance::Limit(200), Source::Org)
    );
    assert!(entitlements::remove(&admin, d.org_id, Some(d.user_id), key)
        .await
        .unwrap());
    assert_eq!(
        common::retained(&app, &d).await,
        (Allowance::Limit(200), Source::Org)
    );
    assert!(
        !entitlements::remove(&admin, d.org_id, Some(d.user_id), key)
            .await
            .unwrap()
    );
}

#[sqlx::test(migrations = false)]
async fn an_unlimited_assignment_beats_a_default(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let key = STORAGE_RETAINED_BYTES;
    entitlements::set_default(&admin, key, Some(Allowance::Limit(300)))
        .await
        .unwrap();
    entitlements::assign(
        &admin,
        d.org_id,
        Some(d.user_id),
        key,
        Allowance::Unlimited,
        None,
        None,
    )
    .await
    .unwrap();
    assert_eq!(
        common::retained(&app, &d).await,
        (Allowance::Unlimited, Source::User)
    );
}

#[sqlx::test(migrations = false)]
async fn expired_assignment_falls_through(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let key = STORAGE_RETAINED_BYTES;
    entitlements::set_default(&admin, key, Some(Allowance::Limit(300)))
        .await
        .unwrap();
    let assign = |expires_in| {
        entitlements::assign(
            &admin,
            d.org_id,
            Some(d.user_id),
            key,
            Allowance::Limit(100),
            Some(expires_in),
            None,
        )
    };
    assign(Duration::from_secs(3600)).await.unwrap();
    assert_eq!(
        common::retained(&app, &d).await,
        (Allowance::Limit(100), Source::User)
    );
    assign(Duration::ZERO).await.unwrap();
    assert_eq!(
        common::retained(&app, &d).await,
        (Allowance::Limit(300), Source::Default)
    );
    // It is still stored, so an operator can see that it ran out.
    let listed = entitlements::list(&app, d.org_id, d.user_id).await.unwrap();
    assert_eq!(listed.len(), 1);
    assert!(listed[0].expires_at.is_some() && listed[0].expired);
}

#[sqlx::test(migrations = false)]
async fn assigning_again_replaces(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    // The org's assignment has a null user, which must collide with itself too.
    for subject in [Some(d.user_id), None] {
        entitlements::assign(
            &admin,
            d.org_id,
            subject,
            STORAGE_RETAINED_BYTES,
            Allowance::Limit(100),
            Some(Duration::from_secs(3600)),
            Some("trial"),
        )
        .await
        .unwrap();
        let find = || async {
            let mut listed = entitlements::list(&app, d.org_id, d.user_id).await.unwrap();
            listed.retain(|a| a.subject_user == subject);
            assert_eq!(listed.len(), 1);
            listed.remove(0)
        };
        let first = find().await;
        assert_eq!(first.key, STORAGE_RETAINED_BYTES);
        assert_eq!(first.value, Allowance::Limit(100));
        assert_eq!(first.note.as_deref(), Some("trial"));
        assert!(!first.expired);
        let expires_at = first.expires_at.unwrap();
        // `2026-12-30T10:15:30.123456Z`, and an hour from the database's now.
        assert_eq!(expires_at.len(), 27, "{expires_at}");
        assert!(expires_at.ends_with('Z'), "{expires_at}");
        let in_an_hour: bool = sqlx::query_scalar(
            "SELECT $1::timestamptz BETWEEN now() + interval '55 minutes' \
             AND now() + interval '1 hour'",
        )
        .bind(&expires_at)
        .fetch_one(&admin.pool)
        .await
        .unwrap();
        assert!(in_an_hour, "{expires_at}");

        entitlements::assign(
            &admin,
            d.org_id,
            subject,
            STORAGE_RETAINED_BYTES,
            Allowance::Unlimited,
            None,
            None,
        )
        .await
        .unwrap();
        let second = find().await;
        assert_eq!(second.value, Allowance::Unlimited);
        assert_eq!((second.expires_at, second.note), (None, None));
        assert!(!second.expired);
    }
    assert_eq!(
        common::count_rows_any_tenant(&admin, "entitlement_assignments").await,
        2
    );
}

#[sqlx::test(migrations = false)]
async fn unknown_stored_key_is_ignored(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    store_defaults(
        &admin,
        json!({"nope.x": "any shape", STORAGE_RETAINED_BYTES: 300, "history.servedDays": null}),
    )
    .await;
    sqlx::query(
        "INSERT INTO entitlement_assignments (org_id, user_id, key, value) \
         VALUES ($1, $2, 'nope.x', 1)",
    )
    .bind(d.org_id)
    .bind(d.user_id)
    .execute(&admin.pool)
    .await
    .unwrap();
    let all = entitlements::effective(&app, d.org_id, d.user_id)
        .await
        .unwrap();
    let keys: Vec<_> = all.iter().map(|e| e.key).collect();
    assert_eq!(keys, KEYS.map(|spec| spec.key));
    let resolved: Vec<_> = all.iter().map(|e| (e.allowance, e.source)).collect();
    assert_eq!(
        resolved,
        [
            (Allowance::Unlimited, Source::Default),
            (Allowance::Unlimited, Source::Fallback),
            (Allowance::Limit(300), Source::Default),
            (Allowance::Limit(32), Source::Fallback),
            (Allowance::Limit(134_217_728), Source::Fallback),
        ]
    );
    let defaults = entitlements::defaults(&app).await.unwrap();
    assert!(!defaults.contains_key("nope.x"));
    assert_eq!(defaults.len(), 2);
}

#[sqlx::test(migrations = false)]
async fn malformed_default_is_an_error(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    for malformed in [
        json!({STORAGE_RETAINED_BYTES: "big"}),
        json!({STORAGE_RETAINED_BYTES: -1}),
        json!({STORAGE_RETAINED_BYTES: 1.5}),
        json!([]),
        Value::Null,
    ] {
        store_defaults(&admin, malformed.clone()).await;
        let error = entitlements::effective(&app, d.org_id, d.user_id)
            .await
            .err();
        assert!(
            matches!(error, Some(Error::Sqlx(sqlx::Error::Decode(_)))),
            "{malformed}: {error:?}"
        );
        assert!(entitlements::defaults(&app).await.is_err(), "{malformed}");
    }
    // Setting a key repairs its own value, but never papers over a map that is not one.
    let set =
        || entitlements::set_default(&admin, STORAGE_RETAINED_BYTES, Some(Allowance::Limit(5)));
    store_defaults(&admin, json!([])).await;
    assert!(set().await.is_err());
    let cleared = entitlements::set_default(&admin, STORAGE_RETAINED_BYTES, None).await;
    assert!(cleared.is_err());
    assert_eq!(stored_defaults(&admin).await, json!([]));
    store_defaults(&admin, json!({STORAGE_RETAINED_BYTES: "big"})).await;
    set().await.unwrap();
    assert_eq!(
        common::retained(&app, &d).await,
        (Allowance::Limit(5), Source::Default)
    );
}

#[sqlx::test(migrations = false)]
async fn defaults_are_set_and_removed_by_key(pool: PgPool) {
    let (admin, _app) = migrated(&pool).await;
    // Removing from a hub with no defaults is fine, and says that there was nothing to remove.
    let clear = || entitlements::set_default(&admin, STORAGE_RETAINED_BYTES, None);
    assert!(!clear().await.unwrap());
    entitlements::set_default(
        &admin,
        STORAGE_RETAINED_BYTES,
        Some(Allowance::Limit(26_843_545_600)),
    )
    .await
    .unwrap();
    entitlements::set_default(&admin, "history.servedDays", Some(Allowance::Unlimited))
        .await
        .unwrap();
    assert_eq!(
        stored_defaults(&admin).await,
        json!({"storage.retainedBytes": 26_843_545_600_u64, "history.servedDays": null})
    );
    assert!(clear().await.unwrap());
    assert!(!clear().await.unwrap());
    let defaults = entitlements::defaults(&admin).await.unwrap();
    assert_eq!(
        defaults.into_iter().collect::<Vec<_>>(),
        [("history.servedDays".to_string(), Allowance::Unlimited)]
    );
}

#[sqlx::test(migrations = false)]
async fn unknown_key_cannot_be_assigned(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let assigned = entitlements::assign(
        &admin,
        d.org_id,
        None,
        "nope.x",
        Allowance::Limit(1),
        None,
        None,
    )
    .await;
    assert!(matches!(assigned, Err(Error::UnknownEntitlement(key)) if key == "nope.x"));
    let set = entitlements::set_default(&admin, "nope.x", Some(Allowance::Limit(1))).await;
    assert!(matches!(set, Err(Error::UnknownEntitlement(key)) if key == "nope.x"));
    assert_eq!(
        common::count_rows_any_tenant(&admin, "entitlement_assignments").await,
        0
    );
}

#[sqlx::test(migrations = false)]
async fn a_limit_the_column_cannot_hold_is_an_error(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let assign = |limit| {
        entitlements::assign(
            &admin,
            d.org_id,
            None,
            STORAGE_RETAINED_BYTES,
            Allowance::Limit(limit),
            None,
            None,
        )
    };
    let largest = i64::MAX as u64;
    assert!(assign(largest + 1).await.is_err());
    assert_eq!(
        common::retained(&app, &d).await,
        (Allowance::Unlimited, Source::Fallback)
    );
    assign(largest).await.unwrap();
    assert_eq!(
        common::retained(&app, &d).await,
        (Allowance::Limit(largest), Source::Org)
    );
}

#[sqlx::test(migrations = false)]
async fn app_role_cannot_write_defaults(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let key = STORAGE_RETAINED_BYTES;
    entitlements::set_default(&admin, key, Some(Allowance::Limit(300)))
        .await
        .unwrap();
    for value in [Some(Allowance::Unlimited), None] {
        let error = entitlements::set_default(&app, key, value)
            .await
            .unwrap_err();
        assert!(error.to_string().contains("permission denied"), "{error}");
    }
    assert_eq!(
        entitlements::defaults(&app).await.unwrap().get(key),
        Some(&Allowance::Limit(300))
    );
}

#[sqlx::test(migrations = false)]
async fn app_role_reads_and_deletes_assignments_but_cannot_write_them(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let key = STORAGE_RETAINED_BYTES;
    let raise = || {
        entitlements::assign(
            &app,
            d.org_id,
            Some(d.user_id),
            key,
            Allowance::Unlimited,
            None,
            None,
        )
    };
    // In its own tenant, whether or not there is a row to replace. The message tells a missing
    // privilege from a row-level-security refusal, which has the same SQLSTATE.
    let refused = |error: String| {
        assert!(
            error.contains("permission denied for table entitlement_assignments"),
            "{error}"
        );
    };
    refused(raise().await.unwrap_err().to_string());
    common::assign_user_ceiling(&admin, &d, 300).await;
    refused(raise().await.unwrap_err().to_string());
    let mut tx = app.tenant_tx(d.org_id).await.unwrap();
    let update = sqlx::query("UPDATE entitlement_assignments SET value = NULL")
        .execute(&mut *tx)
        .await;
    refused(update.unwrap_err().to_string());
    drop(tx);

    assert_eq!(
        common::retained(&app, &d).await,
        (Allowance::Limit(300), Source::User)
    );
    // Deleting an account deletes its assignments as this role.
    assert!(entitlements::remove(&app, d.org_id, Some(d.user_id), key)
        .await
        .unwrap());
}

#[sqlx::test(migrations = false)]
async fn another_org_sees_no_assignments(pool: PgPool) {
    let (admin, app) = migrated(&pool).await;
    let d = enrolled(&admin, &app, "ada").await;
    let other = enrolled_in(&admin, &app, "elsewhere", "bob").await;
    let key = STORAGE_RETAINED_BYTES;
    for subject in [None, Some(d.user_id)] {
        entitlements::assign(
            &admin,
            d.org_id,
            subject,
            key,
            Allowance::Limit(1),
            None,
            None,
        )
        .await
        .unwrap();
    }
    assert_eq!(
        entitlements::list(&app, d.org_id, d.user_id)
            .await
            .unwrap()
            .len(),
        2
    );
    // The owner here bypasses row-level security, so the queries must name the org themselves.
    for db in [&app, &admin] {
        assert!(entitlements::list(db, other.org_id, other.user_id)
            .await
            .unwrap()
            .is_empty());
        assert_eq!(
            common::retained(db, &other).await,
            (Allowance::Unlimited, Source::Fallback)
        );
        assert!(!entitlements::remove(db, other.org_id, None, key)
            .await
            .unwrap());
        assert!(
            !entitlements::remove(db, other.org_id, Some(d.user_id), key)
                .await
                .unwrap()
        );
    }
    assert_eq!(
        common::count_rows_any_tenant(&admin, "entitlement_assignments").await,
        2
    );
}
