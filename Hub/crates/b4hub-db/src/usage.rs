//! The bytes the hub stores for each user (`user_usage`). The `meter_row` triggers of
//! `0027_entitlements.sql` keep the number in the transaction that writes a synced row; this
//! module reads it and recounts it from the rows. It also reads the totals the project server
//! keeps.

use std::time::Duration;

use b4hub_core::change::SYNCED_TABLES;
use sqlx::types::Uuid;
use sqlx::{Postgres, Transaction};

use crate::changes::lock_org;
use crate::{orgs, Db, Result};

/// What the hub records for a user; zero, never recounted, when it has recorded nothing.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Usage {
    /// Below zero only when it drifted; the next recount corrects it.
    pub stored_bytes: i64,
    /// RFC 3339 in UTC.
    pub recounted_at: Option<String>,
}

/// What the project server records for the projects a user owns.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ProjectUsage {
    pub count: i64,
    pub retained_bytes: i64,
}

/// What a read of the project server's totals found. Its schema (`Preview/hub/schema.sql`) is
/// optional and not one of the hub's migrations, so neither the table nor the right to read it
/// is a given.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ProjectTotals {
    NotInstalled,
    /// Installed, but this role may not use the schema or select from the table.
    NotReadable,
    Known(ProjectUsage),
}

/// A user whose recorded number a recount found wrong, and corrected.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Drift {
    pub user_id: Uuid,
    pub recorded: i64,
    pub actual: i64,
}

/// One of the users the hub stores the most for.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Largest {
    pub org_slug: String,
    pub user_id: Uuid,
    pub username: String,
    pub stored_bytes: i64,
}

