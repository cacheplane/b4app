//! What decides whether a thread's transcript is served to devices (`thread_window`): one row per
//! thread with its last activity and the bytes of its transcript. The `window_item` trigger of
//! `0028_thread_window.sql` keeps the bytes in the transaction that writes an item; the push path
//! keeps the activity through [`refresh_activity`]. From these [`decide`] picks the served
//! threads, in each push and, through [`recompute`], in the daily maintenance pass. Pulls and
//! snapshots leave out the transcripts of the others and report the states to the device, which
//! reads the transcript of a thread that is served again through [`transcript`].

use std::time::Duration;

use b4hub_core::change::{TranscriptPage, WindowEntry, MAX_PULL_LIMIT};
use b4hub_core::entitlements::{Allowance, HISTORY_SERVED_BYTES, HISTORY_SERVED_DAYS};
use b4hub_core::protocol::ClientProtocol;
use b4hub_core::window::{cutoff, served, Candidate};
use serde_json::Value;
use sqlx::postgres::PgConnection;
use sqlx::types::Uuid;
use sqlx::{FromRow, Postgres, Transaction};

use crate::changes::lock_org;
use crate::devices::AuthedDevice;
use crate::entitlements::effective_in;
use crate::snapshot::{synthetic_insert, HUB_COLUMNS};
use crate::{Db, Error, Result};

/// One thread's row in the window.
#[derive(Debug, Clone, PartialEq, Eq, FromRow)]
pub struct ThreadNumbers {
    pub thread_id: String,
    /// A timestamp as the Mac wrote it, compared bytewise; empty when the thread has none.
    pub last_activity: String,
    /// Below zero only when it drifted.
    pub transcript_bytes: i64,
    pub served: bool,
}

/// A thread that began or stopped being served.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Transition {
    pub thread_id: String,
    pub served: bool,
}

/// A thread whose recorded transcript size [`recompute`] found wrong, and corrected.
#[derive(Debug, Clone, PartialEq, Eq, FromRow)]
pub struct WindowDrift {
    pub user_id: Uuid,
    pub thread_id: String,
    pub recorded_bytes: i64,
    pub actual_bytes: i64,
}

/// Recomputes the last activity of the threads `thread_ids` from the rows, inside the caller's
/// tenant transaction. An id with no `threads` row is skipped.
///
/// Last activity is the newest of the thread's `createdAt`, its latest turn's `updatedAt` (the
/// turn with the greatest `createdAt`, ties by the greatest `id`) and its requests' greatest
/// `updatedAt`, all compared bytewise, as the mirror's own query has it (`MirrorStore.swift`).
/// Deleted turns and requests are not in the mirror, so they do not count. It is never the
/// thread's own `updatedAt`, which moves on renames and pins.
pub(crate) async fn refresh_activity(
    conn: &mut PgConnection,
    org_id: Uuid,
    thread_ids: &[String],
) -> Result<()> {
    if thread_ids.is_empty() {
        return Ok(());
    }
    sqlx::query(
        "INSERT INTO thread_window (org_id, user_id, thread_id, last_activity) \
         SELECT t.org_id, t.user_id, t.\"id\", \
                COALESCE(GREATEST( \
                    t.\"createdAt\" COLLATE \"C\", \
                    (SELECT u.\"updatedAt\" FROM \"turns\" u \
                     WHERE u.org_id = t.org_id AND u.user_id = t.user_id \
                           AND u.\"threadId\" = t.\"id\" AND u.deleted_at IS NULL \
                     ORDER BY u.\"createdAt\" COLLATE \"C\" DESC NULLS LAST, \
                              u.\"id\" COLLATE \"C\" DESC \
                     LIMIT 1), \
                    (SELECT max(r.\"updatedAt\" COLLATE \"C\") FROM \"runtimeRequests\" r \
                     WHERE r.org_id = t.org_id AND r.user_id = t.user_id \
                           AND r.\"threadId\" = t.\"id\" AND r.deleted_at IS NULL)), '') \
         FROM \"threads\" t WHERE t.org_id = $1 AND t.\"id\" = ANY($2) \
         ON CONFLICT (org_id, thread_id) DO UPDATE SET last_activity = EXCLUDED.last_activity \
         WHERE thread_window.last_activity <> EXCLUDED.last_activity",
    )
    .bind(org_id)
    .bind(thread_ids)
    .execute(conn)
    .await?;
    Ok(())
}

