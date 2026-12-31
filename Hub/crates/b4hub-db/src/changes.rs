//! Change ingest and the feed. A device uploads its changes in batches; the hub records each in
//! the org's `changes` feed (idempotently, on the device's own sequence) and, the first time it
//! sees a change, applies it to the mirrored tables with the same semantics as the Mac's replay:
//! an insert upserts the columns it carries, an update sets one column, a delete marks the row
//! deleted. The hub never removes a synced row (D-089): a deleted row keeps its columns and its
//! column clocks with `deleted_at` set, every read leaves it out, and an insert of the same key
//! revives it. A change that cannot apply (an unknown table, a missing parent, a malformed shape)
//! is still recorded, so every device's feed stays complete, but it is skipped and counted.
//!
//! Concurrent edits converge by clock. Every change carries a hybrid logical clock (clamped if it
//! is more than five minutes ahead of the hub's wall clock); a column that merges
//! last-writer-wins (`threads.title`, ...) takes a change only when its clock is greater than the
//! clock of the change that last set it, recorded in `column_clocks`. A change that loses is
//! still recorded: the log is the history. Some changes are refused outright, reported per
//! change and not recorded, so no other device ever sees them: one a phone may not make
//! (anything but its writable columns and inserts of drafts and view settings), a settings row
//! id other than `view`, and a value over the size limit.
//!
//! Every statement runs in a tenant transaction. Mirrored rows are also keyed to the pushing
//! user: ids are client-chosen and unique only per org, so a second user of the org pushing the
//! same row id can neither overwrite, update, delete, nor adopt as a parent the first user's row.
//! The settings row is the exception: each user's `view` is a row of their own, stored as
//! `view:<userId>` (the feed keeps `view`, as pushed).

pub use b4hub_core::change::MAX_PAGE_BYTES;
use b4hub_core::change::{
    accepts_row_id, is_scrubbed, stored_row_id, table_spec, Change, ChangeOp, TableSpec,
    MAX_PAYLOAD_BYTES, MAX_PULL_LIMIT,
};
pub use b4hub_core::change::{Page, StoredChange};
use b4hub_core::entitlements::{Allowance, STORAGE_RETAINED_BYTES};
use b4hub_core::hlc::Hlc;
use b4hub_core::protocol::{ClientProtocol, CONNECTION_COLUMNS};
use b4hub_core::push::Kind;
use b4hub_core::writable::{is_clocked, is_never_cleared, is_phone_writable};
use serde_json::Value;
use sqlx::postgres::PgConnection;
use sqlx::types::Uuid;
use sqlx::{Acquire, FromRow, Postgres, Transaction};

use crate::devices::{AuthedDevice, Platform};
use crate::push::{self, Notification, Refresh, Withdrawal};
use crate::{entitlements, usage, window, Db, Error, Result};

/// What happened to one change that was new to the hub.
enum Applied {
    Yes,
    Skipped,
    /// A clocked column whose stored clock is newer; nothing was written.
    Lost,
}

/// A phone changed something only the Mac may change.
pub const COLUMN_NOT_WRITABLE: &str = "column_not_writable";

/// A settings change names a row id other than `view`: a device reaches only its own user's
/// settings row.
pub const INVALID_ROW_ID: &str = "invalid_row_id";

/// A change carries an `hlc` that is not in the clock form. A change with none is fine: it gets
/// one derived from its `wall`.
pub const INVALID_CLOCK: &str = "invalid_clock";

/// A change sets a column that is never cleared (`threads.userDeletedAt`) to null.
pub const CANNOT_CLEAR: &str = "cannot_clear";

/// A change's `value` is over [`MAX_PAYLOAD_BYTES`].
pub const PAYLOAD_TOO_LARGE: &str = "payload_too_large";

/// A change the hub refused: not recorded, not applied, reported to the pusher.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Rejected {
    pub device_seq: i64,
    pub code: &'static str,
}

/// The result of a push.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PushOutcome {
    /// The highest `device_seq` in the batch, refused changes included, so the client does not
    /// resend them.
    pub accepted_through: i64,
    pub rejected: Vec<Rejected>,
    /// The notifications the push's applied changes caused, decided in its transaction and to be
    /// delivered after the commit: in batch order, then by device id. Empty for a push that
    /// notifies nobody.
    pub notifications: Vec<Notification>,
    /// The background pushes that withdraw what the push ended (an answered or expired request,
    /// a read turn, a deleted thread): one per phone, by device id. Empty when nothing ended.
    pub withdrawals: Vec<Withdrawal>,
    /// Silent mirror wakes for applied archive-column updates, excluding phones already receiving
    /// an alert or withdrawal in this batch. Sent only after commit.
    pub refreshes: Vec<Refresh>,
}

/// The tables a phone may insert rows into: a draft, and the user's view settings row.
const PHONE_INSERTABLE: &[&str] = &["drafts", "viewSettings"];

/// Why `auth` may not make `change`, if it may not.
fn refusal(auth: &AuthedDevice, change: &Change) -> Option<&'static str> {
    let phone_allowed = match change.op {
        ChangeOp::Insert => PHONE_INSERTABLE.contains(&change.table.as_str()),
        ChangeOp::Update => change
            .column
            .as_deref()
            .is_some_and(|column| is_phone_writable(&change.table, column)),
        ChangeOp::Delete => false,
    };
    if auth.platform != Platform::Macos && !phone_allowed {
        return Some(COLUMN_NOT_WRITABLE);
    }
    if !accepts_row_id(&change.table, &change.row_id) {
        return Some(INVALID_ROW_ID);
    }
    if change.op == ChangeOp::Update
        && change
            .column
            .as_deref()
            .is_some_and(|column| is_never_cleared(&change.table, column))
        && change.value.as_ref().is_none_or(Value::is_null)
    {
        return Some(CANNOT_CLEAR);
    }
    if change.value_bytes() > MAX_PAYLOAD_BYTES {
        return Some(PAYLOAD_TOO_LARGE);
    }
    if change
        .hlc
        .as_deref()
        .is_some_and(|hlc| Hlc::parse(hlc).is_none())
    {
        return Some(INVALID_CLOCK);
    }
    None
}

