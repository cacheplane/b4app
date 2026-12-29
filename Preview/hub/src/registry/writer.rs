//! Handoff changes the binding, never the source. Both steps lock the same
//! project as commit, fence earlier uploads and leave previews disabled.
use super::{conflict, database, Intent, Locked, Receipt, Scope};
use crate::{Caller, Service};
use axum::{extract::State, Json};
use b4hub::error::{ApiError, ApiJson};
use b4hub_db::Db;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

#[derive(Clone, Copy)]
pub(super) enum Action {
    Release,
    Claim,
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct Transfer {
    pub(super) request_id: Uuid,
    pub(super) base_generation: i64,
    pub(super) tree_sha256: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
enum Binding {
    Current,
    Active,
    Released,
    Revoked,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Writer {
    state: Binding,
    generation: i64,
    saved_generation: i64,
    writer_generation: i64,
    tree_sha256: String,
}

pub(crate) async fn inspect(
    State(service): State<Service>,
    caller: Caller,
) -> Result<Json<Writer>, ApiError> {
    let mut lock = caller.scope.lock(&service.db, false).await?;
    let writer = caller.scope.writer(&mut lock).await?;
    lock.tx.commit().await.map_err(database)?;
    Ok(Json(writer))
}

pub(crate) async fn release(
    State(service): State<Service>,
    caller: Caller,
    ApiJson(request): ApiJson<Transfer>,
) -> Result<Json<Receipt>, ApiError> {
    caller
        .scope
        .transfer(&service.db, Action::Release, &request)
        .await
        .map(Json)
}

pub(crate) async fn claim(
    State(service): State<Service>,
    caller: Caller,
    ApiJson(request): ApiJson<Transfer>,
) -> Result<Json<Receipt>, ApiError> {
    caller
        .scope
        .transfer(&service.db, Action::Claim, &request)
        .await
        .map(Json)
}

impl Scope {
    async fn writer(&self, lock: &mut Locked) -> Result<Writer, ApiError> {
        let d = self.account.device;
        let head = lock.head.as_ref().ok_or_else(ApiError::not_found)?;
        // Pauses and handoffs preserve the newest save. A project paused
        // before its first upload has no source to transfer.
        let (saved_generation, digest): (i64, String) = sqlx::query_as(
            "SELECT r.generation,r.tree_sha256 FROM b4projects.revisions r
             JOIN b4projects.receipts c USING (org_id,owner_id,project_id,generation,request_id)
             WHERE r.org_id=$1 AND r.owner_id=$2 AND r.project_id=$3 AND c.preview IS NOT NULL
             ORDER BY r.generation DESC LIMIT 1",
        )
        .bind(d.org_id)
        .bind(d.user_id)
        .bind(self.project)
        .fetch_optional(&mut *lock.tx)
        .await
        .map_err(database)?
        .ok_or_else(ApiError::not_found)?;
        if digest != head.tree_sha256 {
            return Err(conflict());
        }
        let state = if head.writer_released {
            Binding::Released
        } else if head.current(d.device_id, lock) {
            Binding::Current
        } else {
            // A new registration on the same device is a different writer.
            // Offline Macs with a valid session still own their projects.
            let active: bool = sqlx::query_scalar(
                "SELECT EXISTS (
                   SELECT 1 FROM public.devices d
                   JOIN public.device_tokens t ON t.org_id=d.org_id AND t.device_id=d.id
                   WHERE d.org_id=$1 AND d.user_id=$2 AND d.id=$3 AND d.revision=$4
                     AND d.platform='macos' AND d.revoked_at IS NULL
                     AND t.id=$5 AND t.revoked_at IS NULL)",
            )
            .bind(d.org_id)
            .bind(d.user_id)
            .bind(head.writer_id)
            .bind(head.writer_revision)
            .bind(head.writer_token)
            .fetch_one(&mut *lock.tx)
            .await
            .map_err(database)?;
            if active {
                Binding::Active
            } else {
                Binding::Revoked
            }
        };
        Ok(Writer {
            state,
            generation: head.generation,
            saved_generation,
            writer_generation: head.writer_generation,
            tree_sha256: digest,
        })
    }

    async fn transfer(
        &self,
        db: &Db,
        action: Action,
        request: &Transfer,
    ) -> Result<Receipt, ApiError> {
        if request.base_generation <= 0
            || request.tree_sha256.len() != 64
            || !request
                .tree_sha256
                .bytes()
                .all(|b| b.is_ascii_hexdigit() && !b.is_ascii_uppercase())
        {
            return Err(ApiError::invalid_request(
                "expected a saved generation and tree digest",
            ));
        }
        let mut lock = self.lock(db, true).await?;
        let intent = Intent::Handoff(action, request);
        // A lost release reply can arrive after another Mac has claimed.
        // Replay only the exact original session's receipt, never the change.
        if let Some(receipt) = self.replay(&mut lock, intent).await? {
            lock.tx.commit().await.map_err(database)?;
            return Ok(receipt);
        }
        let writer = self.writer(&mut lock).await?;
        if writer.generation != request.base_generation || writer.tree_sha256 != request.tree_sha256
        {
            return Err(conflict());
        }
        match (action, writer.state) {
            (Action::Release, Binding::Current)
            | (Action::Claim, Binding::Revoked | Binding::Released) => {}
            (Action::Release, _) => {
                return Err(ApiError::forbidden("current project writer required"))
            }
            (Action::Claim, _) => return Err(conflict()),
        }

        let head = lock.head.as_mut().ok_or_else(ApiError::not_found)?;
        let files = std::mem::take(&mut head.files.0);
        let receipt = self
            .advance(&mut lock, intent, &files, &writer.tree_sha256)
            .await?;
        let d = self.account.device;
        // Release retains the current FK for deletion. Claim moves it and
        // starts a new writer generation, even for a cancelled handoff.
        sqlx::query(
            "UPDATE b4projects.projects SET writer_id=$4,writer_revision=$5,writer_token=$6,
                    writer_released=$7,writer_generation=CASE WHEN $7 THEN writer_generation ELSE generation END
             WHERE org_id=$1 AND owner_id=$2 AND project_id=$3",
        )
        .bind(d.org_id)
        .bind(d.user_id)
        .bind(self.project)
        .bind(d.device_id)
        .bind(lock.revision)
        .bind(lock.token)
        .bind(matches!(action, Action::Release))
        .execute(&mut *lock.tx)
        .await
        .map_err(database)?;
        self.finish(lock, intent, receipt).await
    }
}
