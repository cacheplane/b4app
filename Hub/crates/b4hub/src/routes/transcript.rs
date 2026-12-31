//! `GET /v1/threads/{id}/transcript`: one thread's transcript, for a device whose copy was dropped
//! while the thread was withheld and that the feed, which only moves forward, will not send again.

use axum::extract::{Path, RawQuery, State};
use axum::Json;
use b4hub_core::change::{TranscriptPage, MAX_PAGE_BYTES, MAX_PULL_LIMIT};
use b4hub_db::window;

use super::changes::number;
use crate::auth::AuthedDevice;
use crate::error::ApiError;
use crate::protocol::SyncProtocol;
use crate::serve::AppState;

pub async fn get(
    State(state): State<AppState>,
    device: AuthedDevice,
    SyncProtocol(protocol): SyncProtocol,
    Path(thread_id): Path<String>,
    RawQuery(query): RawQuery,
) -> Result<Json<TranscriptPage>, ApiError> {
    let after = position(query.as_deref())?;
    let page = window::transcript(
        &state.db,
        &device,
        &thread_id,
        after,
        MAX_PULL_LIMIT,
        MAX_PAGE_BYTES,
        protocol,
    )
    .await?;
    Ok(Json(page))
}

/// The item to continue after, from `afterSequence` and `afterId`: both, or neither for the
/// start. Other parameters are ignored.
fn position(query: Option<&str>) -> Result<Option<(i64, String)>, ApiError> {
    let (mut sequence, mut id) = (None, None);
    for (name, value) in url::form_urlencoded::parse(query.unwrap_or_default().as_bytes()) {
        match name.as_ref() {
            "afterSequence" => sequence = Some(number(&name, &value)?),
            "afterId" => id = Some(value.into_owned()),
            _ => {}
        }
    }
    match (sequence, id) {
        (Some(sequence), Some(id)) => Ok(Some((sequence, id))),
        (None, None) => Ok(None),
        _ => Err(ApiError::invalid_request(
            "afterSequence and afterId go together",
        )),
    }
}
