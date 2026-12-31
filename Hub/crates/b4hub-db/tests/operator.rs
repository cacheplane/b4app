//! The operator record and the columns migration 0029 adds, against a real PostgreSQL. Run with
//! `source <(./scripts/test-db.sh)` first; `#[sqlx::test]` creates one database per test.

mod common;

use b4hub_core::ids::new_uuid;
use b4hub_db::operator::{self, Recorded, Subject};
use b4hub_db::{orgs, Db};
use common::{migrate_to_latest, migrated, migrated_through_then_pushed};
use serde_json::json;
use sqlx::types::Uuid;
use sqlx::PgPool;

fn subject(org: (Uuid, &str), user: (Uuid, &str)) -> Subject {
    Subject {
        org_id: Some(org.0),
        org_slug: Some(org.1.into()),
        user_id: Some(user.0),
        username: Some(user.1.into()),
    }
}

fn actions(records: &[Recorded]) -> Vec<&str> {
    records.iter().map(|r| r.action.as_str()).collect()
}

async fn window_recomputed_at_is_set(db: &Db, org_id: Uuid) -> bool {
    sqlx::query_scalar("SELECT window_recomputed_at IS NOT NULL FROM orgs WHERE id = $1")
        .bind(org_id)
        .fetch_one(&db.pool)
        .await
        .unwrap()
}

#[sqlx::test(migrations = false)]
async fn a_recorded_action_is_listed_newest_first(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let (org, user) = (new_uuid(), new_uuid());
    let who = subject((org, "cacheplane"), (user, "ada"));
    operator::record(&admin, "brian", "a", &who, &json!({"reason": "abuse"}))
        .await
        .unwrap();
    operator::record(&admin, "grace", "b", &Subject::default(), &json!({}))
        .await
        .unwrap();
    // A known time shows how `at` is written.
    sqlx::query("UPDATE operator_actions SET at = '2026-10-31T13:04:05.9Z' WHERE action = 'a'")
        .execute(&admin.pool)
        .await
        .unwrap();

    let listed = operator::list(&admin, None, None, 10).await.unwrap();
    assert_eq!(actions(&listed), ["b", "a"]);
    assert_eq!(
        listed[1],
        Recorded {
            at: "2026-10-31T13:04:05.900000Z".into(),
            operator: "brian".into(),
            action: "a".into(),
            org_slug: Some("cacheplane".into()),
            username: Some("ada".into()),
            org_id: Some(org),
            user_id: Some(user),
            detail: json!({"reason": "abuse"}),
        }
    );
    assert_eq!(listed[0].operator, "grace");
    assert_eq!(listed[0].org_id, None);
    assert_eq!(listed[0].username, None);
    assert_eq!(listed[0].detail, json!({}));
}

#[sqlx::test(migrations = false)]
async fn the_list_filters_by_org_and_user_and_honours_the_limit(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let (org, other_org) = (new_uuid(), new_uuid());
    let (ada, grace, alan) = (new_uuid(), new_uuid(), new_uuid());
    for (action, who) in [
        ("ada-1", subject((org, "one"), (ada, "ada"))),
        ("grace", subject((org, "one"), (grace, "grace"))),
        ("alan", subject((other_org, "two"), (alan, "alan"))),
        ("ada-2", subject((org, "one"), (ada, "ada"))),
        ("hub-wide", Subject::default()),
    ] {
        operator::record(&admin, "brian", action, &who, &json!({}))
            .await
            .unwrap();
    }

    for (org_id, user_id, limit, expected) in [
        (Some(org), None, 10, vec!["ada-2", "grace", "ada-1"]),
        (None, Some(ada), 10, vec!["ada-2", "ada-1"]),
        (Some(org), Some(grace), 10, vec!["grace"]),
        (Some(other_org), Some(ada), 10, vec![]),
        (None, None, 2, vec!["hub-wide", "ada-2"]),
        (Some(org), None, 1, vec!["ada-2"]),
        (None, None, 0, vec![]),
    ] {
        let listed = operator::list(&admin, org_id, user_id, limit)
            .await
            .unwrap();
        assert_eq!(actions(&listed), expected, "{org_id:?} {user_id:?} {limit}");
    }
    let all = operator::list(&admin, None, None, usize::MAX)
        .await
        .unwrap();
    assert_eq!(all.len(), 5);
}