/// The wall clock in milliseconds since the epoch.
fn now_ms() -> u64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |elapsed| u64::try_from(elapsed.as_millis()).unwrap_or(0))
}

/// The clock a change is stored and merged under: the one it carries (a malformed one was
/// refused before this) or, for a client that sends none, one derived from its wall time,
/// clamped to `now`.
fn stamp(auth: &AuthedDevice, change: &Change, now: u64) -> Hlc {
    let sent = change
        .hlc
        .as_deref()
        .and_then(Hlc::parse)
        .unwrap_or_else(|| Hlc::derived(change.wall, &auth.device_id.to_string()));
    let kept = sent.clamped(now);
    if kept != sent {
        tracing::info!(
            device = %auth.device_id,
            sent = %sent,
            kept = %kept,
            "clamped a change clock that was more than five minutes ahead"
        );
    }
    kept
}

/// Takes the org's push lock until the end of `tx`. Pushes to one org run one at a time, and so
/// does pruning its feed, so a prune never deletes rows a push is committing.
pub(crate) async fn lock_org(tx: &mut Transaction<'_, Postgres>, org_id: Uuid) -> Result<()> {
    sqlx::query("SELECT pg_advisory_xact_lock(hashtextextended('b4hub.changes:' || $1, 0))")
        .bind(org_id.to_string())
        .execute(&mut **tx)
        .await?;
    Ok(())
}

/// The oldest cursor the org's feed can serve: pruning has deleted every change up to and
/// including it. 0 until the org is first pruned.
pub(crate) async fn horizon(tx: &mut Transaction<'_, Postgres>, org_id: Uuid) -> Result<i64> {
    let horizon: Option<i64> =
        sqlx::query_scalar("SELECT horizon FROM org_sync_horizons WHERE org_id = $1")
            .bind(org_id)
            .fetch_optional(&mut **tx)
            .await?;
    Ok(horizon.unwrap_or(0))
}

// Private protocol state has no sync representation, even as an unknown forward-compatible table.
const PRIVATE_PROTOCOL_TABLES: &[&str] = &[
    "protocolSubscriptions",
    "protocolRunSegments",
    "protocolOperations",
    "protocolGrantSecrets",
    "protocolGrants",
    "protocolPromptAnswers",
    "protocolHistoryAnchors",
];
const PRIVATE_CONNECTION_COLUMNS: &[&str] = &["authMode", "authHeaderName"];

async fn validate_protocol_batch(
    tx: &mut Transaction<'_, Postgres>,
    auth: &AuthedDevice,
    batch: &[Change],
    minimum: u32,
) -> Result<()> {
    // Staged legacy traffic normally has no native protocol graph. One scoped existence read
    // avoids a parent join per legacy change; explicit modern shapes below are always checked.
    let inspect_parents = if minimum < 2 && !batch.is_empty() {
        sqlx::query_scalar::<_, bool>("SELECT EXISTS(SELECT 1 FROM connections WHERE org_id=$1 AND user_id=$2 AND kind='agentProtocol')")
            .bind(auth.org_id).bind(auth.user_id).fetch_one(&mut **tx).await?
    } else {
        false
    };
    for change in batch {
        if change.table == "connections"
            && change.op == ChangeOp::Update
            && change.column.as_deref().is_some_and(|column| {
                !table_spec("connections")
                    .expect("static table")
                    .columns
                    .contains(&column)
            })
        {
            return Err(Error::PrivateProtocolData);
        }
        if PRIVATE_PROTOCOL_TABLES.contains(&change.table.as_str())
            || (change.table == "connections"
                && (change
                    .column
                    .as_deref()
                    .is_some_and(|column| PRIVATE_CONNECTION_COLUMNS.contains(&column))
                    || (change.op == ChangeOp::Insert
                        && change
                            .value
                            .as_ref()
                            .and_then(Value::as_object)
                            .is_some_and(|value| {
                                PRIVATE_CONNECTION_COLUMNS
                                    .iter()
                                    .any(|key| value.contains_key(*key))
                            }))))
        {
            return Err(Error::PrivateProtocolData);
        }
        if minimum >= 2 {
            continue;
        }
        let modern = if change.table == "connections" {
            match change.op {
                ChangeOp::Insert => change.value.as_ref().is_some_and(|value| {
                    value.get("kind").and_then(Value::as_str) == Some("agentProtocol")
                        || CONNECTION_COLUMNS
                            .iter()
                            .any(|key| value.get(*key).is_some_and(|value| !value.is_null()))
                }),
                ChangeOp::Update => change.column.as_deref().is_some_and(|column| {
                    CONNECTION_COLUMNS.contains(&column)
                        || (column == "kind"
                            && change.value.as_ref().and_then(Value::as_str)
                                == Some("agentProtocol"))
                }),
                ChangeOp::Delete => false,
            }
        } else {
            false
        };
        if modern || (inspect_parents && affects_protocol_connection(tx, auth, change).await?) {
            return Err(Error::ProtocolNotActivated);
        }
    }
    Ok(())
}

