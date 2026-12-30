//! Entitlement assignments and per-user usage against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use common::{enrolled, migrated};
use sqlx::PgPool;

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
