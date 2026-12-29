//! Project registry. A plan is advisory. Repeat session, writer and
//! generation checks after object I/O. Release the DB lease for all transfers.
use crate::capture::{tree, File, Request};
use crate::Account;
use axum::http::StatusCode;
use b4hub::error::ApiError;
use b4hub_db::Db;
use serde::Serialize;
use sqlx::{types::Json, Postgres, Transaction};
use std::collections::BTreeMap;
use uuid::Uuid;

#[derive(Serialize, sqlx::FromRow)]
#[serde(rename_all = "camelCase")]
pub(crate) struct Receipt {
    generation: i64,
    tree_sha256: String,
    preview_state: String,
}

#[derive(Clone, Copy)]
enum Intent<'a> {
    Commit(&'a Request),
    Pause(Uuid),
}

impl Intent<'_> {
    fn id(self) -> Uuid {
        match self {
            Self::Commit(request) => request.request_id,
            Self::Pause(id) => id,
        }
    }

    fn preview(self) -> Option<bool> {
        match self {
            Self::Commit(request) => Some(request.preview),
            Self::Pause(_) => None,
        }
    }
}

#[derive(sqlx::FromRow)]
struct Saved {
    base_generation: i64,
    preview: Option<bool>,
    #[sqlx(flatten)]
    receipt: Receipt,
}

#[derive(sqlx::FromRow)]
struct Head {
    generation: i64,
    tree_sha256: String,
    preview_state: String,
    preview: bool,
    paused: bool,
    writer_id: Uuid,
    writer_revision: Uuid,
    writer_token: Uuid,
    files: Json<Vec<File>>,
}

impl Head {
    fn receipt(&self) -> Receipt {
        Receipt {
            generation: self.generation,
            tree_sha256: self.tree_sha256.clone(),
            preview_state: self.preview_state.clone(),
        }
    }
}

pub(crate) struct Scope {
    pub account: Account,
    pub project: Uuid,
}

fn conflict() -> ApiError {
    ApiError::request(
        StatusCode::CONFLICT,
        "project_conflict",
        "project changed or request ID reused",
    )
}

pub(crate) fn database(_: sqlx::Error) -> ApiError {
    // Neither database details nor source paths belong in logs or on the wire.
    ApiError::internal()
}

pub(crate) enum Plan {
    Replay(Receipt),
    Missing(BTreeMap<String, u32>, Registration),
}

#[derive(PartialEq, Eq)]
pub(crate) struct Registration {
    revision: Uuid,
    token: Uuid,
}

struct Locked {
    tx: Transaction<'static, Postgres>,
    revision: Uuid,
    token: Uuid,
    head: Option<Head>,
}

impl Account {
    // Readers share the account, session and protocol checks. Only the writer
    // needs a project lock and the original writer binding.
    pub(crate) async fn session(
        &self,
        db: &Db,
        writing: bool,
    ) -> Result<(Transaction<'static, Postgres>, Registration), ApiError> {
        let d = self.device;
        let (mut tx, _) = db.protocol_write_tx(d.org_id, self.protocol).await?;
        if writing {
            let paused: bool = sqlx::query_scalar(
                "SELECT EXISTS (SELECT 1 FROM public.hub_settings WHERE key='maintenance')",
            )
            .fetch_one(&mut *tx)
            .await
            .map_err(database)?;
            if paused {
                return Err(ApiError::maintenance(None));
            }
        }
        // Lock the user before their device and session. Account deletion
        // locks the user first and cascades through the device.
        let user: Option<Uuid> =
            sqlx::query_scalar("SELECT id FROM public.users WHERE org_id=$1 AND id=$2 FOR SHARE")
                .bind(d.org_id)
                .bind(d.user_id)
                .fetch_optional(&mut *tx)
                .await
                .map_err(database)?;
        if user.is_none() {
            return Err(ApiError::unauthorized());
        }
        let revision: Uuid = sqlx::query_scalar(
            "SELECT revision FROM public.devices WHERE org_id=$1 AND user_id=$2 AND id=$3
             AND platform='macos' AND revoked_at IS NULL FOR SHARE",
        )
        .bind(d.org_id)
        .bind(d.user_id)
        .bind(d.device_id)
        .fetch_optional(&mut *tx)
        .await
        .map_err(database)?
        .ok_or_else(ApiError::unauthorized)?;
        let token: Uuid = sqlx::query_scalar(
            "SELECT id FROM public.device_tokens WHERE org_id=$1 AND device_id=$2
             AND token_hash=$3 AND revoked_at IS NULL FOR SHARE",
        )
        .bind(d.org_id)
        .bind(d.device_id)
        .bind(&self.token_hash[..])
        .fetch_optional(&mut *tx)
        .await
        .map_err(database)?
        .ok_or_else(ApiError::unauthorized)?;
        Ok((tx, Registration { revision, token }))
    }
}

