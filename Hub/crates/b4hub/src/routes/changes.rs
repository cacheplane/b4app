//! `POST /v1/changes` (upload a batch) and `GET /v1/changes` (the long-poll feed).

use std::collections::HashMap;
use std::future::Future;
use std::sync::Mutex;
use std::time::{Duration, Instant};

use axum::extract::{DefaultBodyLimit, FromRequestParts, RawQuery, State};
use axum::http::request::Parts;
use axum::routing::{post, MethodRouter};
use axum::Json;
use b4hub_core::change::{Change, Page, MAX_PULL_LIMIT, MAX_PUSH_CHANGES};
use b4hub_db::{changes, devices};
use serde::Deserialize;
use serde_json::{json, Value};
use uuid::Uuid;

use crate::auth::AuthedDevice;
use crate::error::{ApiError, ApiJson};
use crate::maintenance::WritesAllowed;
use crate::notify::Notifier;
use crate::protocol::SyncProtocol;
use crate::push::{self, Message};
use crate::serve::{AppState, Shutdown};

/// The longest a pull waits for a change, in seconds, whatever `wait` asks for.
pub const MAX_WAIT_SECS: u64 = 25;

/// The largest push body accepted. A batch of up to [`MAX_PUSH_CHANGES`] changes may carry
/// several values near the 1 MiB the client truncates to. A value over
/// `MAX_PAYLOAD_BYTES` is rejected per change by `changes::push`; this only bounds what the
/// server will buffer.
pub const MAX_PUSH_BODY_BYTES: usize = 32 * 1024 * 1024;

#[derive(Debug, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct PushRequest {
    pub changes: Vec<Change>,
}

/// How long after logging a user's refused push the next one is logged.
const CEILING_LOG_INTERVAL: Duration = Duration::from_secs(60 * 60);

/// When each user's push was last logged as refused at the ceiling, so a Mac that keeps retrying
/// costs one line an hour. In memory, per instance; it holds only the users logged in the last
/// hour.
#[derive(Debug, Default)]
pub struct CeilingLog(Mutex<HashMap<Uuid, Instant>>);

impl CeilingLog {
    /// True when no refusal of `user_id` was logged within the hour before `now`, and then records
    /// this one.
    pub fn should_log(&self, user_id: Uuid, now: Instant) -> bool {
        let mut logged = self
            .0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner());
        logged.retain(|_, at| now.saturating_duration_since(*at) < CEILING_LOG_INTERVAL);
        if logged.contains_key(&user_id) {
            return false;
        }
        logged.insert(user_id, now);
        true
    }

    /// Logs that `device`'s push was refused, unless one of its user's was logged within the hour.
    fn refused(&self, device: &devices::AuthedDevice, stored_bytes: i64, ceiling: u64) {
        if self.should_log(device.user_id, Instant::now()) {
            tracing::warn!(
                org = %device.org_id,
                user = %device.user_id,
                device = %device.device_id,
                stored_bytes,
                ceiling,
                "refused a push at the storage ceiling"
            );
        }
    }

    #[cfg(test)]
    fn len(&self) -> usize {
        self.0
            .lock()
            .unwrap_or_else(|poisoned| poisoned.into_inner())
            .len()
    }
}

/// An extractor that refuses a Mac's push while its account is at its retention ceiling. Put it
/// after `AuthedDevice`, `SyncProtocol` and `WritesAllowed` (whose refusals win) and before the
/// body extractor, so a refused batch is never read. It takes no lock, so it only saves work:
/// `changes::push_for_protocol` decides.
#[derive(Debug, Clone, Copy)]
pub struct UnderCeiling;

impl FromRequestParts<AppState> for UnderCeiling {
    type Rejection = ApiError;

    async fn from_request_parts(
        parts: &mut Parts,
        state: &AppState,
    ) -> Result<UnderCeiling, ApiError> {
        // The handler's `AuthedDevice` left itself here; a handler without one authenticates now.
        let device = match parts.extensions.get::<AuthedDevice>() {
            Some(device) => *device,
            None => AuthedDevice::from_request_parts(parts, state).await?,
        };
        match changes::at_ceiling(&state.db, &device).await? {
            Some((stored_bytes, ceiling)) => {
                state.ceiling_log.refused(&device, stored_bytes, ceiling);
                Err(ApiError::storage_ceiling(stored_bytes, ceiling))
            }
            None => Ok(UnderCeiling),
        }
    }
}