/// Reads only owned mirrored parents. A child cannot smuggle a protocol-2 graph into staged v1.
async fn affects_protocol_connection(
    tx: &mut Transaction<'_, Postgres>,
    auth: &AuthedDevice,
    change: &Change,
) -> Result<bool> {
    let connection = match change.table.as_str() {
        "connections" => Some(change.row_id.as_str()),
        "threads" | "connectionUsage" => {
            let key = "connectionId";
            match change.op {
                ChangeOp::Insert => change
                    .value
                    .as_ref()
                    .and_then(|value| value.get(key))
                    .and_then(Value::as_str),
                ChangeOp::Update if change.column.as_deref() == Some(key) => {
                    change.value.as_ref().and_then(Value::as_str)
                }
                _ => None,
            }
        }
        _ => None,
    };
    if let Some(id) = connection {
        let modern: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM connections WHERE org_id=$1 AND user_id=$2 AND id=$3 AND kind='agentProtocol')")
            .bind(auth.org_id).bind(auth.user_id).bind(id).fetch_one(&mut **tx).await?;
        if modern {
            return Ok(true);
        }
    }
    let thread = match change.table.as_str() {
        "threads" => Some(change.row_id.as_str()),
        "turns" | "displayItems" | "backgroundTasks" | "runtimeRequests" | "drafts" => {
            match change.op {
                ChangeOp::Insert => change
                    .value
                    .as_ref()
                    .and_then(|value| value.get("threadId"))
                    .and_then(Value::as_str),
                ChangeOp::Update if change.column.as_deref() == Some("threadId") => {
                    change.value.as_ref().and_then(Value::as_str)
                }
                _ if change.table == "drafts" => Some(change.row_id.as_str()),
                _ => None,
            }
        }
        _ => None,
    };
    if let Some(thread) = thread {
        let modern: bool = sqlx::query_scalar("SELECT EXISTS(SELECT 1 FROM threads t JOIN connections c ON c.org_id=t.org_id AND c.user_id=t.user_id AND c.id=t.\"connectionId\" WHERE t.org_id=$1 AND t.user_id=$2 AND t.id=$3 AND c.kind='agentProtocol')")
            .bind(auth.org_id).bind(auth.user_id).bind(thread).fetch_one(&mut **tx).await?;
        // A legacy proposed parent does not authorize moving a row out of an existing modern graph.
        if modern {
            return Ok(true);
        }
    }
    // Updates/deletes can omit their parent from the delta. Inspect that actual owned row too.
    let row_table = match change.table.as_str() {
        "turns" => Some("turns"),
        "displayItems" => Some("displayItems"),
        "backgroundTasks" => Some("backgroundTasks"),
        "runtimeRequests" => Some("runtimeRequests"),
        "connectionUsage" => Some("connectionUsage"),
        _ => None,
    };
    if let Some(table) = row_table {
        let join = if table == "connectionUsage" {
            "JOIN connections c ON c.org_id=r.org_id AND c.user_id=r.user_id AND c.id=r.\"connectionId\"".to_string()
        } else {
            "JOIN threads t ON t.org_id=r.org_id AND t.user_id=r.user_id AND t.id=r.\"threadId\" JOIN connections c ON c.org_id=t.org_id AND c.user_id=t.user_id AND c.id=t.\"connectionId\"".to_string()
        };
        let key = if table == "connectionUsage" {
            "connectionId"
        } else {
            "id"
        };
        // All interpolated names come from these fixed branches, never from request text.
        let sql = format!("SELECT EXISTS(SELECT 1 FROM \"{table}\" r {join} WHERE r.org_id=$1 AND r.user_id=$2 AND r.\"{key}\"=$3 AND c.kind='agentProtocol')");
        return Ok(sqlx::query_scalar(&sql)
            .bind(auth.org_id)
            .bind(auth.user_id)
            .bind(&change.row_id)
            .fetch_one(&mut **tx)
            .await?);
    }
    Ok(false)
}

fn public_change(mut change: Change) -> Change {
    change.value = public_value(
        &change.table,
        change.op,
        change.column.as_deref(),
        change.value,
    );
    change
}

fn public_value(
    table: &str,
    op: ChangeOp,
    column: Option<&str>,
    mut value: Option<Value>,
) -> Option<Value> {
    if table == "connections" {
        if op == ChangeOp::Insert {
            if let Some(object) = value.as_mut().and_then(Value::as_object_mut) {
                if let Some(spec) = table_spec(table) {
                    object.retain(|key, _| spec.columns.contains(&key.as_str()));
                }
                for key in ["target", "authReference", "localServerId"] {
                    if object.contains_key(key) {
                        object.insert(key.into(), Value::Null);
                    }
                }
            }
        } else if column.is_some_and(|column| {
            is_scrubbed(table, column) || PRIVATE_CONNECTION_COLUMNS.contains(&column)
        }) {
            value = Some(Value::Null);
        }
    }
    value
}

/// The user's stored bytes and retention ceiling when they are at or over it, else `None`. Only a
/// Mac's push is held to the ceiling; the callers check the platform.
async fn reached_ceiling(
    tx: &mut Transaction<'_, Postgres>,
    auth: &AuthedDevice,
) -> Result<Option<(i64, u64)>> {
    let allowance =
        entitlements::effective_in(tx, auth.org_id, auth.user_id, STORAGE_RETAINED_BYTES).await?;
    let Allowance::Limit(ceiling) = allowance else {
        return Ok(None);
    };
    let stored = usage::stored_bytes_in(tx, auth.org_id, auth.user_id).await?;
    Ok((!allowance.admits(stored)).then_some((stored, ceiling)))
}