/// What the hub stores for the user, and when that was last recounted.
pub async fn usage(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<Usage> {
    let mut tx = db.tenant_tx(org_id).await?;
    let row: Option<(i64, Option<String>)> = sqlx::query_as(
        "SELECT stored_bytes, \
                to_char(recounted_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"') \
         FROM user_usage WHERE org_id = $1 AND user_id = $2",
    )
    .bind(org_id)
    .bind(user_id)
    .fetch_optional(&mut *tx)
    .await?;
    tx.commit().await?;
    let (stored_bytes, recounted_at) = row.unwrap_or((0, None));
    Ok(Usage {
        stored_bytes,
        recounted_at,
    })
}

/// What the project server holds for the user; zeros when it has recorded nothing.
pub async fn project_usage(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<ProjectTotals> {
    let mut tx = db.tenant_tx(org_id).await?;
    // Found in the catalogs, which every role can read: `to_regclass` is an error, not null, for a
    // role without USAGE on the schema.
    let readable: Option<bool> = sqlx::query_scalar(
        "SELECT has_schema_privilege(current_user, n.oid, 'USAGE') \
            AND has_table_privilege(current_user, c.oid, 'SELECT') \
         FROM pg_class c JOIN pg_namespace n ON n.oid = c.relnamespace \
         WHERE n.nspname = 'b4projects' AND c.relname = 'usage' AND c.relkind = 'r'",
    )
    .fetch_optional(&mut *tx)
    .await?;
    if readable != Some(true) {
        tx.commit().await?;
        return Ok(match readable {
            None => ProjectTotals::NotInstalled,
            Some(_) => ProjectTotals::NotReadable,
        });
    }
    let row: Option<(i64, i64)> = sqlx::query_as(
        "SELECT project_count, retained_bytes FROM b4projects.usage \
         WHERE org_id = $1 AND owner_id = $2",
    )
    .bind(org_id)
    .bind(user_id)
    .fetch_optional(&mut *tx)
    .await?;
    tx.commit().await?;
    let (count, retained_bytes) = row.unwrap_or((0, 0));
    Ok(ProjectTotals::Known(ProjectUsage {
        count,
        retained_bytes,
    }))
}

/// The user's stored bytes, read inside the caller's tenant transaction.
pub(crate) async fn stored_bytes_in(
    tx: &mut Transaction<'_, Postgres>,
    org_id: Uuid,
    user_id: Uuid,
) -> Result<i64> {
    let stored: Option<i64> = sqlx::query_scalar(
        "SELECT stored_bytes FROM user_usage WHERE org_id = $1 AND user_id = $2",
    )
    .bind(org_id)
    .bind(user_id)
    .fetch_optional(&mut **tx)
    .await?;
    Ok(stored.unwrap_or(0))
}

/// Recomputes the stored bytes of every user of the org from the synced rows, writes the true
/// numbers with the time, and returns only the users whose recorded number was wrong, by id.
///
/// Takes the org's push lock for its one transaction, so no push moves a number, or a row, while
/// it counts.
pub async fn recount(db: &Db, org_id: Uuid) -> Result<Vec<Drift>> {
    Ok(recount_unless(db, org_id, None).await?.unwrap_or_default())
}

/// [`recount`], unless the org was recounted within `fresh_for`: then `None`, and nothing is read
/// or written. The age is read after the push lock is taken, so of two instances that start
/// together the second waits for the first's recount and then skips its own.
///
/// An org is as old as its newest `recounted_at`. One with no usage row has never been recounted
/// and is always counted, which costs little: it has no synced row either, or it would have one.
pub async fn recount_if_stale(
    db: &Db,
    org_id: Uuid,
    fresh_for: Duration,
) -> Result<Option<Vec<Drift>>> {
    recount_unless(db, org_id, Some(fresh_for)).await
}

async fn recount_unless(
    db: &Db,
    org_id: Uuid,
    fresh_for: Option<Duration>,
) -> Result<Option<Vec<Drift>>> {
    // The same sum the triggers keep: `b4hub_row_bytes` of every row, soft-deleted ones included.
    let per_table = SYNCED_TABLES
        .map(|table| {
            format!(
                "SELECT user_id, b4hub_row_bytes(to_jsonb(t)) AS bytes \
                 FROM \"{table}\" t WHERE org_id = $1"
            )
        })
        .join(" UNION ALL ");
    // Every part reads the snapshot from before the write, so `recorded` is the old number.
    let sql = format!(
        "WITH stored AS ( \
             SELECT user_id, sum(bytes)::bigint AS actual FROM ({per_table}) r GROUP BY user_id \
         ), counted AS ( \
             SELECT user_id, COALESCE(u.stored_bytes, 0) AS recorded, \
                    COALESCE(s.actual, 0) AS actual \
             FROM stored s \
             FULL JOIN (SELECT user_id, stored_bytes FROM user_usage WHERE org_id = $1) u \
                 USING (user_id) \
         ), written AS ( \
             INSERT INTO user_usage (org_id, user_id, stored_bytes, recounted_at) \
             SELECT $1, user_id, actual, now() FROM counted \
             ON CONFLICT (org_id, user_id) DO UPDATE \
             SET stored_bytes = EXCLUDED.stored_bytes, recounted_at = EXCLUDED.recounted_at \
         ) \
         SELECT user_id, recorded, actual FROM counted WHERE recorded <> actual ORDER BY user_id"
    );
    let mut tx = db.tenant_tx(org_id).await?;
    lock_org(&mut tx, org_id).await?;
    if let Some(fresh_for) = fresh_for {
        let fresh: bool = sqlx::query_scalar(
            "SELECT COALESCE(max(recounted_at) > now() - make_interval(secs => $2), false) \
             FROM user_usage WHERE org_id = $1",
        )
        .bind(org_id)
        .bind(fresh_for.as_secs_f64())
        .fetch_one(&mut *tx)
        .await?;
        if fresh {
            return Ok(None);
        }
    }
    let drift: Vec<(Uuid, i64, i64)> = sqlx::query_as(&sql)
        .bind(org_id)
        .fetch_all(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Some(
        drift
            .into_iter()
            .map(|(user_id, recorded, actual)| Drift {
                user_id,
                recorded,
                actual,
            })
            .collect(),
    ))
}

/// The `limit` users the hub stores the most for, largest first. Each org is read in its own
/// tenant transaction, so the numbers of two orgs may be moments apart.
pub async fn largest(db: &Db, limit: usize) -> Result<Vec<Largest>> {
    let mut largest = Vec::new();
    for (org_id, org_slug) in orgs::list(db).await? {
        let mut tx = db.tenant_tx(org_id).await?;
        let rows: Vec<(Uuid, String, i64)> = sqlx::query_as(
            "SELECT u.id, u.username, s.stored_bytes \
             FROM user_usage s JOIN users u ON u.org_id = s.org_id AND u.id = s.user_id \
             WHERE s.org_id = $1 ORDER BY s.stored_bytes DESC, u.username LIMIT $2",
        )
        .bind(org_id)
        .bind(i64::try_from(limit).unwrap_or(i64::MAX))
        .fetch_all(&mut *tx)
        .await?;
        tx.commit().await?;
        largest.extend(
            rows.into_iter()
                .map(|(user_id, username, stored_bytes)| Largest {
                    org_slug: org_slug.clone(),
                    user_id,
                    username,
                    stored_bytes,
                }),
        );
    }
    // Stable, so equal users keep the order of their orgs.
    largest.sort_by_key(|user| std::cmp::Reverse(user.stored_bytes));
    largest.truncate(limit);
    Ok(largest)
}
