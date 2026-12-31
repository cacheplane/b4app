//! The operator approves a project and a budget in advance. The Mac can
//! accept that exact window once. Discovery and consent never create a job.
use super::{conflict, database, Locked, Scope};
use crate::{capture::File, Caller, Service};
use axum::{extract::State, Json};
use b4hub::error::{ApiError, ApiJson};
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use uuid::Uuid;

const STARTER: &str = "b4run-us-release-notes-v1";
const PROJECT: &str = "b4run-us-project-v2";

#[derive(Serialize, sqlx::FromRow)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Offer {
    grant_id: Uuid,
    tree_sha256: String,
    terms: String,
    expires_at: String,
    max_submissions: i32,
    editable: Vec<String>,
}

#[derive(Deserialize, Serialize)]
#[serde(untagged, deny_unknown_fields, rename_all_fields = "camelCase")]
pub(crate) enum Consent {
    Starter {
        terms: String,
        tree_sha256: String,
    },
    Project {
        terms: String,
        tree_sha256: String,
        grant_id: Uuid,
        max_submissions: i32,
    },
}

impl Scope {
    /// None means there is no authority even for a rollback. A review
    /// mismatch keeps a failed head for rollback, never a queue entry.
    pub(super) async fn approved(
        &self,
        lock: &mut Locked,
        files: &[File],
    ) -> Result<Option<bool>, ApiError> {
        let d = self.account.device;
        sqlx::query_scalar(
            "SELECT CASE WHEN b.terms=$5 THEN true ELSE NOT EXISTS (
                 SELECT 1 FROM jsonb_array_elements(r.files) baseline
                 FULL JOIN jsonb_array_elements($4::jsonb) candidate
                   ON baseline->>'path'=candidate->>'path'
                 WHERE baseline IS NULL OR candidate IS NULL OR
                     (baseline<>candidate AND NOT ((baseline->>'path')=ANY(o.editable)))
             ) END
             FROM b4beta.binding b JOIN b4beta.offer o USING(grant_id)
             JOIN b4projects.revisions r ON r.org_id=b.org_id AND r.owner_id=b.owner_id
               AND r.project_id=b.project_id AND r.generation=COALESCE(o.accepted_generation,1)
             WHERE b.org_id=$1 AND b.owner_id=$2 AND b.project_id=$3 AND b.active
               AND r.tree_sha256=b.tree_sha256",
        )
        .bind(d.org_id)
        .bind(d.user_id)
        .bind(self.project)
        .bind(sqlx::types::Json(files))
        .bind(STARTER)
        .fetch_optional(&mut *lock.tx)
        .await
        .map_err(database)
    }

    async fn offer(&self, lock: &mut Locked) -> Result<Option<Offer>, ApiError> {
        let Some(head) = lock.head.as_ref() else {
            return Ok(None);
        };
        if head.writer_generation != 0
            || head.preview
            || head.paused
            || head.preview_state != "disabled"
        {
            return Ok(None);
        }
        let d = self.account.device;
        // Earlier backup-only edits are allowed. A previous pause, handoff
        // or preview request must not be able to reactivate an old window.
        sqlx::query_as(
            r#"SELECT o.grant_id,o.tree_sha256,o.terms,o.max_submissions,o.editable,
                      to_char(o.expires_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS.MS"Z"') AS expires_at
               FROM b4beta.offer o WHERE o.org_id=$1 AND o.owner_id=$2 AND o.approved_project_id=$3
                 AND o.tree_sha256=$4 AND o.terms=$5 AND NOT o.closed AND o.expires_at>clock_timestamp()
                 AND (o.project_id IS NULL OR (o.writer_token=$6 AND o.accepted_generation=$7))
                 AND NOT EXISTS (SELECT 1 FROM b4projects.receipts r
                     WHERE r.org_id=$1 AND r.owner_id=$2 AND r.project_id=$3 AND r.preview IS NOT FALSE)"#,
        )
        .bind(d.org_id).bind(d.user_id).bind(self.project).bind(&head.tree_sha256)
        .bind(PROJECT).bind(lock.token).bind(head.generation)
        .fetch_optional(&mut *lock.tx).await.map_err(database)
    }
}

pub(crate) async fn discover(
    State(service): State<Service>,
    caller: Caller,
) -> Result<Json<Offer>, ApiError> {
    let scope = caller.scope;
    let mut lock = scope.open(&service.db, None).await?;
    let offer = scope
        .offer(&mut lock)
        .await?
        .ok_or_else(ApiError::not_found)?;
    lock.tx.commit().await.map_err(database)?;
    Ok(Json(offer))
}