/// The numbers of every thread of the user, by thread id.
pub async fn numbers(db: &Db, org_id: Uuid, user_id: Uuid) -> Result<Vec<ThreadNumbers>> {
    let mut tx = db.tenant_tx(org_id).await?;
    let numbers = sqlx::query_as(
        "SELECT thread_id, last_activity, transcript_bytes, served FROM thread_window \
         WHERE org_id = $1 AND user_id = $2 ORDER BY thread_id COLLATE \"C\"",
    )
    .bind(org_id)
    .bind(user_id)
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(numbers)
}

/// The user's threads stamped by [`decide`] after `after` and by `through`, with their state now, by
/// thread id: what a pull reports. Inside the caller's tenant transaction.
pub(crate) async fn changed_between(
    conn: &mut PgConnection,
    org_id: Uuid,
    user_id: Uuid,
    after: i64,
    through: i64,
) -> Result<Vec<WindowEntry>> {
    let rows = sqlx::query_as(
        "SELECT thread_id, served, transcript_bytes > 0 FROM thread_window \
         WHERE org_id = $1 AND user_id = $2 AND changed_seq > $3 AND changed_seq <= $4 \
         ORDER BY thread_id COLLATE \"C\"",
    )
    .bind(org_id)
    .bind(user_id)
    .bind(after)
    .bind(through)
    .fetch_all(conn)
    .await?;
    Ok(entries(rows))
}

/// The user's threads whose transcript is withheld, by thread id: what a snapshot lists. Inside
/// the caller's tenant transaction.
pub(crate) async fn withheld_entries(
    conn: &mut PgConnection,
    org_id: Uuid,
    user_id: Uuid,
) -> Result<Vec<WindowEntry>> {
    let rows = sqlx::query_as(
        "SELECT thread_id, served, transcript_bytes > 0 FROM thread_window \
         WHERE org_id = $1 AND user_id = $2 AND NOT served ORDER BY thread_id COLLATE \"C\"",
    )
    .bind(org_id)
    .bind(user_id)
    .fetch_all(conn)
    .await?;
    Ok(entries(rows))
}

/// Rows of `(thread_id, served, has_transcript)` as they are sent.
fn entries(rows: Vec<(String, bool, bool)>) -> Vec<WindowEntry> {
    rows.into_iter()
        .map(|(thread_id, served, has_transcript)| WindowEntry {
            thread_id,
            served,
            has_transcript,
        })
        .collect()
}

