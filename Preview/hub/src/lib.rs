//! Loopback companion to a local B4 Hub, using that Hub's device sessions
//! and protocol floor. No new authentication scheme or public listener.
mod capture;
mod history;
mod phone;
mod registry;

use std::collections::BTreeMap;
use std::net::IpAddr;
use std::sync::Arc;
use std::time::Duration;

use axum::extract::{DefaultBodyLimit, FromRequestParts, Path, State};
use axum::http::{header, request::Parts, StatusCode};
use axum::response::Response;
use axum::routing::{get, post};
use axum::{Json, Router};
use b4hub::error::{ApiError, ApiJson};
use b4hub_core::{protocol::ClientProtocol, tokens::hash_token};
use b4hub_db::{
    devices::{self, Platform},
    Db,
};
use base64::{engine::general_purpose::STANDARD, Engine as _};
use reqwest::{redirect::Policy, Client};
use serde::Deserialize;
use serde_json::{json, Value};
use tokio::sync::{OwnedSemaphorePermit, Semaphore};
use url::Url;
use uuid::Uuid;

use capture::Request;
use registry::{writer, Plan, Receipt, Scope};

#[derive(Clone)]
struct Service {
    db: Db,
    invited: Option<(Uuid, Uuid)>,
    grants: phone::Grants,
    storage: Arc<Storage>,
    slots: Arc<Semaphore>,
}

struct Storage {
    client: Client,
    origin: String,
    token: String,
    restore_token: Option<String>,
}

impl Storage {
    fn new(url: &str, token: String, restore_token: Option<String>) -> Result<Self, &'static str> {
        let invalid = "invalid B4HUB_PROJECT_STORAGE_URL";
        let url = Url::parse(url).map_err(|_| invalid)?;
        let local = url
            .host_str()
            .and_then(|host| host.trim_matches(['[', ']']).parse::<IpAddr>().ok())
            .is_some_and(|ip| ip.is_loopback());
        if !url.has_host()
            || !url.username().is_empty()
            || url.password().is_some()
            || url.path() != "/"
            || url.query().is_some()
            || url.fragment().is_some()
            || !(url.scheme() == "https" || (local && url.scheme() == "http"))
        {
            return Err(invalid);
        }
        let valid =
            |s: &str| (32..=4096).contains(&s.len()) && s.bytes().all(|c| c.is_ascii_graphic());
        if !valid(&token) {
            return Err("invalid B4HUB_PROJECT_STORAGE_TOKEN");
        }
        if restore_token
            .as_ref()
            .is_some_and(|read| !local || read == &token || !valid(read))
        {
            return Err(
                "restore requires a distinct B4HUB_PROJECT_RESTORE_TOKEN and loopback storage",
            );
        }
        let client = Client::builder()
            .no_proxy()
            .redirect(Policy::none())
            .timeout(Duration::from_secs(15))
            .build()
            .map_err(|_| "cannot create storage client")?;
        Ok(Storage {
            client,
            origin: url.origin().ascii_serialization(),
            token,
            restore_token,
        })
    }

    fn object_url(&self, scope: &Scope, sha: &str) -> String {
        let d = scope.account.device;
        format!(
            "{}/v1/objects/{}/{}/{}/{}",
            self.origin, d.org_id, d.user_id, scope.project, sha
        )
    }

    async fn get(
        &self,
        scope: &Scope,
        inventory: BTreeMap<String, u32>,
    ) -> Result<BTreeMap<String, String>, ApiError> {
        let token = self.restore_token.as_ref().ok_or_else(unavailable)?;
        let mut blobs = BTreeMap::new();
        for (sha, size) in inventory {
            let mut response = self
                .client
                .get(self.object_url(scope, &sha))
                .bearer_auth(token)
                .header(header::CACHE_CONTROL, "no-store")
                .send()
                .await
                .map_err(|_| unavailable())?;
            if response.status() != StatusCode::OK
                || response
                    .content_length()
                    .is_some_and(|n| n != u64::from(size))
            {
                return Err(unavailable());
            }
            let size = size as usize;
            let mut bytes = Vec::with_capacity(size);
            while let Some(chunk) = response.chunk().await.map_err(|_| unavailable())? {
                if chunk.len() > size - bytes.len() {
                    return Err(unavailable());
                }
                bytes.extend_from_slice(&chunk);
            }
            if !capture::valid_content(&bytes, size, &sha) {
                return Err(unavailable());
            }
            blobs.insert(sha, STANDARD.encode(bytes));
        }
        Ok(blobs)
    }

    async fn put(&self, scope: &Scope, blobs: Vec<(String, Vec<u8>)>) -> Result<(), ApiError> {
        for (sha, bytes) in blobs {
            let response = self
                .client
                .put(self.object_url(scope, &sha))
                .bearer_auth(&self.token)
                .header(header::CONTENT_TYPE, "application/octet-stream")
                .body(bytes)
                .send()
                .await
                .map_err(|_| unavailable())?;
            if !matches!(response.status().as_u16(), 200 | 201 | 204) {
                return Err(unavailable());
            }
        }
        Ok(())
    }
}

