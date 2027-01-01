//! Per-owner limits on project heads and retained source objects. The limits
//! are Hub entitlements and the totals are kept by the schema's triggers. Two
//! projects storing the same source digest each count it.
use super::{database, Locked, Scope};
use crate::{capture::File, Account, Service};
use axum::{extract::State, http::StatusCode, Json};
use b4hub::error::ApiError;
use b4hub_core::entitlements::{Allowance, PROJECTS_COUNT, PROJECTS_RETAINED_BYTES};
use b4hub_db::{entitlements::effective_in, Error};
use serde_json::{json, Value};
use sqlx::{Postgres, Transaction};

/// The owner's limit for `key`, read in the caller's transaction. `None` never
/// refuses: unlimited, or more than a total or the client's integer can hold.
async fn limit(
    tx: &mut Transaction<'_, Postgres>,
    account: &Account,
    key: &'static str,
) -> Result<Option<i64>, ApiError> {
    let d = account.device;
    match effective_in(tx, d.org_id, d.user_id, key).await {
        Ok(Allowance::Unlimited) => Ok(None),
        Ok(Allowance::Limit(limit)) => Ok(i64::try_from(limit).ok()),
        Err(error) => {
            // The crate's only log is standard error. Name the kind alone: the error itself can
            // quote a stored value.
            eprintln!("cannot read entitlement {key}: {}", kind(&error));
            Err(ApiError::internal())
        }
    }
}

fn kind(error: &Error) -> &'static str {
    match error {
        Error::Sqlx(sqlx::Error::Decode(_)) => "malformed stored value",
        Error::Sqlx(sqlx::Error::Database(_)) => "database refused the query",
        Error::Sqlx(_) => "query failed",
        _ => "unexpected error",
    }
}

/// Ending exactly on the limit is allowed.
fn exceeds(total: i64, limit: Option<i64>) -> bool {
    limit.is_some_and(|limit| total > limit)
}

impl Scope {
    pub(super) async fn admit(
        &self,
        lock: &mut Locked,
        files: &[File],
        committing: bool,
    ) -> Result<(), ApiError> {
        let d = self.account.device;
        if committing {
            // Separate statement, so READ COMMITTED sees prior commits after
            // waiting for other projects. No lock during object transfers.
            sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1,0))")
                .bind(format!("b4projects:usage:{}:{}", d.org_id, d.user_id))
                .execute(&mut *lock.tx)
                .await
                .map_err(database)?;
        }
        // Refuse only what the request adds, so an account over a lowered limit
        // can still save objects its project already holds. A digest listed
        // under several paths is stored once.
        let (count, bytes, new_project, added): (i64, i64, bool, i64) = sqlx::query_as(
            "SELECT COALESCE(u.project_count,0),COALESCE(u.retained_bytes,0),
                    NOT EXISTS (SELECT 1 FROM b4projects.projects
                        WHERE org_id=$1 AND owner_id=$2 AND project_id=$3),
                    (SELECT COALESCE(sum(size),0)::bigint FROM (
                        SELECT f->>'sha256' AS sha256,max((f->>'size')::bigint) AS size
                        FROM jsonb_array_elements($4::jsonb) f GROUP BY f->>'sha256') sent
                     WHERE NOT EXISTS (SELECT 1 FROM b4projects.objects o
                        WHERE o.org_id=$1 AND o.owner_id=$2 AND o.project_id=$3
                          AND o.sha256=sent.sha256))
             FROM (SELECT) one LEFT JOIN b4projects.usage u ON u.org_id=$1 AND u.owner_id=$2",
        )
        .bind(d.org_id)
        .bind(d.user_id)
        .bind(self.project)
        .bind(sqlx::types::Json(files))
        .fetch_one(&mut *lock.tx)
        .await
        .map_err(database)?;
        let projects = limit(&mut lock.tx, &self.account, PROJECTS_COUNT).await?;
        let retained = limit(&mut lock.tx, &self.account, PROJECTS_RETAINED_BYTES).await?;
        if (new_project && exceeds(count.saturating_add(1), projects))
            || (added > 0 && exceeds(bytes.saturating_add(added), retained))
        {
            return Err(ApiError::request(
                StatusCode::CONFLICT,
                "project_quota",
                "project count or retained source limit reached",
            ));
        }
        Ok(())
    }
}

pub(crate) async fn read(
    State(service): State<Service>,
    account: Account,
) -> Result<Json<Value>, ApiError> {
    let (mut tx, _) = account.session(&service.db, false).await?;
    // An owner who never had a project has no row.
    let (count, bytes): (i64, i64) = sqlx::query_as(
        "SELECT project_count,retained_bytes FROM b4projects.usage
         WHERE org_id=$1 AND owner_id=$2",
    )
    .bind(account.device.org_id)
    .bind(account.device.user_id)
    .fetch_optional(&mut *tx)
    .await
    .map_err(database)?
    .unwrap_or_default();
    let projects = limit(&mut tx, &account, PROJECTS_COUNT).await?;
    let retained = limit(&mut tx, &account, PROJECTS_RETAINED_BYTES).await?;
    let (queued, running, pending): (i64, i64, i64) = sqlx::query_as(
        "SELECT count(*) FILTER (WHERE state='queued'),
                count(*) FILTER (WHERE state IN ('building','submitting','removing','unconfirmed')),
                count(*) FILTER (WHERE pending)
           FROM b4projects.job_status WHERE org_id=$1 AND owner_id=$2",
    )
    .bind(account.device.org_id)
    .bind(account.device.user_id)
    .fetch_one(&mut *tx)
    .await
    .map_err(database)?;
    tx.commit().await.map_err(database)?;
    Ok(Json(json!({
        "projectCount":count,"projectLimit":projects,
        "storedBytes":bytes,"storageLimitBytes":retained,
        "queuedJobs":queued,"inFlightJobs":running,"cleanupPending":pending
    })))
}