impl Scope {
    async fn open(&self, db: &Db, writing: bool) -> Result<Locked, ApiError> {
        let d = self.account.device;
        let (mut tx, Registration { revision, token }) = self.account.session(db, writing).await?;
        // Serialize first commit vs. first pause when no row exists yet.
        sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended($1, 0))")
            .bind(format!(
                "b4projects:{}:{}:{}",
                d.org_id, d.user_id, self.project
            ))
            .execute(&mut *tx)
            .await
            .map_err(database)?;
        let head: Option<Head> = sqlx::query_as(
            "SELECT p.*,r.files FROM b4projects.projects p JOIN b4projects.revisions r
             USING (org_id,owner_id,project_id,generation)
             WHERE p.org_id=$1 AND p.owner_id=$2 AND p.project_id=$3 FOR UPDATE OF p",
        )
        .bind(d.org_id)
        .bind(d.user_id)
        .bind(self.project)
        .fetch_optional(&mut *tx)
        .await
        .map_err(database)?;
        if head.as_ref().is_some_and(|h| {
            (h.writer_id, h.writer_revision, h.writer_token) != (d.device_id, revision, token)
        }) {
            return Err(ApiError::forbidden(
                "the original Mac registration is required",
            ));
        }
        Ok(Locked {
            tx,
            revision,
            token,
            head,
        })
    }

    pub async fn status(&self, db: &Db) -> Result<Receipt, ApiError> {
        let lock = self.open(db, false).await?;
        let receipt = lock.head.ok_or_else(ApiError::not_found)?.receipt();
        lock.tx.commit().await.map_err(database)?;
        Ok(receipt)
    }

    async fn replay(
        &self,
        lock: &mut Locked,
        intent: Intent<'_>,
    ) -> Result<Option<Receipt>, ApiError> {
        let row: Option<Saved> = sqlx::query_as(
            "SELECT base_generation,tree_sha256,preview,generation,preview_state
             FROM b4projects.receipts
             WHERE org_id=$1 AND owner_id=$2 AND project_id=$3 AND request_id=$4",
        )
        .bind(self.account.device.org_id)
        .bind(self.account.device.user_id)
        .bind(self.project)
        .bind(intent.id())
        .fetch_optional(&mut *lock.tx)
        .await
        .map_err(database)?;
        if let Some(saved) = row {
            if saved.preview != intent.preview() {
                return Err(conflict());
            }
            if let Intent::Commit(request) = intent {
                if saved.base_generation != request.base_generation
                    || saved.receipt.tree_sha256 != request.tree_sha256
                {
                    return Err(conflict());
                }
            }
            return Ok(Some(saved.receipt));
        }
        if let Intent::Commit(request) = intent {
            if request.base_generation != lock.head.as_ref().map_or(0, |h| h.generation) {
                return Err(conflict());
            }
        }
        Ok(None)
    }

    async fn finish(
        &self,
        mut lock: Locked,
        intent: Intent<'_>,
        receipt: Receipt,
    ) -> Result<Receipt, ApiError> {
        // The locked head is the parent even when advance has written a new revision.
        sqlx::query(
            "INSERT INTO b4projects.receipts
             (org_id,owner_id,project_id,request_id,base_generation,tree_sha256,
              preview,generation,preview_state)
             VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9)",
        )
        .bind(self.account.device.org_id)
        .bind(self.account.device.user_id)
        .bind(self.project)
        .bind(intent.id())
        .bind(lock.head.as_ref().map_or(0, |h| h.generation))
        .bind(&receipt.tree_sha256)
        .bind(intent.preview())
        .bind(receipt.generation)
        .bind(&receipt.preview_state)
        .execute(&mut *lock.tx)
        .await
        .map_err(database)?;
        lock.tx.commit().await.map_err(database)?;
        Ok(receipt)
    }

    pub async fn plan(&self, db: &Db, request: &Request) -> Result<Plan, ApiError> {
        let mut lock = self.open(db, true).await?;
        let plan = if let Some(receipt) = self.replay(&mut lock, Intent::Commit(request)).await? {
            Plan::Replay(receipt)
        } else {
            Plan::Missing(
                request.missing(lock.head.as_ref().map_or(&[], |h| h.files.as_slice()))?,
                Registration {
                    revision: lock.revision,
                    token: lock.token,
                },
            )
        };
        lock.tx.commit().await.map_err(database)?;
        Ok(plan)
    }

    pub async fn commit(
        &self,
        db: &Db,
        request: Request,
        before: Registration,
    ) -> Result<Receipt, ApiError> {
        let mut lock = self.open(db, true).await?;
        if lock.revision != before.revision || lock.token != before.token {
            return Err(ApiError::unauthorized());
        }
        let intent = Intent::Commit(&request);
        if let Some(receipt) = self.replay(&mut lock, intent).await? {
            lock.tx.commit().await.map_err(database)?;
            return Ok(receipt);
        }
        let current = lock.head.as_ref().filter(|h| {
            !h.paused && h.tree_sha256 == request.tree_sha256 && h.preview == request.preview
        });
        let receipt = if let Some(head) = current {
            head.receipt()
        } else {
            self.advance(&mut lock, intent, &request.files, &request.tree_sha256)
                .await?
        };
        self.finish(lock, intent, receipt).await
    }

    pub async fn pause(&self, db: &Db, id: Uuid) -> Result<Receipt, ApiError> {
        let mut lock = self.open(db, true).await?;
        let intent = Intent::Pause(id);
        if let Some(receipt) = self.replay(&mut lock, intent).await? {
            lock.tx.commit().await.map_err(database)?;
            return Ok(receipt);
        }
        // Fence an outstanding transfer even before first upload or when a
        // disabled project has a pending request to enable previews.
        let (files, digest) = lock
            .head
            .as_mut()
            .map(|head| (std::mem::take(&mut head.files.0), head.tree_sha256.clone()))
            .unwrap_or_else(|| (Vec::new(), tree(&[])));
        let receipt = self.advance(&mut lock, intent, &files, &digest).await?;
        self.finish(lock, intent, receipt).await
    }

    async fn advance(
        &self,
        lock: &mut Locked,
        intent: Intent<'_>,
        files: &[File],
        digest: &str,
    ) -> Result<Receipt, ApiError> {
        let opt_in = intent.preview();
        let generation = lock
            .head
            .as_ref()
            .map_or(0, |h| h.generation)
            .checked_add(1)
            .ok_or_else(conflict)?;
        let preview = opt_in == Some(true);
        let state = if preview { "queued" } else { "disabled" };
        let d = self.account.device;
        sqlx::query(
            "INSERT INTO b4projects.projects
             (org_id,owner_id,project_id,writer_id,writer_revision,writer_token,
              generation,tree_sha256,preview,preview_state,paused)
             VALUES ($1,$2,$3,$4,$5,$6,$7,$8,$9,$10,$11)
             ON CONFLICT (org_id,owner_id,project_id) DO UPDATE SET
                generation=EXCLUDED.generation,tree_sha256=EXCLUDED.tree_sha256,
                preview=EXCLUDED.preview,preview_state=EXCLUDED.preview_state,
                paused=EXCLUDED.paused",
        )
        .bind(d.org_id)
        .bind(d.user_id)
        .bind(self.project)
        .bind(d.device_id)
        .bind(lock.revision)
        .bind(lock.token)
        .bind(generation)
        .bind(digest)
        .bind(preview)
        .bind(state)
        .bind(opt_in.is_none())
        .execute(&mut *lock.tx)
        .await
        .map_err(database)?;
        sqlx::query(
            "INSERT INTO b4projects.revisions
             (org_id,owner_id,project_id,generation,request_id,tree_sha256,files)
             VALUES ($1,$2,$3,$4,$5,$6,$7)",
        )
        .bind(d.org_id)
        .bind(d.user_id)
        .bind(self.project)
        .bind(generation)
        .bind(intent.id())
        .bind(digest)
        .bind(Json(files))
        .execute(&mut *lock.tx)
        .await
        .map_err(database)?;
        sqlx::query(
            "UPDATE b4projects.jobs SET state='superseded',updated_at=now()
             WHERE org_id=$1 AND owner_id=$2 AND project_id=$3 AND state='queued'",
        )
        .bind(d.org_id)
        .bind(d.user_id)
        .bind(self.project)
        .execute(&mut *lock.tx)
        .await
        .map_err(database)?;
        if preview {
            sqlx::query(
                "INSERT INTO b4projects.jobs (org_id,owner_id,project_id,generation)
                 VALUES ($1,$2,$3,$4)",
            )
            .bind(d.org_id)
            .bind(d.user_id)
            .bind(self.project)
            .bind(generation)
            .execute(&mut *lock.tx)
            .await
            .map_err(database)?;
        }
        Ok(Receipt {
            generation,
            tree_sha256: digest.into(),
            preview_state: state.into(),
        })
    }
}
