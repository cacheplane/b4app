//! What decides whether a thread's transcript is served to devices (`thread_window`): one row per
//! thread with its last activity and the bytes of its transcript. The `window_item` trigger of
//! `0028_thread_window.sql` keeps the bytes in the transaction that writes an item; the push path
//! keeps the activity through [`refresh_activity`]. From these [`decide`] picks the served
//! threads, in each push and, through [`recompute`], in the daily maintenance pass. Pulls and
//! snapshots leave out the transcripts of the others and report the states to the device.

use b4hub_core::change::WindowEntry;
use b4hub_core::entitlements::{Allowance, HISTORY_SERVED_BYTES, HISTORY_SERVED_DAYS};
use b4hub_core::window::{cutoff, served, Candidate};
use sqlx::postgres::PgConnection;
use sqlx::types::Uuid;
use sqlx::{FromRow, Postgres, Transaction};

use crate::changes::lock_org;
use crate::entitlements::effective_in;
use crate::{Db, Result};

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

/// The user's threads whose state changed after `after` and by `through`, with their state now, by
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

/// What [`decide`] reads of one thread.
#[derive(FromRow)]
struct Decidable {
    thread_id: String,
    pinned: bool,
    deleted: bool,
    last_activity: String,
    transcript_bytes: i64,
    served: bool,
}

/// Decides which of the user's threads are served under their allowances now, records it, and
/// returns the threads whose state changed, by id. Each change is stamped with the next number of
/// the feed's own sequence, so the caller must hold the org's push lock.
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
        let cutoff = match days {
            Allowance::Unlimited => None,
            Allowance::Limit(days) => Some(cutoff(now_unix_seconds, days)),
        };
        changed(tx, org_id, user_id, cutoff.as_deref(), bytes).await?
    };
    if transitions.is_empty() {
        return Ok(transitions);
    }
    let (ids, states): (Vec<&str>, Vec<bool>) = transitions
        .iter()
        .map(|transition| (transition.thread_id.as_str(), transition.served))
        .unzip();
    sqlx::query(
        "UPDATE thread_window w SET served = v.served, \
                changed_seq = nextval(pg_get_serial_sequence('changes', 'hub_seq')) \
         FROM unnest($2::text[], $3::boolean[]) AS v (thread_id, served) \
         WHERE w.org_id = $1 AND w.thread_id = v.thread_id",
    )
    .bind(org_id)
    .bind(ids)
    .bind(states)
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
    let threads: Vec<Decidable> = sqlx::query_as(
        "SELECT w.thread_id, COALESCE(t.\"pinned\", false) AS pinned, \
                (t.deleted_at IS NOT NULL OR t.\"userDeletedAt\" IS NOT NULL) AS deleted, \
                w.last_activity, w.transcript_bytes, w.served \
         FROM thread_window w \
         JOIN \"threads\" t ON t.org_id = w.org_id AND t.\"id\" = w.thread_id \
         WHERE w.org_id = $1 AND w.user_id = $2 ORDER BY w.thread_id COLLATE \"C\"",
    )
    .bind(org_id)
    .bind(user_id)
    .fetch_all(&mut **tx)
    .await?;
    let candidates: Vec<_> = threads
        .iter()
        .map(|thread| Candidate {
            thread_id: &thread.thread_id,
            pinned: thread.pinned,
            deleted: thread.deleted,
            // Empty is unknown, not old: it counts as just inside the days.
            last_activity: match thread.last_activity.as_str() {
                "" => cutoff.unwrap_or_default(),
                known => known,
            },
            transcript_bytes: thread.transcript_bytes,
        })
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

/// Recomputes the row of every thread of the org from the synced rows, creating those that are
/// missing, then decides for each user, which is how a thread leaves the window as time passes.
/// Returns only the threads whose recorded bytes were wrong, by user and id.
///
/// Takes the org's push lock for its one transaction, as [`crate::usage::recount`] does.
pub async fn recompute(db: &Db, org_id: Uuid, now_unix_seconds: i64) -> Result<Vec<WindowDrift>> {
    let mut tx = db.tenant_tx(org_id).await?;
    lock_org(&mut tx, org_id).await?;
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
    for user_id in users {
        decide(&mut tx, org_id, user_id, now_unix_seconds).await?;
    }
    tx.commit().await?;
    Ok(drift)
}