/// The `/v1/changes` method router: `POST` pushes (with the larger body limit) and `GET` pulls.
pub fn route() -> MethodRouter<AppState> {
    post(push)
        .layer(DefaultBodyLimit::max(MAX_PUSH_BODY_BYTES))
        .get(pull)
}

async fn push(
    State(state): State<AppState>,
    device: AuthedDevice,
    SyncProtocol(protocol): SyncProtocol,
    WritesAllowed: WritesAllowed,
    UnderCeiling: UnderCeiling,
    ApiJson(request): ApiJson<PushRequest>,
) -> Result<Json<Value>, ApiError> {
    if request.changes.len() > MAX_PUSH_CHANGES {
        return Err(ApiError::invalid_request(format!(
            "a push carries at most {MAX_PUSH_CHANGES} changes"
        )));
    }
    // A value over the size limit and a malformed clock are not refused here: `changes::push`
    // rejects each on its own, so the rest of the batch still lands and the client's queue moves.
    let mut outcome = changes::push_for_protocol(&state.db, &device, &request.changes, protocol)
        .await
        .inspect_err(|error| {
            // The ceiling was reached after `UnderCeiling` let the request through.
            if let b4hub_db::Error::StorageCeiling {
                stored_bytes,
                ceiling,
            } = error
            {
                state.ceiling_log.refused(&device, *stored_bytes, *ceiling);
            }
        })?;
    // After the commit, so a woken pull finds the changes: this instance's pulls at once, the
    // other instances' through the database. A failed announce costs their pulls at most their
    // wait, so it is logged rather than failing a push that has landed.
    state.notifier.wake(device.org_id);
    if let Err(error) =
        b4hub_db::signals::announce(&state.db, device.org_id, state.instances.id()).await
    {
        tracing::error!(%error, "announcing a push to the other instances failed");
    }
    // Also after the commit, and on a task of its own: the response never waits on a sender.
    let messages: Vec<Message> = std::mem::take(&mut outcome.notifications)
        .into_iter()
        .map(Message::Alert)
        .chain(
            std::mem::take(&mut outcome.withdrawals)
                .into_iter()
                .map(Message::Withdraw),
        )
        .chain(
            std::mem::take(&mut outcome.refreshes)
                .into_iter()
                .map(Message::Refresh),
        )
        .collect();
    if let Some(sender) = &state.push {
        push::deliver(sender.clone(), state.db.clone(), device.org_id, messages);
    }
    let mut body = json!({ "acceptedThrough": outcome.accepted_through });
    if !outcome.rejected.is_empty() {
        body["rejected"] = outcome
            .rejected
            .iter()
            .map(|r| json!({ "deviceSeq": r.device_seq, "code": r.code }))
            .collect();
    }
    Ok(Json(body))
}

/// The query of `GET /v1/changes`. Absent parameters take their defaults; unknown ones are
/// ignored.
struct PullParams {
    after: i64,
    limit: usize,
    wait: Duration,
}

impl PullParams {
    fn parse(query: Option<&str>) -> Result<PullParams, ApiError> {
        let mut params = PullParams {
            after: 0,
            limit: MAX_PULL_LIMIT,
            wait: Duration::ZERO,
        };
        for (name, value) in url::form_urlencoded::parse(query.unwrap_or_default().as_bytes()) {
            match name.as_ref() {
                "after" => params.after = number(&name, &value)?,
                "limit" => {
                    let limit: i64 = number(&name, &value)?;
                    params.limit = usize::try_from(limit).unwrap_or(0).clamp(1, MAX_PULL_LIMIT);
                }
                "wait" => {
                    let seconds: u64 = number(&name, &value)?;
                    params.wait = Duration::from_secs(seconds.min(MAX_WAIT_SECS));
                }
                _ => {}
            }
        }
        Ok(params)
    }
}

/// The number a query parameter holds.
pub(super) fn number<T: std::str::FromStr>(name: &str, value: &str) -> Result<T, ApiError> {
    value
        .parse()
        .map_err(|_| ApiError::invalid_request(format!("{name} must be a whole number")))
}

