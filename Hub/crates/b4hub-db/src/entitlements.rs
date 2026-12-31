//! Entitlement assignments (`entitlement_assignments`, tenant-private) and the hub's defaults
//! (`hub_settings`), resolved to what a user is allowed. Only the owner role may write either; the
//! serving role may also delete assignments, with their account.

use std::collections::BTreeMap;
use std::time::Duration;

use b4hub_core::entitlements::{resolve, spec, Allowance, Source, KEYS};
use sqlx::types::Uuid;
use sqlx::{PgExecutor, Postgres, Transaction};

use crate::{Db, Error, Result};

/// `{"<key>": <limit>}`: a non-negative integer, or null for unlimited. An absent key has no
/// default.
const DEFAULTS_KEY: &str = "default_entitlements";

/// The value of one entitlement for a user, and where it came from.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Effective {
    pub key: &'static str,
    pub allowance: Allowance,
    pub source: Source,
}

/// A stored assignment. `subject_user` is `None` when it is the whole org's.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Assignment {
    pub key: String,
    pub subject_user: Option<Uuid>,
    pub value: Allowance,
    /// RFC 3339 in UTC. It may be past: an expired assignment stays stored but does not apply.
    pub expires_at: Option<String>,
    /// Whether it had expired by the database's clock when it was read.
    pub expired: bool,
    pub note: Option<String>,
}

