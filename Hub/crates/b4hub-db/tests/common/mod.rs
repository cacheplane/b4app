//! Helpers shared by the database integration tests. Run with `source <(./scripts/test-db.sh)`
//! first; `#[sqlx::test]` creates one database per test.

#![allow(dead_code)]

use std::time::Duration;

use b4hub_core::change::{table_spec, Change, ChangeOp, SYNCED_TABLES};
use b4hub_core::entitlements::{Allowance, Source, STORAGE_RETAINED_BYTES};
use b4hub_db::devices::{self, AuthedDevice, Platform};
use b4hub_db::{changes, entitlements, orgs, Db};
use serde_json::{json, Value};
use sqlx::types::Uuid;
use sqlx::{PgConnection, PgPool};
use url::Url;

/// The password the tests give the `b4hub_app` role.
pub const APP_PASSWORD: &str = "pw-test";

/// The test pool's database, reached as the `DATABASE_URL` user.
pub fn admin_url(pool: &PgPool) -> String {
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

/// The same database reached as `user`.
pub fn url_as(pool: &PgPool, user: &str, password: &str) -> String {
    let mut url = Url::parse(&admin_url(pool)).unwrap();
    url.set_username(user).unwrap();
    url.set_password(Some(password)).unwrap();
    url.to_string()
}

/// The same database reached as the application role.
pub fn app_url(pool: &PgPool, password: &str) -> String {
    url_as(pool, "b4hub_app", password)
}

/// Migrates the test database and provisions `b4hub_app`, then returns a handle connected as the
/// owner (the `DATABASE_URL` user) and one connected as `b4hub_app`.
pub async fn migrated(pool: &PgPool) -> (Db, Db) {
    let admin_url = admin_url(pool);
    let app_url = app_url(pool, APP_PASSWORD);
    b4hub_db::migrate::run(&admin_url, &app_url).await.unwrap();
    let admin = Db::connect(&admin_url).await.unwrap();
    let app = Db::connect(&app_url).await.unwrap();
    (admin, app)
}

/// Seeds `username` in the org `org_slug` and enrolls one macOS device for them through the real
/// enrollment path.
pub async fn enrolled_in(admin: &Db, app: &Db, org_slug: &str, username: &str) -> AuthedDevice {
    enrolled_in_as(admin, app, org_slug, username, "macos").await
}

/// Like [`enrolled_in`], for a device of `platform` (`macos`, `ios` or `cli`). Enrolling the same
/// user again adds another device of theirs.
pub async fn enrolled_in_as(
    admin: &Db,
    app: &Db,
    org_slug: &str,
    username: &str,
    platform: &str,
) -> AuthedDevice {
    let seeded = orgs::seed(
        admin,
        org_slug,
        org_slug,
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
    let enrolled = devices::redeem(app, &code, "test device", platform)
        .await
        .unwrap();
    AuthedDevice {
        org_id: enrolled.org_id,
        user_id: enrolled.user_id,
        device_id: enrolled.device_id,
        platform: Platform::parse(platform).expect("a platform the devices table accepts"),
    }
}

/// A device of `username` in the org `cacheplane`, of `platform`.
pub async fn enrolled_as(admin: &Db, app: &Db, username: &str, platform: &str) -> AuthedDevice {
    enrolled_in_as(admin, app, "cacheplane", username, platform).await
}

/// A device of `username` in the org `cacheplane`.
pub async fn enrolled(admin: &Db, app: &Db, username: &str) -> AuthedDevice {
    enrolled_in(admin, app, "cacheplane", username).await
}

/// The shared wire fixture, exactly as the Mac would record it.
pub fn fixture() -> Vec<Change> {
    serde_json::from_str(include_str!(
        "../../../../../Tests/Fixtures/sync/changes.json"
    ))
    .unwrap()
}

/// The fixture after the coordinator's upload filter, applied by hand: `connections.authReference`,
/// `localServerId` and `target` blanked, and a `displayItems.payload` over 1 MiB replaced by its
/// truncation marker.
pub fn filtered_fixture() -> Vec<Change> {
    let mut changes = fixture();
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

/// An insert of the whole row `value`, as a device records it.
pub fn insert(seq: i64, table: &str, row: &str, value: Value) -> Change {
    Change {
        device_seq: seq,
        wall: 1_761_900_000_000 + seq,
        table: table.into(),
        row_id: row.into(),
        op: ChangeOp::Insert,
        column: None,
        value: Some(value),
        hlc: None,
    }
}

/// An update of one column.
pub fn update(seq: i64, table: &str, row: &str, column: &str, value: Option<Value>) -> Change {
    Change {
        op: ChangeOp::Update,
        column: Some(column.into()),
        value,
        ..insert(seq, table, row, Value::Null)
    }
}

/// A delete of the row.
pub fn delete(seq: i64, table: &str, row: &str) -> Change {
    Change {
        op: ChangeOp::Delete,
        value: None,
        ..insert(seq, table, row, Value::Null)
    }
}

/// One row's columns as JSON (`null` when the row is absent), read under `who`'s tenant context.
pub async fn row(app: &Db, who: &AuthedDevice, table: &str, key: &str, id: &str) -> Option<Value> {
    let mut tx = app.tenant_tx(who.org_id).await.unwrap();
    let found: Option<Value> = sqlx::query_scalar(&format!(
        "SELECT to_jsonb(t) FROM \"{table}\" t WHERE org_id = $1 AND \"{key}\" = $2"
    ))
    .bind(who.org_id)
    .bind(id)
    .fetch_optional(&mut *tx)
    .await
    .unwrap();
    tx.commit().await.unwrap();
    found
}

/// A thread's life, one push per batch: inserted (with its connection), retitled, deleted, and
/// inserted again.
pub fn lifecycle_batches() -> Vec<Vec<Change>> {
    let thread = |title: &str| json!({"id": "thread-1", "connectionId": "conn-1", "title": title});
    vec![
        vec![
            insert(
                1,
                "connections",
                "conn-1",
                json!({"id": "conn-1", "kind": "codex"}),
            ),
            insert(2, "threads", "thread-1", thread("Original")),
        ],
        vec![update(
            3,
            "threads",
            "thread-1",
            "title",
            Some(json!("A rather longer title")),
        )],
        vec![delete(4, "threads", "thread-1")],
        vec![insert(5, "threads", "thread-1", thread("Back"))],
    ]
}

/// What a device that has pushed [`fixture`] pushes next: two new threads on its connection.
pub fn second_batch() -> Vec<Change> {
    [(18, "thread-2"), (19, "thread-3")]
        .map(|(seq, id)| {
            let thread = json!({"id": id, "connectionId": "conn-1", "title": "Another"});
            insert(seq, "threads", id, thread)
        })
        .to_vec()
}

/// The newest `hub_seq` in the feed of `device`'s org; zero when the feed is empty.
pub async fn max_hub_seq(app: &Db, device: &AuthedDevice) -> i64 {
    let mut tx = app.tenant_tx(device.org_id).await.unwrap();
    let newest = sqlx::query_scalar("SELECT COALESCE(max(hub_seq), 0) FROM changes")
        .fetch_one(&mut *tx)
        .await
        .unwrap();
    tx.rollback().await.unwrap();
    newest
}

/// Pushes the shared fixture as `device`.
pub async fn push_fixture(app: &Db, device: &AuthedDevice) {
    let batch = fixture();
    let outcome = changes::push(app, device, &batch).await.unwrap();
    assert_eq!(
        outcome.accepted_through,
        batch.last().expect("the fixture has changes").device_seq
    );
}

/// The bytes `user_usage` records for `device`'s user, read under its tenant context; zero when
/// the user has no row.
pub async fn stored_bytes(app: &Db, device: &AuthedDevice) -> i64 {
    let mut tx = app.tenant_tx(device.org_id).await.unwrap();
    let stored: Option<i64> =
        sqlx::query_scalar("SELECT stored_bytes FROM user_usage WHERE user_id = $1")
            .bind(device.user_id)
            .fetch_optional(&mut *tx)
            .await
            .unwrap();
    tx.rollback().await.unwrap();
    stored.unwrap_or(0)
}

/// Overwrites what `user_usage` records for `device`'s user, creating the row if there is none.
pub async fn set_stored_bytes(app: &Db, device: &AuthedDevice, bytes: i64) {
    let mut tx = app.tenant_tx(device.org_id).await.unwrap();
    sqlx::query(
        "INSERT INTO user_usage (org_id, user_id, stored_bytes) VALUES ($1, $2, $3) \
         ON CONFLICT (org_id, user_id) DO UPDATE SET stored_bytes = EXCLUDED.stored_bytes",
    )
    .bind(device.org_id)
    .bind(device.user_id)
    .bind(bytes)
    .execute(&mut *tx)
    .await
    .unwrap();
    tx.commit().await.unwrap();
}

/// What `device`'s user really stores: `b4hub_row_bytes` summed over every synced table. `admin`
/// is the cluster superuser, which bypasses row-level security.
pub async fn sum_row_bytes(admin: &Db, device: &AuthedDevice) -> i64 {
    let mut total = 0;
    for table in SYNCED_TABLES {
        total += sqlx::query_scalar::<_, i64>(&format!(
            "SELECT COALESCE(sum(b4hub_row_bytes(to_jsonb(t))), 0)::bigint FROM \"{table}\" t \
             WHERE org_id = $1 AND user_id = $2"
        ))
        .bind(device.org_id)
        .bind(device.user_id)
        .fetch_one(&admin.pool)
        .await
        .unwrap();
    }
    total
}

/// Inserts a row holding only its key and tenancy columns into the synced `table` for `device`.
pub async fn insert_bare_row(conn: &mut PgConnection, device: &AuthedDevice, table: &str) {
    let key = table_spec(table).expect("a synced table").key;
    sqlx::query(&format!(
        "INSERT INTO \"{table}\" (\"{key}\", org_id, user_id, device_id, owner_device_id) \
         VALUES ($1, $2, $3, $4, $4)"
    ))
    .bind(format!("bare-{}", device.user_id))
    .bind(device.org_id)
    .bind(device.user_id)
    .bind(device.device_id)
    .execute(conn)
    .await
    .unwrap();
}

/// Retitles `device`'s threads the way a data migration on a hosted hub would: as a table owner
/// that is not a superuser, with `FORCE` lifted on `threads` only and no tenant set. The tables'
/// own owner here is the superuser, whom row-level security never stops, so a role made for this
/// owns `threads` and `user_usage` while the update runs.
pub async fn owner_touches_a_thread_without_tenant(admin: &Db, device: &AuthedDevice) {
    let role = format!("b4hub_owner_{}", b4hub_core::ids::new_uuid().simple());
    let mut tx = admin.pool.begin().await.unwrap();
    let owner: String = sqlx::query_scalar("SELECT current_user::text")
        .fetch_one(&mut *tx)
        .await
        .unwrap();
    for statement in [
        format!("CREATE ROLE {role} NOSUPERUSER NOBYPASSRLS"),
        format!("ALTER TABLE \"threads\" OWNER TO {role}"),
        format!("ALTER TABLE user_usage OWNER TO {role}"),
        format!("SET LOCAL ROLE {role}"),
        "ALTER TABLE \"threads\" NO FORCE ROW LEVEL SECURITY".into(),
    ] {
        sqlx::query(&statement).execute(&mut *tx).await.unwrap();
    }
    let touched = sqlx::query("UPDATE \"threads\" SET \"title\" = 'x' WHERE user_id = $1")
        .bind(device.user_id)
        .execute(&mut *tx)
        .await
        .unwrap()
        .rows_affected();
    assert!(touched > 0, "the fixture has a thread");
    for statement in [
        "ALTER TABLE \"threads\" FORCE ROW LEVEL SECURITY".into(),
        "RESET ROLE".into(),
        format!("ALTER TABLE \"threads\" OWNER TO \"{owner}\""),
        format!("ALTER TABLE user_usage OWNER TO \"{owner}\""),
        format!("DROP ROLE {role}"),
    ] {
        sqlx::query(&statement).execute(&mut *tx).await.unwrap();
    }
    tx.commit().await.unwrap();
}

/// The owner [`migrated_through_then_pushed`] and [`migrate_to_latest`] migrate as. It is not a
/// superuser, so forced row-level security applies to it as it does on a hosted hub.
const OWNER: (&str, &str) = ("b4hub_test_owner", "owner-pw");

/// Migrates only through version `through`, then stores one row in every synced table for a new
/// device, the thread soft-deleted. The rows are written directly rather than pushed, because
/// today's push may need tables a hub at `through` does not have. Returns the superuser's handle,
/// the application role's, and the device.
pub async fn migrated_through_then_pushed(pool: &PgPool, through: i64) -> (Db, Db, AuthedDevice) {
    let (owner, password) = OWNER;
    for statement in [
        format!(
            "DO $$ BEGIN CREATE ROLE {owner} LOGIN CREATEROLE PASSWORD '{password}'; \
             EXCEPTION WHEN duplicate_object OR unique_violation THEN NULL; END $$"
        ),
        format!(
            "DO $$ BEGIN CREATE ROLE b4hub_app LOGIN NOSUPERUSER NOBYPASSRLS \
             PASSWORD '{APP_PASSWORD}'; \
             EXCEPTION WHEN duplicate_object OR unique_violation THEN NULL; END $$"
        ),
        format!("GRANT b4hub_app TO {owner} WITH ADMIN OPTION"),
        format!("GRANT ALL ON SCHEMA public TO {owner}"),
    ] {
        sqlx::query(&statement).execute(pool).await.unwrap();
    }

    let mut migrator = sqlx::migrate!("./migrations");
    migrator
        .migrations
        .to_mut()
        .retain(|migration| migration.version <= through);
    let as_owner = Db::connect(&url_as(pool, owner, password)).await.unwrap();
    migrator.run(&as_owner.pool).await.unwrap();
    sqlx::query("GRANT SELECT, INSERT, UPDATE, DELETE ON ALL TABLES IN SCHEMA public TO b4hub_app")
        .execute(&as_owner.pool)
        .await
        .unwrap();
    as_owner.pool.close().await;

    let admin = Db::connect(&admin_url(pool)).await.unwrap();
    let app = Db::connect(&app_url(pool, APP_PASSWORD)).await.unwrap();
    let device = enrolled(&admin, &app, "ada").await;
    let mut tx = admin.pool.begin().await.unwrap();
    for table in SYNCED_TABLES {
        insert_bare_row(&mut tx, &device, table).await;
    }
    sqlx::query("UPDATE \"threads\" SET deleted_at = now()")
        .execute(&mut *tx)
        .await
        .unwrap();
    tx.commit().await.unwrap();
    (admin, app, device)
}

/// Applies what [`migrated_through_then_pushed`] left out, through the hub's own runner and as the
/// same owner.
pub async fn migrate_to_latest(pool: &PgPool) {
    try_migrate_to_latest(pool).await.unwrap();
}

/// [`migrate_to_latest`], returning the runner's error.
pub async fn try_migrate_to_latest(pool: &PgPool) -> b4hub_db::Result<()> {
    let (owner, password) = OWNER;
    b4hub_db::migrate::run(&url_as(pool, owner, password), &app_url(pool, APP_PASSWORD)).await
}

/// Assigns `device`'s user a `storage.retainedBytes` of `value`.
pub async fn assign_user_ceiling(admin: &Db, device: &AuthedDevice, value: i64) {
    entitlements::assign(
        admin,
        device.org_id,
        Some(device.user_id),
        STORAGE_RETAINED_BYTES,
        Allowance::from_stored(Some(value)),
        None,
        None,
    )
    .await
    .unwrap();
}

/// The effective `storage.retainedBytes` of `device`'s user, and where it came from.
pub async fn retained(app: &Db, device: &AuthedDevice) -> (Allowance, Source) {
    entitlements::effective(app, device.org_id, device.user_id)
        .await
        .unwrap()
        .into_iter()
        .find(|e| e.key == STORAGE_RETAINED_BYTES)
        .map(|e| (e.allowance, e.source))
        .unwrap()
}

/// The rows of `table` in every org; `admin` is the cluster superuser, which bypasses row-level
/// security.
pub async fn count_rows_any_tenant(admin: &Db, table: &str) -> i64 {
    sqlx::query_scalar(&format!("SELECT count(*) FROM \"{table}\""))
        .fetch_one(&admin.pool)
        .await
        .unwrap()
}

/// Deletes an org as the release before 0027 does. During a rolling deploy that release still
/// serves a migrated database, so this list is that release's and never follows `ORG_TABLES`.
pub async fn delete_org_as_previous_release(app: &Db, org_id: Uuid) -> b4hub_db::Result<()> {
    const TABLES: [&str; 23] = [
        "notifications_sent",
        "changes",
        "column_clocks",
        "org_sync_horizons",
        "connectionUsage",
        "connections",
        "threads",
        "turns",
        "displayItems",
        "runtimeRequests",
        "backgroundTasks",
        "drafts",
        "viewSettings",
        "environmentFolders",
        "environments",
        "auth_handoffs",
        "pairing_mints",
        "user_identities",
        "enrollment_codes",
        "push_tokens",
        "step_up_grants",
        "device_tokens",
        "devices",
    ];
    let mut tx = app.tenant_tx(org_id).await?;
    for table in TABLES {
        sqlx::query(&format!("DELETE FROM \"{table}\" WHERE org_id = $1"))
            .bind(org_id)
            .execute(&mut *tx)
            .await?;
    }
    for statement in [
        "DELETE FROM user_links WHERE user_id IN (SELECT id FROM users WHERE org_id = $1)",
        "DELETE FROM users WHERE org_id = $1",
        "DELETE FROM orgs WHERE id = $1",
    ] {
        sqlx::query(statement)
            .bind(org_id)
            .execute(&mut *tx)
            .await?;
    }
    tx.commit().await?;
    Ok(())
}