/// Runs `query` and, when it returns a page with nothing to report and `wait` is not zero, waits
/// for a push to the org (or `wait`, or shutdown) and runs `query` once more. A page without
/// changes is still news when a thread's state changed, or when more follows it: everything in it
/// was withheld.
///
/// The wake-up future is taken *before* the first query, which is what closes the lost-wakeup
/// gap: a push that commits after that point either is seen by the query or completes the
/// future, so the wait cannot sleep through it. Keep that order: the unit test
/// `a_push_during_the_first_query_is_not_slept_through` fails if it changes.
async fn long_poll<F, Fut, E>(
    notifier: &Notifier,
    org: Uuid,
    wait: Duration,
    shutdown: &Shutdown,
    mut query: F,
) -> Result<Page, E>
where
    F: FnMut() -> Fut,
    Fut: Future<Output = Result<Page, E>>,
{
    let notified = notifier.notified(org);
    let page = query().await?;
    let news = !page.changes.is_empty() || !page.window.is_empty() || page.more;
    if news || wait.is_zero() || shutdown.is_triggered() {
        return Ok(page);
    }
    let mut stopping = shutdown.subscribe();
    tokio::select! {
        () = notified => {}
        () = tokio::time::sleep(wait) => {}
        // Shutdown: answer with whatever is there now instead of holding the connection.
        _ = stopping.wait_for(|down| *down) => {}
    }
    query().await
}

async fn pull(
    State(state): State<AppState>,
    device: AuthedDevice,
    SyncProtocol(protocol): SyncProtocol,
    RawQuery(query): RawQuery,
) -> Result<Json<Page>, ApiError> {
    let params = PullParams::parse(query.as_deref())?;
    // A cursor behind the retention horizon comes back from `changes::pull` as `ResyncRequired`
    // (410); the check lives there so it shares a snapshot with the rows it guards.
    let page = long_poll(
        &state.notifier,
        device.org_id,
        params.wait,
        &state.shutdown,
        || changes::pull_for_protocol(&state.db, &device, params.after, params.limit, protocol),
    )
    .await?;
    Ok(Json(page))
}

#[cfg(test)]
mod tests {
    use std::convert::Infallible;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::time::Instant;

    use b4hub_core::change::{ChangeOp, StoredChange, WindowEntry};

    use super::*;

    const WAIT: Duration = Duration::from_secs(5);

    fn empty() -> Page {
        Page {
            changes: vec![],
            next: 0,
            more: false,
            window: vec![],
        }
    }

    fn one_change() -> Page {
        Page {
            changes: vec![StoredChange {
                hub_seq: 1,
                device_id: Uuid::from_u128(1),
                device_seq: 1,
                wall: 0,
                table: "connections".into(),
                row_id: "c".into(),
                op: ChangeOp::Delete,
                column: None,
                value: None,
                hlc: "000000000000-0000-dev".into(),
            }],
            next: 1,
            more: false,
            window: vec![],
        }
    }

    /// A push that commits while the first query is running, after the query has read its
    /// (empty) snapshot: the query wakes the org and still returns an empty page. With the
    /// wake-up future taken before the query, the wait ends at once and the second query sees the
    /// push; taken after, the wake is lost and the poll sleeps the whole `WAIT`.
    #[tokio::test]
    async fn a_push_during_the_first_query_is_not_slept_through() {
        let (notifier, shutdown, org) =
            (Notifier::default(), Shutdown::default(), Uuid::from_u128(7));
        let calls = AtomicUsize::new(0);
        let started = Instant::now();
        let page = long_poll(&notifier, org, WAIT, &shutdown, || {
            let call = calls.fetch_add(1, Ordering::SeqCst);
            let notifier = &notifier;
            async move {
                Ok::<_, Infallible>(if call == 0 {
                    notifier.wake(org); // the push commits after the query's snapshot
                    empty()
                } else {
                    one_change()
                })
            }
        })
        .await
        .unwrap();
        assert!(
            started.elapsed() < Duration::from_secs(1),
            "{:?}",
            started.elapsed()
        );
        assert_eq!(calls.load(Ordering::SeqCst), 2);
        assert_eq!(page.changes.len(), 1);
    }

    #[tokio::test]
    async fn a_page_with_changes_or_no_wait_returns_without_waiting() {
        let (notifier, shutdown, org) =
            (Notifier::default(), Shutdown::default(), Uuid::from_u128(7));
        let calls = AtomicUsize::new(0);
        let page = long_poll(&notifier, org, WAIT, &shutdown, || {
            calls.fetch_add(1, Ordering::SeqCst);
            async { Ok::<_, Infallible>(one_change()) }
        })
        .await
        .unwrap();
        assert_eq!((page.changes.len(), calls.load(Ordering::SeqCst)), (1, 1));

        let page = long_poll(&notifier, org, Duration::ZERO, &shutdown, || {
            calls.fetch_add(1, Ordering::SeqCst);
            async { Ok::<_, Infallible>(empty()) }
        })
        .await
        .unwrap();
        assert_eq!((page.changes.len(), calls.load(Ordering::SeqCst)), (0, 2));
    }