/// What the user is allowed: one entry per [`KEYS`] entry, in that order.
pub async fn effective(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<Vec<Effective>> {
    let mut tx = db.read_tx(org_id).await?;
    let effective = resolved(&mut tx, org_id, user_id, None).await?;
    tx.commit().await?;
    Ok(effective)
}

/// The user's allowance for `key`, read inside the caller's tenant transaction.
pub(crate) async fn effective_in(
    tx: &mut Transaction<'_, Postgres>,
    org_id: Uuid,
    user_id: Uuid,
    key: &'static str,
) -> Result<Allowance> {
    resolved(tx, org_id, user_id, Some(key))
        .await?
        .first()
        .map(|effective| effective.allowance)
        .ok_or_else(|| Error::UnknownEntitlement(key.to_string()))
}

/// Resolves `only`, or every known key when it is `None`.
async fn resolved(
    tx: &mut Transaction<'_, Postgres>,
    org_id: Uuid,
    user_id: Uuid,
    only: Option<&str>,
) -> Result<Vec<Effective>> {
    let live: Vec<(String, Option<Uuid>, Option<i64>)> = sqlx::query_as(
        "SELECT key, user_id, value FROM entitlement_assignments \
         WHERE org_id = $1 AND (user_id = $2 OR user_id IS NULL) \
           AND ($3::text IS NULL OR key = $3) \
           AND (expires_at IS NULL OR expires_at > now())",
    )
    .bind(org_id)
    .bind(user_id)
    .bind(only)
    .fetch_all(&mut **tx)
    .await?;
    for (key, _, _) in &live {
        if spec(key).is_none() {
            tracing::warn!(key, "ignoring an assignment of an unknown entitlement");
        }
    }
    let assigned = |key: &str, subject: Option<Uuid>| {
        live.iter()
            .find(|(k, user, _)| k == key && *user == subject)
            .map(|(_, _, value)| Allowance::from_stored(*value))
    };
    let defaults = defaults_in(&mut **tx).await?;
    Ok(KEYS
        .iter()
        .filter(|spec| only.is_none_or(|key| key == spec.key))
        .map(|spec| {
            let (allowance, source) = resolve(
                spec,
                assigned(spec.key, Some(user_id)),
                assigned(spec.key, None),
                defaults.get(spec.key).copied(),
            );
            Effective {
                key: spec.key,
                allowance,
                source,
            }
        })
        .collect())
}

/// Gives `key` a value for a user, or for the whole org when `user_id` is `None`, replacing any
/// assignment that subject already has for it. It lapses `expires_in` from the database's now.
pub async fn assign(
    db: &Db,
    org_id: Uuid,
    user_id: Option<Uuid>,
    key: &str,
    value: Allowance,
    expires_in: Option<Duration>,
    note: Option<&str>,
) -> Result<()> {
    known(key)?;
    let value = match value {
        Allowance::Unlimited => None,
        Allowance::Limit(limit) => {
            Some(i64::try_from(limit).map_err(|e| sqlx::Error::Encode(Box::new(e)))?)
        }
    };
    let mut tx = db.tenant_tx(org_id).await?;
    sqlx::query(
        "INSERT INTO entitlement_assignments (org_id, user_id, key, value, expires_at, note) \
         VALUES ($1, $2, $3, $4, now() + make_interval(secs => $5), $6) \
         ON CONFLICT (org_id, user_id, key) DO UPDATE \
         SET value = EXCLUDED.value, expires_at = EXCLUDED.expires_at, note = EXCLUDED.note",
    )
    .bind(org_id)
    .bind(user_id)
    .bind(key)
    .bind(value)
    .bind(expires_in.map(|d| d.as_secs_f64()))
    .bind(note)
    .execute(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(())
}

/// Removes the subject's assignment of `key`; false when there was none. `key` may be one this
/// build does not know, so a stale assignment can be cleared.
pub async fn remove(db: &Db, org_id: Uuid, user_id: Option<Uuid>, key: &str) -> Result<bool> {
    let mut tx = db.tenant_tx(org_id).await?;
    let removed = sqlx::query(
        "DELETE FROM entitlement_assignments \
         WHERE org_id = $1 AND user_id IS NOT DISTINCT FROM $2 AND key = $3",
    )
    .bind(org_id)
    .bind(user_id)
    .bind(key)
    .execute(&mut *tx)
    .await?
    .rows_affected();
    tx.commit().await?;
    Ok(removed > 0)
}

/// Every stored assignment that names the user or their whole org, expired ones included, by key
/// with the user's own first.
pub async fn list(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<Vec<Assignment>> {
    type Row = (
        String,
        Option<Uuid>,
        Option<i64>,
        Option<String>,
        bool,
        Option<String>,
    );
    let mut tx = db.tenant_tx(org_id).await?;
    let rows: Vec<Row> = sqlx::query_as(
        "SELECT key, user_id, value, \
                to_char(expires_at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"'), \
                COALESCE(expires_at <= now(), false), note \
         FROM entitlement_assignments \
         WHERE org_id = $1 AND (user_id = $2 OR user_id IS NULL) \
         ORDER BY key, user_id NULLS LAST",
    )
    .bind(org_id)
    .bind(user_id)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(rows
        .into_iter()
        .map(
            |(key, subject_user, value, expires_at, expired, note)| Assignment {
                key,
                subject_user,
                value: Allowance::from_stored(value),
                expires_at,
                expired,
                note,
            },
        )
        .collect())
}

/// The hub's default for each known key that has one. A malformed stored value is a database
/// error, never "unlimited"; a key this build does not know is skipped with a warning.
pub async fn defaults(db: &Db) -> Result<BTreeMap<String, Allowance>> {
    defaults_in(&db.pool).await
}

async fn defaults_in(executor: impl PgExecutor<'_>) -> Result<BTreeMap<String, Allowance>> {
    let stored: Option<serde_json::Value> =
        sqlx::query_scalar("SELECT value FROM hub_settings WHERE key = $1")
            .bind(DEFAULTS_KEY)
            .fetch_optional(executor)
            .await?;
    let Some(stored) = stored else {
        return Ok(BTreeMap::new());
    };
    let mut defaults = BTreeMap::new();
    for (key, value) in stored.as_object().ok_or_else(not_an_object)? {
        if spec(key).is_none() {
            tracing::warn!(key, "ignoring the default of an unknown entitlement");
            continue;
        }
        let limit: Option<u64> =
            serde_json::from_value(value.clone()).map_err(|e| sqlx::Error::Decode(Box::new(e)))?;
        let allowance = limit.map_or(Allowance::Unlimited, Allowance::Limit);
        defaults.insert(key.clone(), allowance);
    }
    Ok(defaults)
}

/// Sets the hub's default for `key`, or removes it when `value` is `None` (then `key` may be one
/// this build does not know). False when there was no default to remove, and nothing changed. Only
/// the owner role may write the table.
pub async fn set_default(db: &Db, key: &str, value: Option<Allowance>) -> Result<bool> {
    // Each statement edits the one key in place, so concurrent edits of two keys both survive.
    let mut tx = db.untenanted_tx().await?;
    let is_object: Option<bool> = match value {
        Some(value) => {
            known(key)?;
            sqlx::query_scalar(
                "INSERT INTO hub_settings AS s (key, value, updated_at) \
                 VALUES ($1, jsonb_build_object($2::text, $3::jsonb), now()) \
                 ON CONFLICT (key) DO UPDATE \
                 SET value = s.value || EXCLUDED.value, updated_at = now() \
                 RETURNING jsonb_typeof(value) = 'object'",
            )
            .bind(DEFAULTS_KEY)
            .bind(key)
            .bind(value.to_json())
            .fetch_optional(&mut *tx)
            .await?
        }
        None => {
            // Locked, so the answer still holds for the update.
            let had: Option<bool> = sqlx::query_scalar(
                "SELECT value ? $2 FROM hub_settings \
                 WHERE key = $1 AND jsonb_typeof(value) = 'object' FOR UPDATE",
            )
            .bind(DEFAULTS_KEY)
            .bind(key)
            .fetch_optional(&mut *tx)
            .await?;
            if had == Some(false) {
                return Ok(false);
            }
            // A value that is not an object reaches this too, and is refused below.
            sqlx::query_scalar(
                "UPDATE hub_settings SET value = value - $2::text, updated_at = now() \
                 WHERE key = $1 RETURNING jsonb_typeof(value) = 'object'",
            )
            .bind(DEFAULTS_KEY)
            .bind(key)
            .fetch_optional(&mut *tx)
            .await?
        }
    };
    // Dropping the transaction leaves a malformed value as it was.
    if is_object == Some(false) {
        return Err(not_an_object().into());
    }
    tx.commit().await?;
    // No row at all: there were no defaults to remove one from.
    Ok(is_object.is_some())
}

fn known(key: &str) -> Result<()> {
    match spec(key) {
        Some(_) => Ok(()),
        None => Err(Error::UnknownEntitlement(key.to_string())),
    }
}

fn not_an_object() -> sqlx::Error {
    sqlx::Error::Decode("the stored default entitlements are not a JSON object".into())
}
