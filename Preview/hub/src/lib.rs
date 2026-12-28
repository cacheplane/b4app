//! Loopback companion to a local B4 Hub, using that Hub's device sessions
//! and protocol floor. No new authentication scheme or public listener.
mod capture;
mod registry;

use std::net::IpAddr;
use std::sync::Arc;
use std::time::Duration;

use axum::extract::{DefaultBodyLimit, FromRequestParts, Path, State};
use axum::http::{header, request::Parts, StatusCode};
use axum::routing::{get, post};
use axum::{Json, Router};
use b4hub::error::{ApiError, ApiJson};
use b4hub_core::{protocol::ClientProtocol, tokens::hash_token};
use b4hub_db::{
    devices::{self, Platform},
    Db,
};
use reqwest::{redirect::Policy, Client};
use serde::Deserialize;
use serde_json::{json, Value};
use tokio::sync::{OwnedSemaphorePermit, Semaphore};
use url::Url;
use uuid::Uuid;

use capture::Request;
use registry::{Plan, Receipt, Scope};

#[derive(Clone)]
struct Service {
    db: Db,
    storage: Arc<Storage>,
    slots: Arc<Semaphore>,
}

struct Storage {
    client: Client,
    origin: String,
    token: String,
}

impl Storage {
    fn new(url: &str, token: String) -> Result<Self, &'static str> {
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
        if !(32..=4096).contains(&token.len()) || !token.bytes().all(|c| c.is_ascii_graphic()) {
            return Err("invalid B4HUB_PROJECT_STORAGE_TOKEN");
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
        })
    }

    async fn put(&self, scope: &Scope, blobs: Vec<(String, Vec<u8>)>) -> Result<(), ApiError> {
        let d = scope.device;
        for (sha, bytes) in blobs {
            let path = format!(
                "{}/v1/objects/{}/{}/{}/{}",
                self.origin, d.org_id, d.user_id, scope.project, sha
            );
            let response = self
                .client
                .put(path)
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
        assert!(Storage::new(url, token.clone()).is_err());
    }
    let local = "http://127.0.0.1:8082";
    assert!(Storage::new(local, String::new()).is_err());
    assert!(Storage::new(local, format!("{token}\n")).is_err());
    assert!(Storage::new(local, token.clone()).is_ok());
    assert!(Storage::new("https://service.invalid/", token).is_ok());
}

fn unavailable() -> ApiError {
    ApiError::execution(
        StatusCode::SERVICE_UNAVAILABLE,
        "storage_unavailable",
        "project transfer incomplete",
    )
}

// Admission and a concurrency bound happen before buffering the JSON body.
struct Caller {
    scope: Scope,
    _slot: OwnedSemaphorePermit,
}
impl FromRequestParts<Service> for Caller {
    type Rejection = ApiError;

    async fn from_request_parts(parts: &mut Parts, state: &Service) -> Result<Self, ApiError> {
        let Path(project) = Path::<String>::from_request_parts(parts, state)
            .await
            .map_err(|_| ApiError::not_found())?;
        let project = Uuid::parse_str(&project)
            .map_err(|_| ApiError::invalid_request("expected project UUID"))?;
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
        let device = devices::authenticate(&state.db, token)
            .await?
            .ok_or_else(ApiError::unauthorized)?;
        if device.platform != Platform::Macos {
            return Err(ApiError::forbidden("Mac registration required"));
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
            scope: Scope {
                device,
                project,
                protocol,
                token_hash: hash_token(token),
            },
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
}

async fn pause(
    State(service): State<Service>,
    caller: Caller,
    ApiJson(pause): ApiJson<Pause>,
) -> Result<Json<Receipt>, ApiError> {
    Ok(Json(
        caller.scope.pause(&service.db, pause.request_id).await?,
    ))
}

async fn status(State(service): State<Service>, caller: Caller) -> Result<Json<Receipt>, ApiError> {
    Ok(Json(caller.scope.status(&service.db).await?))
}

/// Serve the project routes only after explicit operator configuration.
pub fn router(db: Db, url: &str, token: String) -> Result<Router, &'static str> {
    let state = Service {
        db,
        storage: Arc::new(Storage::new(url, token)?),
        slots: Arc::new(Semaphore::new(4)),
    };
    Ok(Router::new()
        .route("/v1/projects/{project}/plan", post(plan))
        .route(
            "/v1/projects/{project}/commit",
            post(commit).layer(DefaultBodyLimit::max(15 * 1024 * 1024)),
        )
        .route("/v1/projects/{project}/pause", post(pause))
        .route("/v1/projects/{project}/status", get(status))
        .fallback(|| async { ApiError::not_found() })
        .with_state(state))
}
