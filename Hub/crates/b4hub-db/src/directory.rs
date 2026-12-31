//! The accounts of every org, for an operator to list and search. `users` and `devices` are under
//! row-level security, so each org is read in its own tenant transaction and two orgs may be read
//! moments apart. `orgs` and `user_identities` have none, and are read in the same transaction.

use sqlx::types::Uuid;

use crate::{orgs, Db, Result};

/// A user and the org they belong to.
#[derive(Debug, Clone, PartialEq, Eq, sqlx::FromRow)]
pub struct Account {
    pub org_id: Uuid,
    pub org_slug: String,
    pub org_name: String,
    pub user_id: Uuid,
    pub username: String,
    pub display_name: String,
    /// Empty for an account made by signing in, which has none of its own.
    pub email: String,
    /// The email address Apple gave for the user's Apple ID, often a relay; the oldest one's when
    /// they have several.
    pub apple_email: Option<String>,
    /// RFC 3339 in UTC with microseconds.
    pub created_at: String,
    /// The user or their org is suspended.
    pub suspended: bool,
    /// What [`find`] matched, for example `email` or `device name`; the first when several did.
    pub matched: Option<String>,
}

/// What to look for; `Default` is every account.
#[derive(Default)]
struct Filter {
    /// An `ILIKE` pattern.
    pattern: Option<String>,
    /// The id of a user, an org or a device.
    id: Option<Uuid>,
    user_id: Option<Uuid>,
}

/// The newest `limit` accounts, of one org when `org_id` is given.
pub async fn list(db: &Db, org_id: Option<Uuid>, limit: usize) -> Result<Vec<Account>> {
    match org_id {
        Some(org_id) => read_org(db, org_id, &Filter::default(), limit).await,
        None => read_every_org(db, &Filter::default(), limit).await,
    }
}

/// The newest `limit` accounts that `text` identifies: part of an email address, a name, a slug or
/// a device's name, in any case and with no wildcards, or the whole id of a user, org or device.
pub async fn find(db: &Db, text: &str, limit: usize) -> Result<Vec<Account>> {
    let filter = Filter {
        pattern: Some(containing(text)),
        id: Uuid::parse_str(text).ok(),
        user_id: None,
    };
    read_every_org(db, &filter, limit).await
}

/// One account; `None` when the org has no such user.
pub async fn account(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<Option<Account>> {
    let filter = Filter {
        user_id: Some(user_id),
        ..Filter::default()
    };
    Ok(read_org(db, org_id, &filter, 1).await?.pop())
}

/// The `ILIKE ... ESCAPE '\'` pattern for a value that contains `text` itself.
fn containing(text: &str) -> String {
    let literal = text
        .replace('\\', r"\\")
        .replace('%', r"\%")
        .replace('_', r"\_");
    format!("%{literal}%")
}

async fn read_every_org(db: &Db, filter: &Filter, limit: usize) -> Result<Vec<Account>> {
    let mut accounts = Vec::new();
    for (org_id, _) in orgs::list(db).await? {
        accounts.extend(read_org(db, org_id, filter, limit).await?);
    }
    // The order `read_org` uses; the times are all of one width, so they sort as text.
    accounts.sort_by(|a, b| {
        b.created_at
            .cmp(&a.created_at)
            .then(a.user_id.cmp(&b.user_id))
    });
    accounts.truncate(limit);
    Ok(accounts)
}

/// The org's newest `limit` accounts that pass `filter`.
async fn read_org(db: &Db, org_id: Uuid, filter: &Filter, limit: usize) -> Result<Vec<Account>> {
    let mut tx = db.tenant_tx(org_id).await?;
    let accounts = sqlx::query_as(
        r#"SELECT o.id AS org_id, o.slug AS org_slug, o.name AS org_name,
                  u.id AS user_id, u.username, u.display_name, COALESCE(u.email, '') AS email,
                  (SELECT i.apple_email FROM user_identities i
                   WHERE i.org_id = $1 AND i.user_id = u.id AND i.apple_email IS NOT NULL
                   ORDER BY i.created_at, i.id LIMIT 1) AS apple_email,
                  to_char(u.created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD"T"HH24:MI:SS.US"Z"')
                      AS created_at,
                  u.suspended_at IS NOT NULL OR o.suspended_at IS NOT NULL AS suspended,
                  m.matched
           FROM users u JOIN orgs o ON o.id = u.org_id
           CROSS JOIN LATERAL (SELECT CASE
               WHEN u.email ILIKE $2 ESCAPE '\' THEN 'email'
               WHEN u.username ILIKE $2 ESCAPE '\' THEN 'username'
               WHEN u.display_name ILIKE $2 ESCAPE '\' THEN 'display name'
               WHEN EXISTS (SELECT 1 FROM user_identities i
                            WHERE i.org_id = $1 AND i.user_id = u.id
                              AND i.apple_email ILIKE $2 ESCAPE '\') THEN 'apple email'
               WHEN o.slug ILIKE $2 ESCAPE '\' THEN 'org slug'
               WHEN o.name ILIKE $2 ESCAPE '\' THEN 'org name'
               WHEN EXISTS (SELECT 1 FROM devices d
                            WHERE d.org_id = $1 AND d.user_id = u.id
                              AND d.name ILIKE $2 ESCAPE '\') THEN 'device name'
               WHEN u.id = $3 THEN 'user id'
               WHEN o.id = $3 THEN 'org id'
               WHEN EXISTS (SELECT 1 FROM devices d
                            WHERE d.org_id = $1 AND d.user_id = u.id AND d.id = $3)
                   THEN 'device id'
               END AS matched) m
           WHERE u.org_id = $1
             AND ($2::text IS NULL OR m.matched IS NOT NULL)
             AND ($4::uuid IS NULL OR u.id = $4)
           ORDER BY u.created_at DESC, u.id LIMIT $5"#,
    )
    .bind(org_id)
    .bind(&filter.pattern)
    .bind(filter.id)
    .bind(filter.user_id)
    .bind(i64::try_from(limit).unwrap_or(i64::MAX))
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(accounts)
}