/// What a push from this device would be refused with now, as `(stored bytes, ceiling)`; `None`
/// for a device that is not a Mac. Advisory: it reads without the org's push lock, and the check
/// a push makes under that lock decides.
pub async fn at_ceiling(db: &Db, auth: &AuthedDevice) -> Result<Option<(i64, u64)>> {
    if auth.platform != Platform::Macos {
        return Ok(None);
    }
    let mut tx = db.read_tx(auth.org_id).await?;
    let reached = reached_ceiling(&mut tx, auth).await?;
    tx.commit().await?;
    Ok(reached)
}

/// Records and applies `batch` for `auth`'s device in one transaction and returns
/// `acceptedThrough`: the highest `device_seq` in the batch (for an empty batch, the highest the
/// device has had accepted so far, or 0), with the changes the hub refused. Changes the hub
/// already has, by `(device, device_seq)`, count as accepted and are not applied again, so a
/// retried batch is harmless.
///
/// A Mac whose account is at its retention ceiling is refused whole with
/// [`Error::StorageCeiling`]. A push that starts below the ceiling lands in full, even if it ends
/// above.
pub async fn push(db: &Db, auth: &AuthedDevice, batch: &[Change]) -> Result<PushOutcome> {
    push_for_protocol(db, auth, batch, ClientProtocol::LEGACY).await
}

/// Explicit wire admission; the legacy entrypoint is checked too, never a floor bypass.
pub async fn push_for_protocol(
    db: &Db,
    auth: &AuthedDevice,
    batch: &[Change],
    client: ClientProtocol,
) -> Result<PushOutcome> {
    let (mut tx, floor) = db.protocol_write_tx(auth.org_id, client).await?;
    // Whole-request refusal occurs before org/device/hub sequence allocation, even for header 2.
    validate_protocol_batch(&mut tx, auth, batch, floor.minimum()).await?;

    // Pushes to one org run one at a time. `hub_seq` is allocated before commit, so without
    // this a slow transaction could commit sequence 11 after a reader had already seen 12 and
    // moved its cursor past 11. Holding the lock until commit makes commit order the sequence
    // order. Reads never take it.
    lock_org(&mut tx, auth.org_id).await?;

    // Under the lock, so the bytes of every earlier push are counted, and before the first write,
    // so a refused push leaves nothing behind, not even a consumed `hub_seq`.
    if auth.platform == Platform::Macos {
        if let Some((stored_bytes, ceiling)) = reached_ceiling(&mut tx, auth).await? {
            return Err(Error::StorageCeiling {
                stored_bytes,
                ceiling,
            });
        }
    }

    let now = now_ms();
    let mut rejected = Vec::new();
    let (mut applied, mut skipped, mut lost, mut duplicates) = (0usize, 0usize, 0usize, 0usize);
    // Turns and runtime requests this push changed, and threads, for the notification and
    // withdrawal decisions below; and, with the display items, for the recent window.
    let mut touched: Vec<(Kind, String)> = Vec::new();
    let mut threads: Vec<String> = Vec::new();
    let mut items: Vec<String> = Vec::new();
    let mut archive_changed = false;
    for original in batch {
        // Payload-size/clock policy still sees the actual upload, before private-field projection.
        if let Some(code) = refusal(auth, original) {
            tracing::warn!(
                device = %auth.device_id,
                device_seq = original.device_seq,
                code,
                "refused a change"
            );
            rejected.push(Rejected {
                device_seq: original.device_seq,
                code,
            });
            continue;
        }
        let public = public_change(original.clone());
        let change = &public;
        let hlc = stamp(auth, change, now);
        let recorded: Option<i64> = sqlx::query_scalar(
            "INSERT INTO changes \
                 (org_id, device_id, device_seq, user_id, wall, \"table\", row_id, op, \"column\", \
                  value, hlc, value_bytes) \
             VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9, $10, $11, \
                     COALESCE(octet_length($10::jsonb::text), 0)) \
             ON CONFLICT (org_id, device_id, device_seq) DO NOTHING \
             RETURNING hub_seq",
        )
        .bind(auth.org_id)
        .bind(auth.device_id)
        .bind(change.device_seq)
        .bind(auth.user_id)
        .bind(change.wall)
        .bind(&change.table)
        .bind(&change.row_id)
        .bind(change.op.as_str())
        .bind(change.column.as_deref())
        .bind(change.value.as_ref())
        .bind(hlc.as_str())
        .fetch_optional(&mut *tx)
        .await?;
        if recorded.is_none() {
            duplicates += 1;
            continue;
        }

        // A savepoint per change: a value the column type refuses (a string for a boolean) rolls
        // back that one change instead of failing the batch, which the client would retry
        // forever.
        let mut savepoint = tx.begin().await?;
        match apply(&mut savepoint, auth, change, &hlc).await {
            Ok(Applied::Yes) => {
                savepoint.commit().await?;
                applied += 1;
                archive_changed |= change.table == "threads"
                    && change.op == ChangeOp::Update
                    && change.column.as_deref() == Some("archived");
                if let Some(kind) = push::kind_of_table(&change.table) {
                    let entry = (kind, change.row_id.clone());
                    if !touched.contains(&entry) {
                        touched.push(entry);
                    }
                } else if change.table == "threads" && !threads.contains(&change.row_id) {
                    threads.push(change.row_id.clone());
                } else if change.table == "displayItems" {
                    items.push(change.row_id.clone());
                }
            }
            Ok(Applied::Lost) => {
                savepoint.rollback().await?;
                lost += 1;
            }
            Ok(Applied::Skipped) => {
                savepoint.rollback().await?;
                skipped += 1;
            }
            Err(Error::Sqlx(error)) if is_data_error(&error) => {
                savepoint.rollback().await?;
                skipped += 1;
            }
            Err(error) => return Err(error),
        }
    }

    let accepted = match batch.iter().map(|c| c.device_seq).max() {
        Some(max) => max,
        None => {
            sqlx::query_scalar(
                "SELECT COALESCE(max(device_seq), 0) FROM changes WHERE device_id = $1",
            )
            .bind(auth.device_id)
            .fetch_one(&mut *tx)
            .await?
        }
    };
    let active = active_threads(&mut tx, auth.org_id, &touched, &threads, &items).await?;
    window::refresh_activity(&mut tx, auth.org_id, &active).await?;
    let now_seconds = i64::try_from(now / 1000).unwrap_or(i64::MAX);
    window::decide(&mut tx, auth.org_id, auth.user_id, now_seconds).await?;
    // Which applied rows notify whom, and which notifications they end, is decided here, in the
    // same transaction, so the ledger commits with the rows and a retried batch cannot notify or
    // withdraw twice.
    let (notifications, withdrawals) = push::decide(&mut tx, auth, &touched, &threads).await?;
    let refreshes = if archive_changed {
        push::archive_refreshes(&mut tx, auth, &notifications, &withdrawals).await?
    } else {
        Vec::new()
    };
    tx.commit().await?;

    if skipped > 0 {
        tracing::warn!(
            skipped,
            applied,
            duplicates,
            "push recorded changes that could not be applied to the mirror"
        );
    } else {
        tracing::debug!(applied, lost, duplicates, "push applied");
    }
    Ok(PushOutcome {
        accepted_through: accepted,
        rejected,
        notifications,
        refreshes,
        withdrawals,
    })
}

