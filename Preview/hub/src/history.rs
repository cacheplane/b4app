//! Account-scoped reads. Never take over the writer, advance the head or
//! authorize a preview. A pause fences writes and leaves prior saves readable.
use std::collections::BTreeMap;
use std::time::Duration;

use axum::{extract::State, http::Uri, Json};
use b4hub::error::ApiError;
use serde::Serialize;
use uuid::Uuid;

use crate::{capture::File, registry::database, unavailable, Account, Caller, Service};

const PAGE_SIZE: usize = 25;

#[derive(Serialize, sqlx::FromRow)]
#[serde(rename_all = "camelCase")]
struct Summary {
    generation: i64,
    tree_sha256: String,
    created_at: String,
    file_count: i32,
    byte_count: i64,
    preview_state: String,
}

// The receipt that created the revision distinguishes a save from a pause or handoff
// (NULL preview). A no-op has its own request ID and adds no second row.
const SAVES: &str = r#"
    SELECT r.project_id AS id, r.generation, r.tree_sha256,
           to_char(r.created_at AT TIME ZONE 'UTC','YYYY-MM-DD"T"HH24:MI:SS"Z"') AS created_at,
           jsonb_array_length(r.files) AS file_count,
           (SELECT sum((f->>'size')::int) FROM jsonb_array_elements(r.files) f) AS byte_count,
           COALESCE(j.state, c.preview_state) AS preview_state
    FROM b4projects.revisions r
    JOIN b4projects.receipts c USING (org_id,owner_id,project_id,generation,request_id)
    LEFT JOIN b4projects.jobs j USING (org_id,owner_id,project_id,generation)
    WHERE r.org_id=$1 AND r.owner_id=$2 AND c.preview IS NOT NULL"#;

