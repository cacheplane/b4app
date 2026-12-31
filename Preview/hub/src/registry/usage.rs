//! Per-owner limits on project heads and retained source objects. Project
//! prefixes differ even when two projects store the same source digest.
use super::{database, Locked, Scope};
use crate::{capture::File, Account, Service};
use axum::{extract::State, http::StatusCode, Json};
use b4hub::error::ApiError;
use serde_json::{json, Value};
use sqlx::{Postgres, Transaction};
use uuid::Uuid;

const PROJECTS: i64 = 32;
const BYTES: i64 = 128 * 1024 * 1024;

async fn retained(
    tx: &mut Transaction<'_, Postgres>,
    account: &Account,
    candidate: Option<Uuid>,
    files: &[File],
) -> Result<(i64, i64), ApiError> {
    let d = account.device;
    // Bill an object once across all revisions of a project, including
    // rollbacks. A pause before the first upload counts as an empty head.
    sqlx::query_as(
        "WITH heads AS (
             SELECT project_id FROM b4projects.projects WHERE org_id=$1 AND owner_id=$2
             UNION SELECT $3::uuid WHERE $3 IS NOT NULL
         ), manifests AS (
             SELECT project_id,files FROM b4projects.revisions WHERE org_id=$1 AND owner_id=$2
             UNION ALL SELECT $3,$4::jsonb
         ), objects AS (
             SELECT project_id,f->>'sha256',max((f->>'size')::integer) AS size
             FROM manifests, LATERAL jsonb_array_elements(files) f
             GROUP BY project_id,f->>'sha256'
         )
         SELECT (SELECT count(*) FROM heads),COALESCE(sum(size),0) FROM objects",
    )
    .bind(d.org_id)
    .bind(d.user_id)
    .bind(candidate)
    .bind(sqlx::types::Json(files))
    .fetch_one(&mut **tx)
    .await
    .map_err(database)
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
        let (count, bytes) =
            retained(&mut lock.tx, &self.account, Some(self.project), files).await?;
        if count > PROJECTS || bytes > BYTES {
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
    let (count, bytes) = retained(&mut tx, &account, None, &[]).await?;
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
        "projectCount":count,"projectLimit":PROJECTS,"storedBytes":bytes,"storageLimitBytes":BYTES,
        "queuedJobs":queued,"inFlightJobs":running,"cleanupPending":pending
    })))
}