/// The threads whose last activity a push may have to record, without repeats: the `threads` rows
/// it changed, and the thread of every turn and runtime request in `touched` and of every display
/// item in `items`. Those are read from the rows, which a delete keeps, because an update or a
/// delete does not name its row's thread. An item is not activity, but the `window_item` trigger
/// makes its thread's row without one when there is none yet.
async fn active_threads(
    tx: &mut Transaction<'_, Postgres>,
    org_id: Uuid,
    touched: &[(Kind, String)],
    threads: &[String],
    items: &[String],
) -> Result<Vec<String>> {
    let ids = |of: Kind| -> Vec<&str> {
        touched
            .iter()
            .filter(|(kind, _)| *kind == of)
            .map(|(_, id)| id.as_str())
            .collect()
    };
    let (turns, requests) = (ids(Kind::Turn), ids(Kind::Request));
    let mut active = threads.to_vec();
    if turns.is_empty() && requests.is_empty() && items.is_empty() {
        return Ok(active);
    }
    let parents: Vec<String> = sqlx::query_scalar(
        "SELECT \"threadId\" FROM \"turns\" \
         WHERE org_id = $1 AND \"id\" = ANY($2) AND \"threadId\" IS NOT NULL \
         UNION \
         SELECT \"threadId\" FROM \"runtimeRequests\" \
         WHERE org_id = $1 AND \"id\" = ANY($3) AND \"threadId\" IS NOT NULL \
         UNION \
         SELECT \"threadId\" FROM \"displayItems\" \
         WHERE org_id = $1 AND \"id\" = ANY($4) AND \"threadId\" IS NOT NULL",
    )
    .bind(org_id)
    .bind(turns)
    .bind(requests)
    .bind(items)
    .fetch_all(&mut **tx)
    .await?;
    for parent in parents {
        if !active.contains(&parent) {
            active.push(parent);
        }
    }
    Ok(active)
}

/// Pulls up to `limit` (clamped to 1 to the page maximum) of `auth`'s user's changes with
/// `hub_seq > after`, oldest first. The page also stops before the row that would take the sum of
/// the `value` sizes past [`MAX_PAGE_BYTES`], but always holds the first row; `more` is true
/// when it stopped early for either reason. The feed is scoped to the user, not the device: a
/// second device of the same user sees the first one's changes, and another user of the org sees
/// none of them.
///
/// `next` is the cursor for the following request. A page cut short ends at its last change. A
/// page that reaches the end of the user's feed (`more` false) advances `next` to the highest
/// `hubSeq` the org has, other users' included: nothing of this user's lies between, because
/// pushes commit in `hubSeq` order, so a reader that is idle while the org is busy is not left
/// behind a horizon that other users' pruned changes moved.
///
/// Changes to `displayItems` of a thread whose transcript is withheld now (`thread_window`) are
/// left out, after the cut is made: such a page can hold fewer changes than it could, or none,
/// and `next` still passes them. `window` lists the user's threads whose state changed after
/// `after` and by `next`, so the state arrives in order with the changes around it, and `next`
/// at the end of the feed is no less than the org's newest change of state.
///
/// A cursor below the org's horizon (the feed was pruned past it) is [`Error::ResyncRequired`].
/// The horizon and the rows are read in one snapshot, so a prune cannot slip between them and
/// leave the reader silently missing the rows it deleted.
pub async fn pull(db: &Db, auth: &AuthedDevice, after: i64, limit: usize) -> Result<Page> {
    pull_for_protocol(db, auth, after, limit, ClientProtocol::LEGACY).await
}