#[derive(Serialize, sqlx::FromRow)]
struct Backup {
    id: Uuid,
    #[sqlx(flatten)]
    latest: Summary,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Backups {
    backups: Vec<Backup>,
    next_after: Option<Uuid>,
}

pub(super) async fn backups(
    State(service): State<Service>,
    account: Account,
    uri: Uri,
) -> Result<Json<Backups>, ApiError> {
    let after = uri
        .query()
        .map(|query| {
            query
                .strip_prefix("after=")
                .and_then(|v| Uuid::parse_str(v).ok())
                .ok_or_else(|| ApiError::invalid_request("expected a project UUID after cursor"))
        })
        .transpose()?;
    let (mut tx, _) = account.session(&service.db, false).await?;
    // One indexed lookup of the newest save per project in the same query.
    // The inner join skips projects paused before their first upload.
    let query = format!(
        "SELECT latest.* FROM b4projects.projects p
         CROSS JOIN LATERAL (
             {SAVES} AND r.project_id=p.project_id ORDER BY r.generation DESC LIMIT 1
         ) latest
         WHERE p.org_id=$1 AND p.owner_id=$2 AND ($3::uuid IS NULL OR p.project_id > $3)
         ORDER BY p.project_id LIMIT $4"
    );
    let mut backups: Vec<Backup> = sqlx::query_as(&query)
        .bind(account.device.org_id)
        .bind(account.device.user_id)
        .bind(after)
        .bind((PAGE_SIZE + 1) as i64)
        .fetch_all(&mut *tx)
        .await
        .map_err(database)?;
    tx.commit().await.map_err(database)?;
    let next_after = (backups.len() > PAGE_SIZE).then(|| backups[PAGE_SIZE - 1].id);
    backups.truncate(PAGE_SIZE);
    Ok(Json(Backups {
        backups,
        next_after,
    }))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Page {
    revisions: Vec<Summary>,
    next_before: Option<i64>,
}

pub(super) async fn list(
    State(service): State<Service>,
    caller: Caller,
    uri: Uri,
) -> Result<Json<Page>, ApiError> {
    let before = uri
        .query()
        .map(|query| {
            query
                .strip_prefix("before=")
                .and_then(|v| v.parse::<i64>().ok())
                .filter(|v| *v > 0)
                .ok_or_else(|| ApiError::invalid_request("expected a positive before generation"))
        })
        .transpose()?;
    let scope = &caller.scope;
    let d = scope.account.device;
    let (mut tx, _) = scope.account.session(&service.db, false).await?;
    // Distinguish an unknown project from a pause before the first save.
    sqlx::query(
        "SELECT 1 FROM b4projects.projects WHERE org_id=$1 AND owner_id=$2 AND project_id=$3",
    )
    .bind(d.org_id)
    .bind(d.user_id)
    .bind(scope.project)
    .fetch_optional(&mut *tx)
    .await
    .map_err(database)?
    .ok_or_else(ApiError::not_found)?;
    let query = format!(
        "{SAVES} AND r.project_id=$3 AND ($4::bigint IS NULL OR r.generation < $4)
         ORDER BY r.generation DESC LIMIT $5"
    );
    let mut revisions: Vec<Summary> = sqlx::query_as(&query)
        .bind(d.org_id)
        .bind(d.user_id)
        .bind(scope.project)
        .bind(before)
        .bind((PAGE_SIZE + 1) as i64)
        .fetch_all(&mut *tx)
        .await
        .map_err(database)?;
    tx.commit().await.map_err(database)?;
    let next_before = (revisions.len() > PAGE_SIZE).then(|| revisions[PAGE_SIZE - 1].generation);
    revisions.truncate(PAGE_SIZE);
    Ok(Json(Page {
        revisions,
        next_before,
    }))
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(super) struct Snapshot {
    generation: i64,
    tree_sha256: String,
    files: Vec<File>,
    blobs: BTreeMap<String, String>,
}

pub(super) async fn restore(
    State(service): State<Service>,
    caller: Caller,
) -> Result<Json<Snapshot>, ApiError> {
    let generation = caller
        .generation
        .filter(|v| *v > 0)
        .ok_or_else(|| ApiError::invalid_request("expected a positive generation"))?;
    let scope = &caller.scope;
    let d = scope.account.device;
    let (mut tx, reader) = scope.account.session(&service.db, false).await?;
    let (request, tree_sha256, sqlx::types::Json(mut files)): (
        Uuid,
        String,
        sqlx::types::Json<Vec<File>>,
    ) = sqlx::query_as(
        "SELECT r.request_id,r.tree_sha256,r.files FROM b4projects.revisions r
             JOIN b4projects.receipts c USING (org_id,owner_id,project_id,generation,request_id)
             WHERE r.org_id=$1 AND r.owner_id=$2 AND r.project_id=$3 AND r.generation=$4
               AND c.preview IS NOT NULL",
    )
    .bind(d.org_id)
    .bind(d.user_id)
    .bind(scope.project)
    .bind(generation)
    .fetch_optional(&mut *tx)
    .await
    .map_err(database)?
    .ok_or_else(ApiError::not_found)?;
    tx.commit().await.map_err(database)?;

    let inventory = File::inventory(&mut files, &tree_sha256).map_err(|_| unavailable())?;
    let blobs = tokio::time::timeout(
        Duration::from_secs(60),
        service.storage.get(scope, inventory),
    )
    .await
    .map_err(|_| unavailable())??;

    // A reader can log out or lose the registration during object I/O.
    // Deleting the original writer can also cascade-delete this revision.
    let (mut tx, current) = scope.account.session(&service.db, false).await?;
    if current != reader {
        return Err(ApiError::unauthorized());
    }
    sqlx::query(
        "SELECT 1 FROM b4projects.revisions
         WHERE org_id=$1 AND owner_id=$2 AND project_id=$3 AND generation=$4
           AND request_id=$5 AND tree_sha256=$6",
    )
    .bind(d.org_id)
    .bind(d.user_id)
    .bind(scope.project)
    .bind(generation)
    .bind(request)
    .bind(&tree_sha256)
    .fetch_optional(&mut *tx)
    .await
    .map_err(database)?
    .ok_or_else(ApiError::not_found)?;
    tx.commit().await.map_err(database)?;
    Ok(Json(Snapshot {
        generation,
        tree_sha256,
        files,
        blobs,
    }))
}