/// A page of the transcript of `auth`'s user's thread `thread_id`: its items that are not deleted,
/// by `sequence` and then `id` (bytewise), from the one after the position `after`, or from the
/// start. An item with no `sequence` counts as at 0. The page holds up to `limit` items (clamped to
/// 1 to the page maximum) and stops before the one that would take the sum of the values' sizes
/// past `max_bytes`, but always holds the first, as a pull's does.
///
/// A thread the user does not have, or that is deleted, is [`Error::ThreadNotFound`]; one whose
/// transcript is withheld now is [`Error::TranscriptWithheld`], whatever pages came before.
pub async fn transcript(
    db: &Db,
    auth: &AuthedDevice,
    thread_id: &str,
    after: Option<(i64, String)>,
    limit: usize,
    max_bytes: usize,
    client: ClientProtocol,
) -> Result<TranscriptPage> {
    let limit = limit.clamp(1, MAX_PULL_LIMIT);
    let (mut tx, _) = db.protocol_read_tx(auth.org_id, client).await?;
    let served: Option<bool> = sqlx::query_scalar(
        "SELECT w.served IS NOT FALSE FROM \"threads\" t \
         LEFT JOIN thread_window w ON w.org_id = t.org_id AND w.user_id = t.user_id \
              AND w.thread_id = t.\"id\" \
         WHERE t.org_id = $1 AND t.user_id = $2 AND t.\"id\" = $3 \
               AND t.deleted_at IS NULL AND t.\"userDeletedAt\" IS NULL",
    )
    .bind(auth.org_id)
    .bind(auth.user_id)
    .bind(thread_id)
    .fetch_optional(&mut *tx)
    .await?;
    match served {
        None => return Err(Error::ThreadNotFound),
        Some(false) => return Err(Error::TranscriptWithheld),
        Some(true) => {}
    }

    let (after_sequence, after_id) = after.unzip();
    // One item more than the page can hold says whether another page follows. Only the values of
    // the items inside the page are returned.
    let rows: Vec<TranscriptRow> = sqlx::query_as(&format!(
        "SELECT id, owner, inside, CASE WHEN inside THEN value END AS value, \
                (SELECT max(c.hlc COLLATE \"C\") FROM column_clocks c \
                 WHERE c.org_id = $1 AND c.\"table\" = 'displayItems' AND c.row_id = page.id) \
                    AS clock \
         FROM ( \
             SELECT id, owner, value, n, \
                    n <= $6 AND (n = 1 OR sum(octet_length(value::text)) OVER (ORDER BY n) <= $7) \
                        AS inside \
             FROM ( \
                 SELECT i.\"id\" AS id, i.owner_device_id AS owner, \
                        to_jsonb(i) - '{HUB_COLUMNS}'::text[] AS value, \
                        row_number() OVER (ORDER BY COALESCE(i.\"sequence\", 0), \
                                                    i.\"id\" COLLATE \"C\") AS n \
                 FROM ( \
                     SELECT d.* FROM \"displayItems\" d \
                     WHERE d.org_id = $1 AND d.user_id = $2 AND d.\"threadId\" = $3 \
                           AND d.deleted_at IS NULL \
                           AND ($4::bigint IS NULL \
                                OR (COALESCE(d.\"sequence\", 0)::bigint, d.\"id\" COLLATE \"C\") \
                                   > ($4, $5::text)) \
                     ORDER BY COALESCE(d.\"sequence\", 0), d.\"id\" COLLATE \"C\" \
                     LIMIT $6 + 1 \
                 ) i \
             ) numbered \
         ) page \
         ORDER BY n"
    ))
    .bind(auth.org_id)
    .bind(auth.user_id)
    .bind(thread_id)
    .bind(after_sequence)
    .bind(after_id)
    .bind(limit as i64)
    .bind(i64::try_from(max_bytes).unwrap_or(i64::MAX))
    .fetch_all(&mut *tx)
    .await?;
    tx.commit().await?;
    Ok(TranscriptPage {
        more: rows.iter().any(|row| !row.inside),
        changes: rows
            .into_iter()
            .filter_map(|row| {
                let value = row.value?;
                Some(synthetic_insert(
                    "displayItems",
                    row.id,
                    row.owner,
                    value,
                    row.clock,
                ))
            })
            .collect(),
    })
}

/// An item read for a page of a transcript. `value` is null for one outside the page.
#[derive(FromRow)]
struct TranscriptRow {
    id: String,
    owner: Uuid,
    inside: bool,
    value: Option<Value>,
    clock: Option<String>,
}

/// What the rule reads of one thread, and its recorded state.
#[derive(FromRow)]
struct Decidable {
    thread_id: String,
    pinned: bool,
    deleted: bool,
    last_activity: String,
    transcript_bytes: i64,
    served: bool,
}

impl Decidable {
    fn candidate<'a>(&'a self, cutoff: Option<&'a str>) -> Candidate<'a> {
        Candidate {
            thread_id: &self.thread_id,
            pinned: self.pinned,
            deleted: self.deleted,
            // Empty is unknown, not old: it counts as just inside the days.
            last_activity: match self.last_activity.as_str() {
                "" => cutoff.unwrap_or_default(),
                known => known,
            },
            transcript_bytes: self.transcript_bytes,
        }
    }
}

