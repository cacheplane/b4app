-- The recent window: per thread, what decides whether its transcript is served to devices.
--
-- `thread_window` holds one row per thread, soft-deleted threads included, tenant-private under
-- row-level security:
--
-- - `last_activity` is the newest of the thread's `createdAt`, its latest turn's `updatedAt` (the
--   turn with the greatest `createdAt`, ties by the greatest `id`) and its requests' greatest
--   `updatedAt`, compared bytewise as the text they are: the definition the Mac and the phone
--   list threads by. The push path keeps it (`b4hub_db::window`); it is empty until then.
-- - `transcript_bytes` is `b4hub_row_bytes` summed over the thread's `displayItems` rows that are
--   not deleted. The `window_item` trigger keeps it in the transaction that writes the row.
-- - `served` is the decision, and `changed_seq` the number, from the sequence behind
--   `changes.hub_seq`, given to the last change that devices are told of; it is null for a thread
--   that was never withheld. Pulls and snapshots leave out the `displayItems` of a thread that is
--   not served.
-- - `stated_transcript` is whether `transcript_bytes` was above zero at `changed_seq`. When that
--   stops being so for a withheld thread, the thread gets a new `changed_seq`.
--
-- The row is the hub's own, neither synced nor metered. It cascades from `orgs` and `users`,
-- because a hub on the release before this one deletes an account by the tables it knows while a
-- deploy rolls. It has no foreign key to `threads`, for the same reason.
--
-- Like the metering triggers of 0027, `window_item` counts nothing when no tenant is set, so a
-- migration that changes `displayItems` rows, or the table's columns, must end by recomputing
-- `transcript_bytes` for the threads it touched, as the backfill below does.

-- As in 0027: a lock not granted in 10 s fails the migration, which rolls back whole, rather than
-- stalling all sync behind it. The limit is on each wait, not on the backfill.
SET LOCAL lock_timeout = '10s';

CREATE TABLE thread_window (
    org_id            uuid NOT NULL REFERENCES orgs (id) ON DELETE CASCADE,
    user_id           uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    thread_id         text NOT NULL,
    last_activity     text NOT NULL DEFAULT '',
    transcript_bytes  bigint NOT NULL DEFAULT 0,
    served            boolean NOT NULL DEFAULT true,
    changed_seq       bigint,
    stated_transcript boolean NOT NULL DEFAULT false,
    PRIMARY KEY (org_id, thread_id)
);
CREATE INDEX thread_window_by_user ON thread_window (org_id, user_id);
CREATE INDEX thread_window_withheld ON thread_window (org_id, user_id) WHERE NOT served;
CREATE INDEX thread_window_changed ON thread_window (org_id, changed_seq) WHERE changed_seq IS NOT NULL;
ALTER TABLE thread_window ENABLE ROW LEVEL SECURITY;
ALTER TABLE thread_window FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON thread_window
    USING (org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid);

CREATE INDEX "displayItems_by_thread" ON "displayItems" (org_id, "threadId");

CREATE FUNCTION b4hub_window_item() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    new_bytes bigint := 0;
    old_bytes bigint := 0;
BEGIN
    -- No tenant set means a migration or an operator statement: uncounted by rule, as in
    -- `b4hub_meter_row`.
    IF NULLIF(current_setting('b4hub.org_id', true), '') IS NULL THEN
        RETURN NULL;
    END IF;
    IF NEW.deleted_at IS NULL THEN
        new_bytes := b4hub_row_bytes(to_jsonb(NEW));
    END IF;
    IF TG_OP = 'UPDATE' THEN
        IF OLD.deleted_at IS NULL THEN
            old_bytes := b4hub_row_bytes(to_jsonb(OLD));
        END IF;
        IF OLD."threadId" IS DISTINCT FROM NEW."threadId" THEN
            -- The item left its thread and takes its bytes along; all of its new size is then
            -- new to the other thread.
            UPDATE thread_window SET transcript_bytes = transcript_bytes - old_bytes
            WHERE org_id = OLD.org_id AND thread_id = OLD."threadId" AND old_bytes <> 0;
            old_bytes := 0;
        END IF;
    END IF;
    IF NEW."threadId" IS NULL OR new_bytes = old_bytes THEN
        RETURN NULL;
    END IF;
    INSERT INTO thread_window (org_id, user_id, thread_id, transcript_bytes)
    VALUES (NEW.org_id, NEW.user_id, NEW."threadId", new_bytes - old_bytes)
    ON CONFLICT (org_id, thread_id) DO UPDATE
    SET transcript_bytes = thread_window.transcript_bytes + EXCLUDED.transcript_bytes;
    RETURN NULL;
END $$;

CREATE TRIGGER window_item AFTER INSERT OR UPDATE ON "displayItems"
    FOR EACH ROW EXECUTE FUNCTION b4hub_window_item();

-- The backfill reads and writes rows of every org without a tenant, so forcing is lifted for these
-- tables and then restored, as in 0027.
ALTER TABLE "threads" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "turns" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "displayItems" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "runtimeRequests" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE thread_window NO FORCE ROW LEVEL SECURITY;

INSERT INTO thread_window (org_id, user_id, thread_id, last_activity, transcript_bytes)
SELECT t.org_id, t.user_id, t."id",
       COALESCE(GREATEST(t."createdAt" COLLATE "C", latest."updatedAt", requests."updatedAt"), ''),
       COALESCE(items.bytes, 0)
FROM "threads" t
LEFT JOIN (
    SELECT DISTINCT ON (org_id, user_id, "threadId") org_id, user_id, "threadId", "updatedAt"
    FROM "turns" WHERE deleted_at IS NULL
    ORDER BY org_id, user_id, "threadId",
             "createdAt" COLLATE "C" DESC NULLS LAST, "id" COLLATE "C" DESC
) latest ON latest.org_id = t.org_id AND latest.user_id = t.user_id AND latest."threadId" = t."id"
LEFT JOIN (
    SELECT org_id, user_id, "threadId", max("updatedAt" COLLATE "C") AS "updatedAt"
    FROM "runtimeRequests" WHERE deleted_at IS NULL
    GROUP BY org_id, user_id, "threadId"
) requests ON requests.org_id = t.org_id AND requests.user_id = t.user_id
    AND requests."threadId" = t."id"
LEFT JOIN (
    SELECT org_id, "threadId", sum(b4hub_row_bytes(to_jsonb(d)))::bigint AS bytes
    FROM "displayItems" d WHERE deleted_at IS NULL
    GROUP BY org_id, "threadId"
) items ON items.org_id = t.org_id AND items."threadId" = t."id";

ALTER TABLE "threads" FORCE ROW LEVEL SECURITY;
ALTER TABLE "turns" FORCE ROW LEVEL SECURITY;
ALTER TABLE "displayItems" FORCE ROW LEVEL SECURITY;
ALTER TABLE "runtimeRequests" FORCE ROW LEVEL SECURITY;
ALTER TABLE thread_window FORCE ROW LEVEL SECURITY;
