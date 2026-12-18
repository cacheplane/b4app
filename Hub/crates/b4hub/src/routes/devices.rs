//! Revoking the authenticated device (`DELETE /v1/devices/self`) and the user's devices
//! (`GET /v1/devices`). `GET /v1/me` is in [`crate::routes::me`].

use crate::routes::step_up::StepUp;
use axum::extract::State;
use axum::http::{HeaderMap, StatusCode};
use axum::Json;
use b4hub_db::devices::{self, Platform};
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::{bearer_token, AuthedDevice};
use crate::error::{ApiError, ApiJson};
use crate::maintenance::WritesAllowed;
use crate::relay::Close;
use crate::serve::AppState;
use crate::signals;

pub async fn revoke_self(
    State(state): State<AppState>,
    device: AuthedDevice,
    WritesAllowed: WritesAllowed,
) -> Result<StatusCode, ApiError> {
    devices::revoke_self(&state.db, device.org_id, device.device_id).await?;
    disconnected(&state, device.0).await;
    Ok(StatusCode::NO_CONTENT)
}

#[derive(serde::Deserialize)]
#[serde(deny_unknown_fields, rename_all = "camelCase")]
pub struct RevokeRequest {
    device_id: Uuid,
    revision: Uuid,
}

pub async fn revoke_other(
    State(state): State<AppState>,
    caller: AuthedDevice,
    WritesAllowed: WritesAllowed,
    headers: HeaderMap,
    step_up: StepUp,
    ApiJson(request): ApiJson<RevokeRequest>,
) -> Result<StatusCode, ApiError> {
    let key = devices::SessionKey::of(bearer_token(&headers).ok_or_else(ApiError::unauthorized)?);
    step_up.require(&state, &caller).await?;
    let platform = devices::revoke_other(
        &state.db,
        caller.0,
        key,
        request.device_id,
        request.revision,
    )
    .await?
    .ok_or_else(ApiError::not_found)?;
    disconnected(
        &state,
        devices::AuthedDevice {
            device_id: request.device_id,
            platform,
            ..caller.0
        },
    )
    .await;
    Ok(StatusCode::NO_CONTENT)
}

async fn disconnected(state: &AppState, device: devices::AuthedDevice) {
    // A revoked device's link ends now, not at its next heartbeat.
    let had_link = state.relay.close(device.device_id, Close::revoked());
    // With a link, the link's own end tells the user's phones. Without one, a Mac that was offline
    // still leaves their list now.
    if !had_link && device.platform == Platform::Macos {
        state
            .relay
            .broadcast_presence(&state.db, device.org_id, device.user_id)
            .await;
    }
    // The link, or the user's phones, may be on another instance.
    signals::sessions_changed(state, device.org_id, device.user_id).await;
}

/// `GET /v1/devices`: every device of the authenticated user, revoked ones included.
pub async fn list(
    State(state): State<AppState>,
    device: AuthedDevice,
) -> Result<Json<Value>, ApiError> {
    let devices = devices::list(&state.db, device.org_id, device.user_id).await?;
    let devices: Vec<Value> = devices
        .into_iter()
        .map(|d| {
            json!({
                "id": d.id.to_string(),
                "revision": d.revision,
                "isCurrent": d.id == device.device_id,
                "name": d.name,
                "platform": d.platform,
                "lastSeenAt": d.last_seen_at,
                "revokedAt": d.revoked_at,
            })
        })
        .collect();
    Ok(Json(json!({ "devices": devices })))
}