/// The user's threads that have a row, by thread id.
async fn decidable(conn: &mut PgConnection, org_id: Uuid, user_id: Uuid) -> Result<Vec<Decidable>> {
    Ok(sqlx::query_as(
        "SELECT w.thread_id, COALESCE(t.\"pinned\", false) AS pinned, \
                (t.deleted_at IS NOT NULL OR t.\"userDeletedAt\" IS NOT NULL) AS deleted, \
                w.last_activity, w.transcript_bytes, w.served \
         FROM thread_window w \
         JOIN \"threads\" t ON t.org_id = w.org_id AND t.\"id\" = w.thread_id \
         WHERE w.org_id = $1 AND w.user_id = $2 ORDER BY w.thread_id COLLATE \"C\"",
    )
    .bind(org_id)
    .bind(user_id)
    .fetch_all(conn)
    .await?)
}

/// The instant before which a thread is outside `days`.
fn cutoff_of(days: Allowance, now_unix_seconds: i64) -> Option<String> {
    match days {
        Allowance::Unlimited => None,
        Allowance::Limit(days) => Some(cutoff(now_unix_seconds, days)),
    }
}

/// What the rule says of a thread: served, or the first reason that it is not.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Verdict {
    Served,
    Deleted,
    OutsideDays,
    DoesNotFit,
}

/// A thread's recorded state beside what the rule says of it now.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Explained {
    pub thread_id: String,
    /// Below zero only when it drifted.
    pub transcript_bytes: i64,
    /// The recorded state, which pulls and snapshots follow.
    pub served: bool,
    /// What [`decide`] would record now.
    pub verdict: Verdict,
    /// Whether the thread is deleted. With neither allowance limited such a thread is recorded as
    /// served and the rule agrees, though no device shows it.
    pub deleted: bool,
}

/// Runs the rule of [`decide`] on the user's threads under the allowances given, and changes
/// nothing. By thread id.
pub async fn explain(
    db: &Db,
    org_id: Uuid,
    user_id: Uuid,
    days: Allowance,
    bytes: Allowance,
    now_unix_seconds: i64,
) -> Result<Vec<Explained>> {
    let mut tx = db.read_tx(org_id).await?;
    let threads = decidable(&mut tx, org_id, user_id).await?;
    tx.commit().await?;
    let cutoff = cutoff_of(days, now_unix_seconds);
    let candidates: Vec<_> = threads
        .iter()
        .map(|thread| thread.candidate(cutoff.as_deref()))
        .collect();
    let everything = (days, bytes) == (Allowance::Unlimited, Allowance::Unlimited);
    let serve = served(&candidates, cutoff.as_deref(), bytes);
    let verdict = |thread: &Candidate| {
        if everything || serve.contains(thread.thread_id) {
            Verdict::Served
        } else if thread.deleted {
            Verdict::Deleted
        } else if !thread.pinned && cutoff.as_deref().is_some_and(|c| thread.last_activity < c) {
            Verdict::OutsideDays
        } else {
            Verdict::DoesNotFit
        }
    };
    Ok(threads
        .iter()
        .zip(&candidates)
        .map(|(thread, candidate)| Explained {
            thread_id: thread.thread_id.clone(),
            transcript_bytes: thread.transcript_bytes,
            served: thread.served,
            verdict: verdict(candidate),
            deleted: candidate.deleted,
        })
        .collect())
}

