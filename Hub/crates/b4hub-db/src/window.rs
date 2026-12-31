//! What decides whether a thread's transcript is served to devices (`thread_window`): one row per
//! thread with its last activity and the bytes of its transcript. The `window_item` trigger of
//! `0028_thread_window.sql` keeps the bytes in the transaction that writes an item; the push path
//! keeps the activity through [`refresh_activity`].

use sqlx::postgres::PgConnection;
use sqlx::types::Uuid;
use sqlx::FromRow;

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