    /// A page can hold no change and still be news: everything in it was withheld and more
    /// follows, or only a thread's state changed.
    #[tokio::test]
    async fn an_empty_page_with_more_or_a_state_change_returns_without_waiting() {
        let (notifier, shutdown, org) =
            (Notifier::default(), Shutdown::default(), Uuid::from_u128(7));
        let more = Page {
            more: true,
            ..empty()
        };
        let state_change = Page {
            window: vec![WindowEntry {
                thread_id: "t".into(),
                served: false,
                has_transcript: true,
            }],
            ..empty()
        };
        for expected in [more, state_change] {
            let calls = AtomicUsize::new(0);
            let page = long_poll(&notifier, org, WAIT, &shutdown, || {
                calls.fetch_add(1, Ordering::SeqCst);
                async { Ok::<_, Infallible>(expected.clone()) }
            })
            .await
            .unwrap();
            assert_eq!(page, expected);
            assert_eq!(calls.load(Ordering::SeqCst), 1);
        }
    }

    #[tokio::test]
    async fn an_empty_poll_waits_out_the_timeout_then_queries_once_more() {
        let (notifier, shutdown, org) =
            (Notifier::default(), Shutdown::default(), Uuid::from_u128(7));
        let calls = AtomicUsize::new(0);
        let started = Instant::now();
        let page = long_poll(
            &notifier,
            org,
            Duration::from_millis(100),
            &shutdown,
            || {
                calls.fetch_add(1, Ordering::SeqCst);
                async { Ok::<_, Infallible>(empty()) }
            },
        )
        .await
        .unwrap();
        assert!(page.changes.is_empty());
        assert_eq!(calls.load(Ordering::SeqCst), 2);
        assert!(started.elapsed() >= Duration::from_millis(90));
    }

    #[tokio::test]
    async fn shutdown_ends_the_wait() {
        let (notifier, shutdown, org) =
            (Notifier::default(), Shutdown::default(), Uuid::from_u128(7));
        let stopper = shutdown.clone();
        let started = Instant::now();
        let poll = long_poll(&notifier, org, WAIT, &shutdown, || async {
            Ok::<_, Infallible>(empty())
        });
        let stop = async {
            tokio::time::sleep(Duration::from_millis(100)).await;
            stopper.trigger();
        };
        let (page, ()) = tokio::join!(poll, stop);
        assert!(page.unwrap().changes.is_empty());
        assert!(started.elapsed() < Duration::from_secs(1));
    }

    #[test]
    fn users_refused_over_an_hour_ago_are_forgotten() {
        let log = CeilingLog::default();
        let start = Instant::now();
        for n in 0..50 {
            assert!(log.should_log(Uuid::from_u128(n), start));
        }
        assert_eq!(log.len(), 50);
        // A call that logs nothing itself drops them too.
        let recent = Uuid::from_u128(1000);
        assert!(log.should_log(recent, start + Duration::from_secs(1)));
        assert!(!log.should_log(recent, start + CEILING_LOG_INTERVAL));
        assert_eq!(log.len(), 1);
    }

    fn parse(query: &str) -> Result<PullParams, ApiError> {
        PullParams::parse(Some(query))
    }

    #[test]
    fn defaults_and_clamps() {
        let defaults = PullParams::parse(None).unwrap();
        assert_eq!(
            (defaults.after, defaults.limit, defaults.wait),
            (0, MAX_PULL_LIMIT, Duration::ZERO)
        );
        let params = parse("after=7&limit=5000&wait=999&other=1").unwrap();
        assert_eq!(params.after, 7);
        assert_eq!(params.limit, MAX_PULL_LIMIT);
        assert_eq!(params.wait, Duration::from_secs(MAX_WAIT_SECS));
        assert_eq!(parse("limit=0").unwrap().limit, 1);
        assert_eq!(parse("limit=-3").unwrap().limit, 1);
        assert_eq!(parse("wait=3").unwrap().wait, Duration::from_secs(3));
        assert_eq!(parse("after=-1").unwrap().after, -1);
    }

    #[test]
    fn non_numbers_are_invalid_requests() {
        for query in ["after=x", "limit=", "wait=-1", "wait=1.5"] {
            let error = parse(query).err().unwrap_or_else(|| panic!("{query}"));
            assert_eq!(error.code, "invalid_request", "{query}");
        }
    }
}