/// Decides which of the user's threads are served under their allowances now, records it, and
/// returns the threads whose state changed, by id. Each change is stamped with the next number of
/// the feed's own sequence, so the caller must hold the org's push lock.
///
/// A thread that stays withheld is stamped too, though not returned, when it has gained its first
/// item or lost its last one since its stamp: devices were told whether it has a transcript, and
/// see nothing else of its items.
///
/// With neither allowance limited every thread is served, deleted ones too, as on a hub without
/// the window. A thread with no row is not decided.
pub async fn decide(
    tx: &mut Transaction<'_, Postgres>,
    org_id: Uuid,
    user_id: Uuid,
    now_unix_seconds: i64,
) -> Result<Vec<Transition>> {
    let days = effective_in(tx, org_id, user_id, HISTORY_SERVED_DAYS).await?;
    let bytes = effective_in(tx, org_id, user_id, HISTORY_SERVED_BYTES).await?;
    let transitions = if (days, bytes) == (Allowance::Unlimited, Allowance::Unlimited) {
        withheld(tx, org_id, user_id).await?
    } else {
        let cutoff = cutoff_of(days, now_unix_seconds);
        changed(tx, org_id, user_id, cutoff.as_deref(), bytes).await?
    };
    if !transitions.is_empty() {
        let (ids, states): (Vec<&str>, Vec<bool>) = transitions
            .iter()
            .map(|transition| (transition.thread_id.as_str(), transition.served))
            .unzip();
        sqlx::query(
            "UPDATE thread_window w SET served = v.served, \
                    stated_transcript = w.transcript_bytes > 0, \
                    changed_seq = nextval(pg_get_serial_sequence('changes', 'hub_seq')) \
             FROM unnest($2::text[], $3::boolean[]) AS v (thread_id, served) \
             WHERE w.org_id = $1 AND w.thread_id = v.thread_id",
        )
        .bind(org_id)
        .bind(ids)
        .bind(states)
        .execute(&mut **tx)
        .await?;
    }
    sqlx::query(
        "UPDATE thread_window SET stated_transcript = NOT stated_transcript, \
                changed_seq = nextval(pg_get_serial_sequence('changes', 'hub_seq')) \
         WHERE org_id = $1 AND user_id = $2 AND NOT served \
               AND stated_transcript <> (transcript_bytes > 0)",
    )
    .bind(org_id)
    .bind(user_id)
    .execute(&mut **tx)
    .await?;
    Ok(transitions)
}

/// The transitions that serve every thread of the user again.
async fn withheld(
    tx: &mut Transaction<'_, Postgres>,
    org_id: Uuid,
    user_id: Uuid,
) -> Result<Vec<Transition>> {
    let ids: Vec<String> = sqlx::query_scalar(
        "SELECT thread_id FROM thread_window \
         WHERE org_id = $1 AND user_id = $2 AND NOT served ORDER BY thread_id COLLATE \"C\"",
    )
    .bind(org_id)
    .bind(user_id)
    .fetch_all(&mut **tx)
    .await?;
    Ok(ids
        .into_iter()
        .map(|thread_id| Transition {
            thread_id,
            served: true,
        })
        .collect())
}

/// The user's threads whose recorded state differs from the rule's.
async fn changed(
    tx: &mut Transaction<'_, Postgres>,
    org_id: Uuid,
    user_id: Uuid,
    cutoff: Option<&str>,
    bytes: Allowance,
) -> Result<Vec<Transition>> {
    let threads = decidable(tx, org_id, user_id).await?;
    let candidates: Vec<_> = threads
        .iter()
        .map(|thread| thread.candidate(cutoff))
        .collect();
    let serve = served(&candidates, cutoff, bytes);
    Ok(threads
        .iter()
        .map(|thread| (thread, serve.contains(thread.thread_id.as_str())))
        .filter(|(thread, serve)| thread.served != *serve)
        .map(|(thread, served)| Transition {
            thread_id: thread.thread_id.clone(),
            served,
        })
        .collect())
}

/// What [`recompute`] corrected and changed.
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct Recomputed {
    /// The threads whose recorded bytes were wrong, by user and id.
    pub drift: Vec<WindowDrift>,
    /// The threads that began or stopped being served, with their user, by user and id.
    pub transitions: Vec<(Uuid, Transition)>,
}