pub async fn pull_for_protocol(
    db: &Db,
    auth: &AuthedDevice,
    after: i64,
    limit: usize,
    client: ClientProtocol,
) -> Result<Page> {
    pull_within_for_protocol(db, auth, after, limit, MAX_PAGE_BYTES, client).await
}

/// [`pull`] with the page's byte budget given, so tests can reach the cut with small values.
pub async fn pull_within(
    db: &Db,
    auth: &AuthedDevice,
    after: i64,
    limit: usize,
    max_bytes: usize,
) -> Result<Page> {
    pull_within_for_protocol(db, auth, after, limit, max_bytes, ClientProtocol::LEGACY).await
}

pub async fn pull_within_for_protocol(
    db: &Db,
    auth: &AuthedDevice,
    after: i64,
    limit: usize,
    max_bytes: usize,
    client: ClientProtocol,
) -> Result<Page> {
    let limit = limit.clamp(1, MAX_PULL_LIMIT);
    let (mut tx, _) = db.protocol_read_tx(auth.org_id, client).await?;
    if after < horizon(&mut tx, auth.org_id).await? {
        return Err(Error::ResyncRequired);
    }

    // Where the page ends is decided from the stored sizes alone; `value` is read, below, only
    // for the rows inside the cut.
    let cut = page_cut(&mut tx, auth, after, limit, max_bytes).await?;
    let rows: Vec<Row> = if cut.hub_seqs.is_empty() {
        Vec::new()
    } else {
        sqlx::query_as(
            "SELECT c.hub_seq, c.device_id, c.device_seq, c.wall, c.\"table\" AS table_name, \
                    c.row_id, c.op, c.\"column\" AS column_name, c.value, c.hlc \
             FROM changes c \
             LEFT JOIN \"displayItems\" d ON c.\"table\" = 'displayItems' \
                  AND d.org_id = c.org_id AND d.user_id = c.user_id AND d.\"id\" = c.row_id \
             LEFT JOIN thread_window w ON w.org_id = d.org_id AND w.user_id = d.user_id \
                  AND w.thread_id = d.\"threadId\" \
             WHERE c.org_id = $1 AND c.user_id = $2 AND c.hub_seq = ANY($3) \
                   AND w.served IS NOT FALSE \
             ORDER BY c.hub_seq",
        )
        .bind(auth.org_id)
        .bind(auth.user_id)
        .bind(&cut.hub_seqs)
        .fetch_all(&mut *tx)
        .await?
    };
    let changes = rows
        .into_iter()
        .map(Row::into_stored)
        .collect::<Result<Vec<_>>>()?;
    // From the cut, not from `changes`: what was left out is passed too.
    let next = match cut.hub_seqs.last() {
        Some(last) if cut.more => *last,
        _ => {
            let newest: i64 = sqlx::query_scalar(
                "SELECT GREATEST( \
                     COALESCE((SELECT max(hub_seq) FROM changes WHERE org_id = $1), 0), \
                     COALESCE((SELECT max(changed_seq) FROM thread_window WHERE org_id = $1), 0))",
            )
            .bind(auth.org_id)
            .fetch_one(&mut *tx)
            .await?;
            newest.max(after)
        }
    };
    let window = window::changed_between(&mut tx, auth.org_id, auth.user_id, after, next).await?;
    tx.commit().await?;
    Ok(Page {
        changes,
        next,
        more: cut.more,
        window,
    })
}

/// Which changes a page holds, found without reading any `value`.
struct PageCut {
    /// The `hub_seq`s inside the page, oldest first.
    hub_seqs: Vec<i64>,
    /// True when the user's feed has changes beyond the page.
    more: bool,
}

/// The cut of the user's feed after `after`: the first `limit` changes whose running sum of
/// stored `value_bytes` stays within `max_bytes`, and always the first. Reads at most `limit + 1`
/// index entries and no `value`, `hlc`, or row id: the extra entry says whether more follows.
async fn page_cut(
    tx: &mut Transaction<'_, Postgres>,
    auth: &AuthedDevice,
    after: i64,
    limit: usize,
    max_bytes: usize,
) -> Result<PageCut> {
    // The running sum is non-decreasing, so the rows within budget are a prefix.
    let entries: Vec<(i64, bool)> = sqlx::query_as(
        "SELECT hub_seq, (n <= $4 AND (n = 1 OR running <= $5)) AS inside \
         FROM ( \
             SELECT hub_seq, \
                    row_number() OVER feed AS n, \
                    sum(value_bytes) OVER feed AS running \
             FROM changes \
             WHERE org_id = $1 AND user_id = $2 AND hub_seq > $3 \
             WINDOW feed AS (ORDER BY hub_seq) \
             ORDER BY hub_seq \
             LIMIT $4 + 1 \
         ) page \
         ORDER BY hub_seq",
    )
    .bind(auth.org_id)
    .bind(auth.user_id)
    .bind(after)
    .bind(limit as i64)
    .bind(i64::try_from(max_bytes).unwrap_or(i64::MAX))
    .fetch_all(&mut **tx)
    .await?;
    Ok(PageCut {
        more: entries.iter().any(|(_, inside)| !inside),
        hub_seqs: entries
            .into_iter()
            .filter(|(_, inside)| *inside)
            .map(|(hub_seq, _)| hub_seq)
            .collect(),
    })
}

#[derive(FromRow)]
struct Row {
    hub_seq: i64,
    device_id: Uuid,
    device_seq: i64,
    wall: i64,
    table_name: String,
    row_id: String,
    op: String,
    column_name: Option<String>,
    value: Option<Value>,
    hlc: String,
}

