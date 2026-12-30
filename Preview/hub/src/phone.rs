//! A phone can inspect one preview, never use the Mac's bearer or download a revision.
use std::sync::Mutex;
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use axum::http::HeaderMap;
use base64::engine::general_purpose::URL_SAFE_NO_PAD;

use super::*;

const TTL: Duration = Duration::from_secs(900);
const CAP: usize = 1024;
pub(super) type Grants = Arc<Mutex<BTreeMap<[u8; 32], Arc<Grant>>>>;

pub(super) struct Grant {
    device: devices::AuthedDevice,
    protocol: ClientProtocol,
    mac_hash: [u8; 32],
    registration: registry::Registration,
    project: Uuid,
    expires_at: u64,
    deadline: Instant,
}

fn now() -> u64 {
    SystemTime::now()
        .duration_since(UNIX_EPOCH)
        .unwrap_or_default()
        .as_secs()
}

impl Grant {
    fn valid(&self) -> bool {
        now() < self.expires_at && Instant::now() < self.deadline
    }
}

async fn inspect(
    db: &Db,
    account: &Account,
    project: Uuid,
) -> Result<(registry::Registration, i64, String), ApiError> {
    let (mut tx, registration) = account.session(db, false).await?;
    let (generation, state) = sqlx::query_as::<_, (i64, String)>(
        "SELECT generation, preview_state FROM b4projects.projects
         WHERE org_id=$1 AND owner_id=$2 AND project_id=$3",
    )
    .bind(account.device.org_id)
    .bind(account.device.user_id)
    .bind(project)
    .fetch_optional(&mut *tx)
    .await
    .map_err(registry::database)?
    .ok_or_else(ApiError::not_found)?;
    tx.commit().await.map_err(registry::database)?;
    Ok((registration, generation, state))
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Empty {}

pub(super) async fn issue(
    State(service): State<Service>,
    caller: Caller,
    ApiJson(_): ApiJson<Empty>,
) -> Result<Json<Value>, ApiError> {
    let Scope {
        account, project, ..
    } = caller.scope;
    let (registration, _, _) = inspect(&service.db, &account, project).await?;
    let device = account.device;
    let code = format!(
        "b4s_{}",
        URL_SAFE_NO_PAD.encode([Uuid::new_v4().into_bytes(), Uuid::new_v4().into_bytes()].concat())
    );
    let expires_at = now() + TTL.as_secs();
    let mut grants = service.grants.lock().map_err(|_| unavailable())?;
    grants.retain(|_, g| {
        g.valid()
            && (g.device.org_id, g.device.user_id, g.project)
                != (device.org_id, device.user_id, project)
    });
    if grants.len() >= CAP {
        return Err(ApiError::rate_limited());
    }
    grants.insert(
        hash_token(&code),
        Arc::new(Grant {
            device,
            protocol: account.protocol,
            mac_hash: account.token_hash,
            registration,
            project,
            expires_at,
            deadline: Instant::now() + TTL,
        }),
    );
    Ok(Json(json!({"code":code,"expiresAt":expires_at})))
}

pub(super) async fn read(
    State(service): State<Service>,
    headers: HeaderMap,
) -> Result<Json<Value>, ApiError> {
    let mut values = headers.get_all(header::AUTHORIZATION).iter();
    let code = values
        .next()
        .and_then(|h| h.to_str().ok())
        .and_then(|s| s.strip_prefix("Bearer "))
        .filter(|c| c.len() == 47 && c.starts_with("b4s_") && values.next().is_none())
        .ok_or_else(ApiError::unauthorized)?;
    let key = hash_token(code);
    let grant = service
        .grants
        .lock()
        .map_err(|_| unavailable())?
        .get(&key)
        .filter(|g| g.valid())
        .cloned()
        .ok_or_else(ApiError::unauthorized)?;
    let account = Account {
        device: grant.device,
        protocol: grant.protocol,
        token_hash: grant.mac_hash,
        _slot: service
            .slots
            .clone()
            .try_acquire_owned()
            .map_err(|_| ApiError::rate_limited())?,
    };
    let (registration, generation, state) = inspect(&service.db, &account, grant.project).await?;
    // Rotation or expiry while awaiting the database must also invalidate this read.
    if registration != grant.registration
        || !grant.valid()
        || !service
            .grants
            .lock()
            .map_err(|_| unavailable())?
            .get(&key)
            .is_some_and(|g| Arc::ptr_eq(g, &grant))
    {
        return Err(ApiError::unauthorized());
    }
    Ok(Json(
        json!({"projectId":grant.project,"generation":generation,"previewState":state,"observedAt":now(),"expiresAt":grant.expires_at}),
    ))
}