pub(crate) async fn consent(
    State(service): State<Service>,
    caller: Caller,
    ApiJson(request): ApiJson<Consent>,
) -> Result<Json<Value>, ApiError> {
    let scope = caller.scope;
    let d = scope.account.device;
    let mut lock = scope.open(&service.db, Some(0)).await?;
    let (tree, terms, grant, generation) = match &request {
        Consent::Starter { terms, tree_sha256 } => {
            let head = lock.head.as_ref().ok_or_else(conflict)?;
            if terms != STARTER
                || head.generation != 1
                || head.preview
                || head.paused
                || head.preview_state != "disabled"
                || head.tree_sha256 != *tree_sha256
            {
                return Err(conflict());
            }
            (tree_sha256, terms, None, None)
        }
        Consent::Project {
            terms,
            tree_sha256,
            grant_id,
            max_submissions,
        } => {
            let offer = scope.offer(&mut lock).await?.ok_or_else(conflict)?;
            if terms != PROJECT
                || offer.tree_sha256 != *tree_sha256
                || offer.grant_id != *grant_id
                || offer.max_submissions != *max_submissions
            {
                return Err(conflict());
            }
            (
                tree_sha256,
                terms,
                Some(*grant_id),
                lock.head.as_ref().map(|h| h.generation),
            )
        }
    };
    // Only an identical accepted binding may replay after a lost reply.
    // Closed, expired or newly claimed offers fail even after discovery.
    let accepted = sqlx::query(
        "UPDATE b4beta.offer SET project_id=$3,writer_token=$4,accepted_at=COALESCE(accepted_at,now()),
             accepted_generation=$8
         WHERE org_id=$1 AND owner_id=$2 AND tree_sha256=$5 AND terms=$6
           AND ($7::uuid IS NULL OR (grant_id=$7 AND approved_project_id=$3))
           AND NOT closed AND expires_at>clock_timestamp()
           AND (project_id IS NULL OR (project_id=$3 AND writer_token=$4))",
    )
    .bind(d.org_id).bind(d.user_id).bind(scope.project).bind(lock.token).bind(tree)
    .bind(terms).bind(grant).bind(generation)
    .execute(&mut *lock.tx).await.map_err(|error| {
        if error.as_database_error().is_some_and(|e| e.is_unique_violation()) {
            conflict()
        } else { database(error) }
    })?;
    if accepted.rows_affected() != 1 {
        return Err(conflict());
    }
    lock.tx.commit().await.map_err(database)?;
    let mut response = json!(request);
    response["projectId"] = json!(scope.project);
    Ok(Json(response))
}

/// Validate the database contract before accepting invited connections. A
/// writer upgrade or usage view alone says nothing about the beta policy.
pub(crate) async fn verify_schema(db: &b4hub_db::Db) -> Result<(), &'static str> {
    const REQUIRED: &str = "invited mode requires the current project and beta-offer migrations";
    // Resolve the app-facing and worker-facing columns under the real API
    // role, without selecting any grants, receipts or user data.
    sqlx::query(
        "SELECT o.accepted_generation,o.accepted_at,o.writer_token,o.worker_oid,
                o.approved_project_id,o.editable,o.max_submissions,
                b.grant_id,b.org_id,b.owner_id,b.project_id,b.terms,b.tree_sha256,b.expires_at,
                b.closed,b.active,b.approved_project_id,b.workspace,b.image,b.editable,
                b.recipe_sha256,b.stage_sha256,b.max_submissions,s.pending
         FROM b4beta.offer o, b4beta.binding b, b4projects.job_status s LIMIT 0",
    )
    .execute(&db.pool)
    .await
    .map_err(|_| REQUIRED)?;
    let ready = sqlx::query_scalar::<_,bool>(
        "SELECT EXISTS (
           SELECT 1 FROM pg_class o JOIN pg_constraint c ON c.conrelid=o.oid
              JOIN pg_trigger t ON t.tgrelid=o.oid
           WHERE o.oid='b4beta.offer'::regclass AND o.relrowsecurity AND o.relforcerowsecurity
             AND c.conname='offer_policy' AND c.convalidated AND t.tgname='fixed_binding'
             AND t.tgenabled IN ('O','A'))
         AND EXISTS (SELECT 1 FROM pg_index WHERE indexrelid='b4beta.project_grant'::regclass
              AND indrelid='b4beta.offer'::regclass AND indisvalid AND indisunique)
         AND EXISTS (SELECT 1 FROM pg_trigger WHERE tgrelid='b4projects.jobs'::regclass
              AND tgname='discard_inactive' AND tgenabled IN ('O','A')
              AND tgargs=(convert_to('retain_removed','UTF8') || decode('00','hex')))
         AND NOT EXISTS (SELECT 1 FROM unnest(ARRAY['project_id','writer_token','accepted_at','accepted_generation']) col
              WHERE NOT has_column_privilege('b4beta.offer',col,'UPDATE'))
         AND NOT has_column_privilege('b4beta.offer','max_submissions','UPDATE')",
    )
    .fetch_one(&db.pool).await.map_err(|_| REQUIRED)?;
    if !ready {
        return Err(REQUIRED);
    }
    Ok(())
}