impl Row {
    fn into_stored(self) -> Result<StoredChange> {
        if PRIVATE_PROTOCOL_TABLES.contains(&self.table_name.as_str()) {
            return Err(Error::PrivateProtocolData);
        }
        let op = ChangeOp::parse(&self.op)
            .ok_or_else(|| sqlx::Error::Decode("unknown change op in the feed".into()))?;
        let value = public_value(
            &self.table_name,
            op,
            self.column_name.as_deref(),
            self.value,
        );
        Ok(StoredChange {
            hub_seq: self.hub_seq,
            device_id: self.device_id,
            device_seq: self.device_seq,
            wall: self.wall,
            table: self.table_name,
            row_id: self.row_id,
            op,
            column: self.column_name,
            value,
            hlc: self.hlc,
        })
    }
}

/// SQLSTATE class 22: the value does not fit the column (wrong type, out of range).
pub(crate) fn is_data_error(error: &sqlx::Error) -> bool {
    error
        .as_database_error()
        .and_then(|e| e.code())
        .is_some_and(|code| code.starts_with("22"))
}

/// Applies one change to its mirrored table. Table and column names reach SQL only from the
/// static [`TableSpec`], never from the change itself.
async fn apply(
    conn: &mut PgConnection,
    auth: &AuthedDevice,
    change: &Change,
    hlc: &Hlc,
) -> Result<Applied> {
    let Some(spec) = table_spec(&change.table) else {
        return Ok(Applied::Skipped);
    };
    match change.op {
        ChangeOp::Insert => insert(conn, auth, spec, change, hlc).await,
        ChangeOp::Update => update(conn, auth, spec, change, hlc).await,
        ChangeOp::Delete => delete(conn, auth, spec, change).await,
    }
}

/// Records `hlc` as the clock of `table.column` of the row if it is greater than the stored one
/// (or there is none, or `force`), and says whether it was. A losing clock changes nothing. The
/// write is inside the change's savepoint, so a change that then fails to apply gives the clock
/// back.
async fn claim_clock(
    conn: &mut PgConnection,
    auth: &AuthedDevice,
    table: &str,
    row_id: &str,
    column: &str,
    hlc: &Hlc,
    force: bool,
) -> Result<bool> {
    let won: Option<i32> = sqlx::query_scalar(
        "INSERT INTO column_clocks (org_id, \"table\", row_id, \"column\", hlc) \
         VALUES ($1, $2, $3, $4, $5) \
         ON CONFLICT (org_id, \"table\", row_id, \"column\") DO UPDATE SET hlc = EXCLUDED.hlc \
         WHERE $6 OR column_clocks.hlc COLLATE \"C\" < EXCLUDED.hlc COLLATE \"C\" \
         RETURNING 1",
    )
    .bind(auth.org_id)
    .bind(table)
    .bind(row_id)
    .bind(column)
    .bind(hlc.as_str())
    .bind(force)
    .fetch_optional(conn)
    .await?;
    Ok(won.is_some())
}

async fn insert(
    conn: &mut PgConnection,
    auth: &AuthedDevice,
    spec: &TableSpec,
    change: &Change,
    hlc: &Hlc,
) -> Result<Applied> {
    let Some(Value::Object(row)) = change.value.as_ref() else {
        return Ok(Applied::Skipped);
    };
    if !parent_exists(conn, auth, spec, row.get(parent_column(spec))).await? {
        return Ok(Applied::Skipped);
    }
    let row_id = stored_row_id(spec.name, &change.row_id, auth.user_id);
    let table = quote(spec.name);
    let key = quote(spec.key);
    // An insert of a key the user deleted revives the row. It starts over as a new row did when
    // the hub still removed deleted rows: its clocks are the ones this insert claims, even where
    // the kept clock of the deleted row is newer.
    let reviving = sqlx::query_scalar::<_, bool>(&format!(
        "SELECT deleted_at IS NOT NULL FROM {table} \
         WHERE org_id = $1 AND user_id = $2 AND {key} = $3"
    ))
    .bind(auth.org_id)
    .bind(auth.user_id)
    .bind(row_id.as_ref())
    .fetch_optional(&mut *conn)
    .await?
    .unwrap_or(false);
    // The columns the row carries, minus the key (that is the change's rowId) and anything that
    // is not a Mac column: ownership columns can only come from the token. The scrubbed columns
    // are always written, as NULL. A clocked column is written only if this insert's clock beats
    // the clock of the change that last set it; it counts as set at that clock either way. A null
    // for a column that is never cleared is not carried, so it cannot clear a set one.
    let mut provided: Vec<&str> = Vec::new();
    for column in spec.columns.iter().copied() {
        if column == spec.key {
            continue;
        }
        let carried = is_scrubbed(spec.name, column)
            || row
                .get(column)
                .is_some_and(|value| !(value.is_null() && is_never_cleared(spec.name, column)));
        if carried
            && (!is_clocked(spec.name, column)
                || claim_clock(conn, auth, spec.name, &row_id, column, hlc, reviving).await?)
        {
            provided.push(column);
        }
    }

    // The inserting device is both the last writer and, because this is an insert, the owner.
    let mut columns = format!("org_id, user_id, device_id, owner_device_id, {key}");
    let mut selected = String::from("$1::uuid, $2::uuid, $3::uuid, $3::uuid, $4::text");
    let mut assignments = String::from(
        "device_id = EXCLUDED.device_id, owner_device_id = EXCLUDED.owner_device_id, \
         deleted_at = NULL",
    );
    for column in &provided {
        let quoted = quote(column);
        columns.push_str(&format!(", {quoted}"));
        if is_scrubbed(spec.name, column) {
            selected.push_str(", NULL");
        } else {
            selected.push_str(&format!(", r.{quoted}"));
        }
        assignments.push_str(&format!(", {quoted} = EXCLUDED.{quoted}"));
    }
    let sql = format!(
        "INSERT INTO {table} ({columns}) \
         SELECT {selected} FROM jsonb_populate_record(NULL::{table}, $5::jsonb) AS r \
         ON CONFLICT (org_id, {key}) DO UPDATE SET {assignments} \
         WHERE {table}.user_id = EXCLUDED.user_id"
    );
    let written = sqlx::query(&sql)
        .bind(auth.org_id)
        .bind(auth.user_id)
        .bind(auth.device_id)
        .bind(row_id.as_ref())
        .bind(change.value.as_ref())
        .execute(&mut *conn)
        .await?
        .rows_affected();
    // Nothing written means the row id belongs to another user; the clocks claimed above go back
    // with the savepoint.
    Ok(if written == 0 {
        Applied::Skipped
    } else {
        Applied::Yes
    })
}

