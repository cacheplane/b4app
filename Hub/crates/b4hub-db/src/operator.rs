//! The record of what operators did (`operator_actions`). Only the owner role may read or write it;
//! the serving role has no privilege on the table. A record has no foreign keys, so it outlives the
//! account it names.

use b4hub_core::ids::new_uuid;
use sqlx::types::Uuid;

use crate::{Db, Result};

/// The account an action was on: an org, a user of one, or neither for a hub-wide action. The slug
/// and username are kept as they were, so the record still reads once the account is gone.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Subject {
    pub org_id: Option<Uuid>,
    pub org_slug: Option<String>,
    pub user_id: Option<Uuid>,
    pub username: Option<String>,
}

/// A stored action.
#[derive(Debug, Clone, PartialEq)]
pub struct Recorded {
    /// RFC 3339 in UTC.
    pub at: String,
    pub operator: String,
    pub action: String,
    pub org_slug: Option<String>,
    pub username: Option<String>,
    pub org_id: Option<Uuid>,
    pub user_id: Option<Uuid>,
    pub detail: serde_json::Value,
}

/// Records that `operator` did `action` to `subject`. The record is kept for good, so `detail` must
/// hold no email address and no secret.
pub async fn record(
    db: &Db,
    operator: &str,
    action: &str,
    subject: &Subject,
    detail: &serde_json::Value,
) -> Result<()> {
    sqlx::query(
        "INSERT INTO operator_actions \
             (id, operator, action, org_id, org_slug, user_id, username, detail) \
         VALUES ($1, $2, $3, $4, $5, $6, $7, $8)",
    )
    .bind(new_uuid())
    .bind(operator)
    .bind(action)
    .bind(subject.org_id)
    .bind(&subject.org_slug)
    .bind(subject.user_id)
    .bind(&subject.username)
    .bind(detail)
    .execute(&db.pool)
    .await?;
    Ok(())
}

/// The latest `limit` actions, newest first, on `org_id` and on `user_id` where given.
pub async fn list(
    db: &Db,
    org_id: Option<Uuid>,
    user_id: Option<Uuid>,
    limit: usize,
) -> Result<Vec<Recorded>> {
    type Row = (
        String,
        String,
        String,
        Option<String>,
        Option<String>,
        Option<Uuid>,
        Option<Uuid>,
        serde_json::Value,
    );
    let rows: Vec<Row> = sqlx::query_as(
        "SELECT to_char(at AT TIME ZONE 'UTC', 'YYYY-MM-DD\"T\"HH24:MI:SS.US\"Z\"'), \
                operator, action, org_slug, username, org_id, user_id, detail \
         FROM operator_actions \
         WHERE ($1::uuid IS NULL OR org_id = $1) AND ($2::uuid IS NULL OR user_id = $2) \
         ORDER BY operator_actions.at DESC, id LIMIT $3",
    )
    .bind(org_id)
    .bind(user_id)
    .bind(i64::try_from(limit).unwrap_or(i64::MAX))
    .fetch_all(&db.pool)
    .await?;
    Ok(rows
        .into_iter()
        .map(
            |(at, operator, action, org_slug, username, org_id, user_id, detail)| Recorded {
                at,
                operator,
                action,
                org_slug,
                username,
                org_id,
                user_id,
                detail,
            },
        )
        .collect())
}