#[sqlx::test(migrations = false)]
async fn a_record_outlives_its_account(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let seeded = orgs::seed(&admin, "gone", "Gone", "ada", "Ada", "ada@example.test")
        .await
        .unwrap();
    let who = subject((seeded.org_id, "gone"), (seeded.user_id, "ada"));
    operator::record(&admin, "brian", "accounts.delete", &who, &json!({}))
        .await
        .unwrap();

    // The test's owner is the cluster superuser, which bypasses row-level security.
    for statement in [
        "DELETE FROM users WHERE org_id = $1",
        "DELETE FROM orgs WHERE id = $1",
    ] {
        let deleted = sqlx::query(statement)
            .bind(seeded.org_id)
            .execute(&admin.pool)
            .await
            .unwrap();
        assert_eq!(deleted.rows_affected(), 1, "{statement}");
    }

    let listed = operator::list(&admin, Some(seeded.org_id), Some(seeded.user_id), 10)
        .await
        .unwrap();
    assert_eq!(actions(&listed), ["accounts.delete"]);
    assert_eq!(listed[0].org_slug.as_deref(), Some("gone"));
    assert_eq!(listed[0].username.as_deref(), Some("ada"));
}

#[sqlx::test(migrations = false)]
async fn the_serving_role_cannot_touch_the_record(pool: PgPool) {
    let (_, app) = migrated(&pool).await;
    for statement in [
        "SELECT count(*) FROM operator_actions",
        "INSERT INTO operator_actions (id, operator, action) \
         VALUES (gen_random_uuid(), 'mallory', 'x')",
        "UPDATE operator_actions SET operator = 'mallory'",
        "DELETE FROM operator_actions",
    ] {
        let error = sqlx::query(statement).execute(&app.pool).await.unwrap_err();
        let code = error.as_database_error().and_then(|e| e.code());
        assert_eq!(code.as_deref(), Some("42501"), "{statement}: {error}");
    }
}

/// `migrate` commits the migrations before it settles the grants, and by then its default
/// privileges have opened a new table to the serving role. The migration must close it itself.
#[sqlx::test(migrations = false)]
async fn the_migration_withholds_the_record_before_the_grants_run(pool: PgPool) {
    let (admin, _) = migrated(&pool).await;
    let mut tx = admin.pool.begin().await.unwrap();
    sqlx::raw_sql(
        "DROP TABLE operator_actions; \
         ALTER TABLE users DROP COLUMN suspended_at, DROP COLUMN suspended_reason; \
         ALTER TABLE orgs DROP COLUMN suspended_at, DROP COLUMN suspended_reason, \
             DROP COLUMN window_recomputed_at; \
         CREATE TABLE default_privileges_probe (id int)",
    )
    .execute(&mut *tx)
    .await
    .unwrap();
    sqlx::raw_sql(include_str!("../migrations/0029_operator.sql"))
        .execute(&mut *tx)
        .await
        .unwrap();
    let (probe, record): (bool, bool) = sqlx::query_as(
        "SELECT has_table_privilege('b4hub_app', 'default_privileges_probe', 'SELECT'), \
                has_table_privilege('b4hub_app', 'operator_actions', \
                    'SELECT, INSERT, UPDATE, DELETE, TRUNCATE, REFERENCES, TRIGGER')",
    )
    .fetch_one(&mut *tx)
    .await
    .unwrap();
    assert!(probe, "default privileges must be in force here");
    assert!(!record);
}

#[sqlx::test(migrations = false)]
async fn new_orgs_start_measured_and_existing_ones_do_not(pool: PgPool) {
    let (admin, _, device) = migrated_through_then_pushed(&pool, 28).await;
    migrate_to_latest(&pool).await;
    assert!(!window_recomputed_at_is_set(&admin, device.org_id).await);

    let new = orgs::seed(&admin, "new", "New", "grace", "Grace", "grace@example.test")
        .await
        .unwrap();
    assert!(window_recomputed_at_is_set(&admin, new.org_id).await);

    // Nobody is suspended by the migration or by signing up.
    let suspended: i64 = sqlx::query_scalar(
        "SELECT (SELECT count(*) FROM orgs WHERE suspended_at IS NOT NULL OR suspended_reason IS NOT NULL) \
              + (SELECT count(*) FROM users WHERE suspended_at IS NOT NULL OR suspended_reason IS NOT NULL)",
    )
    .fetch_one(&admin.pool)
    .await
    .unwrap();
    assert_eq!(suspended, 0);
}