async fn update(
    conn: &mut PgConnection,
    auth: &AuthedDevice,
    spec: &TableSpec,
    change: &Change,
    hlc: &Hlc,
) -> Result<Applied> {
    let Some(column) = change.column.as_deref() else {
        return Ok(Applied::Skipped);
    };
    if column == spec.key || !spec.columns.contains(&column) {
        return Ok(Applied::Skipped);
    }
    if column == parent_column(spec)
        && !parent_exists(conn, auth, spec, change.value.as_ref()).await?
    {
        return Ok(Applied::Skipped);
    }
    let row_id = stored_row_id(spec.name, &change.row_id, auth.user_id);
    if is_clocked(spec.name, column)
        && !claim_clock(conn, auth, spec.name, &row_id, column, hlc, false).await?
    {
        return Ok(Applied::Lost);
    }

    // `jsonb_populate_record` converts the JSON value to the column's own type, the same way an
    // insert does; an absent or null value sets the column to NULL, and so does any value for a
    // scrubbed column.
    let value = if is_scrubbed(spec.name, column) {
        None
    } else {
        change.value.as_ref()
    };
    let table = quote(spec.name);
    let column_sql = quote(column);
    let sql = format!(
        "UPDATE {table} SET {column_sql} = r.{column_sql} \
         FROM jsonb_populate_record(NULL::{table}, jsonb_build_object($1::text, $2::jsonb)) AS r \
         WHERE {table}.org_id = $3 AND {table}.user_id = $4 AND {table}.{key} = $5 \
               AND {table}.deleted_at IS NULL",
        key = quote(spec.key),
    );
    let updated = sqlx::query(&sql)
        .bind(column)
        .bind(value)
        .bind(auth.org_id)
        .bind(auth.user_id)
        .bind(row_id.as_ref())
        .execute(conn)
        .await?
        .rows_affected();
    Ok(if updated == 0 {
        Applied::Skipped
    } else {
        Applied::Yes
    })
}

/// Marks the row deleted; it is never removed (D-089). The row keeps its columns and its column
/// clocks, and the deleting device becomes its last writer. A row already deleted, or absent, or
/// another user's, is skipped.
async fn delete(
    conn: &mut PgConnection,
    auth: &AuthedDevice,
    spec: &TableSpec,
    change: &Change,
) -> Result<Applied> {
    let row_id = stored_row_id(spec.name, &change.row_id, auth.user_id);
    let sql = format!(
        "UPDATE {table} SET deleted_at = now(), device_id = $4 \
         WHERE org_id = $1 AND user_id = $2 AND {key} = $3 AND deleted_at IS NULL",
        table = quote(spec.name),
        key = quote(spec.key),
    );
    let deleted = sqlx::query(&sql)
        .bind(auth.org_id)
        .bind(auth.user_id)
        .bind(row_id.as_ref())
        .bind(auth.device_id)
        .execute(conn)
        .await?
        .rows_affected();
    Ok(if deleted == 0 {
        Applied::Skipped
    } else {
        Applied::Yes
    })
}

/// The column of `spec` that names its parent; `""` (matching no column) when it has none.
fn parent_column(spec: &TableSpec) -> &'static str {
    spec.parent.map_or("", |(column, _)| column)
}

/// True when `spec` has no parent, or `reference` is a string naming a row of the parent table
/// that belongs to this org and this user and is not deleted.
async fn parent_exists(
    conn: &mut PgConnection,
    auth: &AuthedDevice,
    spec: &TableSpec,
    reference: Option<&Value>,
) -> Result<bool> {
    let Some((_, parent_table)) = spec.parent else {
        return Ok(true);
    };
    let Some(Value::String(reference)) = reference else {
        return Ok(false);
    };
    let parent = table_spec(parent_table).expect("a parent is a synced table");
    let sql = format!(
        "SELECT EXISTS (SELECT 1 FROM {table} \
         WHERE org_id = $1 AND user_id = $2 AND {key} = $3 AND deleted_at IS NULL)",
        table = quote(parent.name),
        key = quote(parent.key),
    );
    let exists = sqlx::query_scalar(&sql)
        .bind(auth.org_id)
        .bind(auth.user_id)
        .bind(reference)
        .fetch_one(conn)
        .await?;
    Ok(exists)
}

/// A quoted SQL identifier. The inputs are static names from [`TableSpec`], so this is for the
/// camelCase columns, not for defence; it still doubles quotes.
fn quote(identifier: &str) -> String {
    format!("\"{}\"", identifier.replace('"', "\"\""))
}