#[test]
fn storage_requires_an_explicit_secret_and_a_safe_origin() {
    let token = "x".repeat(32);
    for url in [
        "http://service.invalid",
        "https://user:password@service.invalid",
        "https://service.invalid/path",
        "https://service.invalid/?query",
        "https://service.invalid/#fragment",
    ] {
        assert!(Storage::new(url, token.clone(), None).is_err());
    }
    let local = "http://127.0.0.1:8082";
    assert!(Storage::new(local, String::new(), None).is_err());
    assert!(Storage::new(local, format!("{token}\n"), None).is_err());
    assert!(Storage::new(local, token.clone(), None).is_ok());
    assert!(Storage::new(local, token.clone(), Some(token.clone())).is_err());
    assert!(Storage::new(local, token.clone(), Some("short".into())).is_err());
    assert!(Storage::new(
        "https://service.invalid/",
        token.clone(),
        Some("r".repeat(32))
    )
    .is_err());
    assert!(Storage::new("https://service.invalid/", token, None).is_ok());
}

fn unavailable() -> ApiError {
    ApiError::execution(
        StatusCode::SERVICE_UNAVAILABLE,
        "storage_unavailable",
        "project transfer incomplete",
    )
}

#[derive(Deserialize)]
struct ProjectPath {
    project: Uuid,
    generation: Option<i64>,
}

struct Caller {
    scope: Scope,
    generation: Option<i64>,
}

impl FromRequestParts<Service> for Caller {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, state: &Service) -> Result<Self, ApiError> {
        let Path(ProjectPath {
            project,
            generation,
        }) = Path::<ProjectPath>::from_request_parts(parts, state)
            .await
            .map_err(|_| ApiError::invalid_request("invalid project UUID or generation"))?;
        let account = Account::from_request_parts(parts, state).await?;
        Ok(Self {
            scope: Scope {
                account,
                project,
                require_offer: state.invited.is_some(),
            },
            generation,
        })
    }
}

// Both account-wide and project routes authenticate before buffering a body.
struct Account {
    device: devices::AuthedDevice,
    protocol: ClientProtocol,
    token_hash: [u8; 32],
    _slot: OwnedSemaphorePermit,
}

impl FromRequestParts<Service> for Account {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, state: &Service) -> Result<Self, ApiError> {
        let (scheme, token) = parts
            .headers
            .get(header::AUTHORIZATION)
            .and_then(|v| v.to_str().ok())
            .and_then(|s| s.split_once(' '))
            .ok_or_else(ApiError::unauthorized)?;
        if !scheme.eq_ignore_ascii_case("bearer")
            || token.is_empty()
            || token.contains(char::is_whitespace)
        {
            return Err(ApiError::unauthorized());
        }
        // A suspended session is still valid. Returning a 401 here would
        // tell the Mac to discard the credential it needs after resumption.
        let device = match devices::session(&state.db, token).await? {
            Some(devices::Session::Active(device)) => device,
            Some(devices::Session::Suspended(_)) => return Err(ApiError::account_suspended()),
            None => return Err(ApiError::unauthorized()),
        };
        if device.platform != Platform::Macos {
            return Err(ApiError::forbidden("Mac registration required"));
        }
        if state
            .invited
            .is_some_and(|owner| owner != (device.org_id, device.user_id))
        {
            return Err(ApiError::forbidden("private beta invitation required"));
        }
        let protocol = match parts.headers.get("B4-Protocol") {
            None => ClientProtocol::LEGACY,
            Some(v) => ClientProtocol::new(
                v.to_str()
                    .ok()
                    .and_then(|s| s.trim().parse().ok())
                    .ok_or_else(|| ApiError::invalid_request("invalid B4-Protocol"))?,
            ),
        };
        let slot = state
            .slots
            .clone()
            .try_acquire_owned()
            .map_err(|_| ApiError::rate_limited())?;
        Ok(Self {
            device,
            protocol,
            token_hash: hash_token(token),
            _slot: slot,
        })
    }
}

async fn plan(
    State(service): State<Service>,
    caller: Caller,
    ApiJson(mut body): ApiJson<Request>,
) -> Result<Json<Value>, ApiError> {
    if body.blobs.is_some() {
        return Err(ApiError::invalid_request("plan accepts metadata only"));
    }
    body.validate()?;
    let missing = match caller.scope.plan(&service.db, &body).await? {
        Plan::Missing(files, _) => files.into_keys().collect::<Vec<_>>(),
        Plan::Replay(_) => vec![],
    };
    Ok(Json(json!({"missing":missing})))
}