/// Recomputes the row of every thread of the org from the synced rows, creating those that are
/// missing, then decides for each user, which is how a thread leaves the window as time passes, and
/// how devices hear of a withheld thread whose corrected size says it has a transcript after all.
///
/// Takes the org's push lock for its one transaction, as [`crate::usage::recount`] does. The same
/// transaction marks the org measured ([`crate::orgs::is_measured`]), so one that fails does not.
pub async fn recompute(db: &Db, org_id: Uuid, now_unix_seconds: i64) -> Result<Recomputed> {
    Ok(recompute_unless(db, org_id, now_unix_seconds, None)
        .await?
        .unwrap_or_else(|| Recomputed {
            drift: Vec::new(),
            transitions: Vec::new(),
        }))
}

/// [`recompute`], unless the org was recomputed within `fresh_for`
/// (`orgs.window_recomputed_at`): then `None`, and nothing is read or decided. The age is read
/// after the push lock is taken, as [`crate::usage::recount_if_stale`] does. An org that has never
/// been measured is always recomputed.
pub async fn recompute_if_stale(
    db: &Db,
    org_id: Uuid,
    now_unix_seconds: i64,
    fresh_for: Duration,
) -> Result<Option<Recomputed>> {
    recompute_unless(db, org_id, now_unix_seconds, Some(fresh_for)).await
}

async fn recompute_unless(
    db: &Db,
    org_id: Uuid,
    now_unix_seconds: i64,
    fresh_for: Option<Duration>,
) -> Result<Option<Recomputed>> {
    let mut tx = db.tenant_tx(org_id).await?;
    lock_org(&mut tx, org_id).await?;
    if let Some(fresh_for) = fresh_for {
        let fresh: bool = sqlx::query_scalar(
            "SELECT COALESCE(window_recomputed_at > now() - make_interval(secs => $2), false) \
             FROM orgs WHERE id = $1",
        )
        .bind(org_id)
        .bind(fresh_for.as_secs_f64())
        .fetch_optional(&mut *tx)
        .await?
        .unwrap_or(false);
        if fresh {
            return Ok(None);
        }
    }
    let threads: Vec<String> =
        sqlx::query_scalar("SELECT \"id\" FROM \"threads\" WHERE org_id = $1")
            .bind(org_id)
            .fetch_all(&mut *tx)
            .await?;
    refresh_activity(&mut tx, org_id, &threads).await?;
    // The same sum the trigger keeps: `b4hub_row_bytes` of the items that are not deleted.
    let drift = sqlx::query_as(
        "WITH counted AS ( \
             SELECT w.user_id, w.thread_id, w.transcript_bytes AS recorded_bytes, \
                    COALESCE(i.bytes, 0) AS actual_bytes \
             FROM thread_window w \
             LEFT JOIN (SELECT \"threadId\", sum(b4hub_row_bytes(to_jsonb(d)))::bigint AS bytes \
                        FROM \"displayItems\" d WHERE org_id = $1 AND deleted_at IS NULL \
                        GROUP BY \"threadId\") i ON i.\"threadId\" = w.thread_id \
             WHERE w.org_id = $1 \
         ), corrected AS ( \
             UPDATE thread_window w SET transcript_bytes = c.actual_bytes FROM counted c \
             WHERE w.org_id = $1 AND w.thread_id = c.thread_id \
                   AND c.recorded_bytes <> c.actual_bytes \
         ) \
         SELECT user_id, thread_id, recorded_bytes, actual_bytes FROM counted \
         WHERE recorded_bytes <> actual_bytes ORDER BY user_id, thread_id COLLATE \"C\"",
    )
    .bind(org_id)
    .fetch_all(&mut *tx)
    .await?;
    let users: Vec<Uuid> = sqlx::query_scalar("SELECT id FROM users WHERE org_id = $1 ORDER BY id")
        .bind(org_id)
        .fetch_all(&mut *tx)
        .await?;
    let mut transitions = Vec::new();
    for user_id in users {
        let changed = decide(&mut tx, org_id, user_id, now_unix_seconds).await?;
        transitions.extend(changed.into_iter().map(|transition| (user_id, transition)));
    }
    sqlx::query("UPDATE orgs SET window_recomputed_at = now() WHERE id = $1")
        .bind(org_id)
        .execute(&mut *tx)
        .await?;
    tx.commit().await?;
    Ok(Some(Recomputed { drift, transitions }))
}