async fn commit(
    State(service): State<Service>,
    caller: Caller,
    ApiJson(mut body): ApiJson<Request>,
) -> Result<Json<Receipt>, ApiError> {
    body.validate()?;
    if body.blobs.is_none() {
        return Err(ApiError::invalid_request("commit requires blobs"));
    }
    let (missing, registration) = match caller.scope.plan(&service.db, &body).await? {
        Plan::Missing(files, registration) => (files, registration),
        Plan::Replay(receipt) => {
            body.validate_replay()?;
            return Ok(Json(receipt));
        }
    };
    let blobs = body.decode(&missing)?;
    tokio::time::timeout(
        Duration::from_secs(60),
        service.storage.put(&caller.scope, blobs),
    )
    .await
    .map_err(|_| unavailable())??;
    Ok(Json(
        caller.scope.commit(&service.db, body, registration).await?,
    ))
}

#[derive(Deserialize)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct Pause {
    request_id: Uuid,
    #[serde(default)]
    writer_generation: i64,
}

async fn pause(
    State(service): State<Service>,
    caller: Caller,
    ApiJson(pause): ApiJson<Pause>,
) -> Result<Json<Receipt>, ApiError> {
    Ok(Json(
        caller
            .scope
            .pause(&service.db, pause.request_id, pause.writer_generation)
            .await?,
    ))
}

async fn status(State(service): State<Service>, caller: Caller) -> Result<Json<Receipt>, ApiError> {
    Ok(Json(caller.scope.status(&service.db).await?))
}

/// Serve the project routes only after explicit operator configuration.
pub fn router(
    db: Db,
    url: &str,
    token: String,
    restore_token: Option<String>,
) -> Result<Router, &'static str> {
    routes(db, url, token, restore_token, false, None)
}

/// Explicitly opt into short-lived read-only phone grants for the hosted beta.
pub fn router_with_phone_status(
    db: Db,
    url: &str,
    token: String,
    restore_token: Option<String>,
) -> Result<Router, &'static str> {
    routes(db, url, token, restore_token, true, None)
}

/// Only the invited beta identity may use project routes on the shared test Hub.
pub async fn invited_router(
    db: Db,
    url: &str,
    token: String,
    restore_token: Option<String>,
    owner: (Uuid, Uuid),
) -> Result<Router, &'static str> {
    registry::offer::verify_schema(&db).await?;
    routes(db, url, token, restore_token, true, Some(owner))
}

fn routes(
    db: Db,
    url: &str,
    token: String,
    restore_token: Option<String>,
    phone_status: bool,
    invited: Option<(Uuid, Uuid)>,
) -> Result<Router, &'static str> {
    let state = Service {
        db,
        invited,
        grants: Default::default(),
        storage: Arc::new(Storage::new(url, token, restore_token)?),
        slots: Arc::new(Semaphore::new(4)),
    };
    let mut routes = Router::new();
    if phone_status {
        routes = routes
            .route(
                "/v1/projects/{project}/preview-consent",
                post(registry::offer::consent),
            )
            .route("/v1/projects/{project}/phone-status", post(phone::issue))
            .route("/v1/phone/status", get(phone::read));
    }
    if invited.is_some() {
        routes = routes.route(
            "/v1/projects/{project}/preview-offer",
            get(registry::offer::discover),
        );
    }
    Ok(routes
        .route("/v1/projects/usage", get(registry::usage::read))
        .route("/v1/projects/backups", get(history::backups))
        .route("/v1/projects/{project}/plan", post(plan))
        .route(
            "/v1/projects/{project}/commit",
            post(commit).layer(DefaultBodyLimit::max(15 * 1024 * 1024)),
        )
        .route("/v1/projects/{project}/pause", post(pause))
        .route("/v1/projects/{project}/status", get(status))
        .route("/v1/projects/{project}/writer", get(writer::inspect))
        .route("/v1/projects/{project}/release", post(writer::release))
        .route("/v1/projects/{project}/claim", post(writer::claim))
        .route("/v1/projects/{project}/history", get(history::list))
        .route(
            "/v1/projects/{project}/revisions/{generation}",
            get(history::restore),
        )
        .fallback(|| async { ApiError::not_found() })
        .layer(axum::middleware::map_response(
            |mut response: Response| async move {
                response.headers_mut().insert(
                    header::CACHE_CONTROL,
                    header::HeaderValue::from_static("no-store"),
                );
                response
            },
        ))
        .with_state(state))
}
