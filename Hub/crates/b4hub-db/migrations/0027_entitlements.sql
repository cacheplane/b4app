-- Entitlements and metering: what an account is allowed, and how much the hub stores for it.
--
-- `entitlement_assignments` gives one entitlement a value for a user, or for the whole org when
-- `user_id` is null; a null `value` is unlimited. Nothing is written at sign-up: an account with no
-- assignment has the hub's defaults. `user_usage` holds the bytes stored for each user across the
-- synced tables, soft-deleted rows included, because the hub keeps those (D-089). Both are
-- tenant-private under row-level security.
--
-- Both cascade from `orgs` and `users`: while a deploy rolls, a hub on the release before this one
-- deletes an account by the tables it knows, and these rows must not stop it.
--
-- `b4hub_row_bytes(to_jsonb(row))` is the one definition of "bytes stored". It measures the row's
-- JSON text, so compression does not change it. It counts every column, so a later migration that
-- adds a column to a synced table changes the size of every row in it.
--
-- The `meter_row` triggers keep `stored_bytes` in the transaction that writes the row. They count
-- nothing when no tenant is set, so a migration that changes synced rows, or the columns of a
-- synced table, must end by recomputing usage for the rows it touched, as the backfill below does.
-- There is no delete trigger: only deleting an account removes a synced row, and its usage goes too.

-- This file runs in one transaction and locks every synced table. Without a limit it would queue
-- behind a long read or write, and every later statement on that table would queue behind it, so
-- all sync would stall. With one, a lock not granted in 10 s fails the migration, which rolls back
-- whole, and the operator runs it again. The limit is on each wait, not on the backfill.
SET LOCAL lock_timeout = '10s';

CREATE TABLE entitlement_assignments (
    id         uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    org_id     uuid NOT NULL REFERENCES orgs (id) ON DELETE CASCADE,
    user_id    uuid REFERENCES users (id) ON DELETE CASCADE,
    key        text NOT NULL,
    value      bigint CHECK (value >= 0),
    expires_at timestamptz,
    note       text,
    created_at timestamptz NOT NULL DEFAULT now(),
    UNIQUE NULLS NOT DISTINCT (org_id, user_id, key)
);
ALTER TABLE entitlement_assignments ENABLE ROW LEVEL SECURITY;
ALTER TABLE entitlement_assignments FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON entitlement_assignments
    USING (org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid);

CREATE TABLE user_usage (
    org_id       uuid NOT NULL REFERENCES orgs (id) ON DELETE CASCADE,
    user_id      uuid NOT NULL REFERENCES users (id) ON DELETE CASCADE,
    stored_bytes bigint NOT NULL DEFAULT 0,
    recounted_at timestamptz,
    PRIMARY KEY (org_id, user_id)
);
ALTER TABLE user_usage ENABLE ROW LEVEL SECURITY;
ALTER TABLE user_usage FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON user_usage
    USING (org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid);

CREATE FUNCTION b4hub_row_bytes(jsonb) RETURNS bigint LANGUAGE sql IMMUTABLE AS $$
    SELECT octet_length($1::text)::bigint
$$;

CREATE FUNCTION b4hub_meter_row() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
    delta bigint;
BEGIN
    -- No tenant set means a migration or an operator statement: uncounted by rule; such a writer
    -- recomputes usage itself, and the recount, run at every instance start and then daily, is
    -- the backstop.
    IF NULLIF(current_setting('b4hub.org_id', true), '') IS NULL THEN
        RETURN NULL;
    END IF;
    delta := b4hub_row_bytes(to_jsonb(NEW));
    IF TG_OP = 'UPDATE' THEN
        delta := delta - b4hub_row_bytes(to_jsonb(OLD));
        -- An insert always writes, so a user with a synced row has a usage row.
        IF delta = 0 THEN
            RETURN NULL;
        END IF;
    END IF;
    INSERT INTO user_usage (org_id, user_id, stored_bytes) VALUES (NEW.org_id, NEW.user_id, delta)
    ON CONFLICT (org_id, user_id) DO UPDATE SET stored_bytes = user_usage.stored_bytes + EXCLUDED.stored_bytes;
    RETURN NULL;
END $$;

CREATE TRIGGER meter_row AFTER INSERT OR UPDATE ON "connections"
    FOR EACH ROW EXECUTE FUNCTION b4hub_meter_row();
CREATE TRIGGER meter_row AFTER INSERT OR UPDATE ON "environments"
    FOR EACH ROW EXECUTE FUNCTION b4hub_meter_row();
CREATE TRIGGER meter_row AFTER INSERT OR UPDATE ON "environmentFolders"
    FOR EACH ROW EXECUTE FUNCTION b4hub_meter_row();
CREATE TRIGGER meter_row AFTER INSERT OR UPDATE ON "threads"
    FOR EACH ROW EXECUTE FUNCTION b4hub_meter_row();
CREATE TRIGGER meter_row AFTER INSERT OR UPDATE ON "turns"
    FOR EACH ROW EXECUTE FUNCTION b4hub_meter_row();
CREATE TRIGGER meter_row AFTER INSERT OR UPDATE ON "displayItems"
    FOR EACH ROW EXECUTE FUNCTION b4hub_meter_row();
CREATE TRIGGER meter_row AFTER INSERT OR UPDATE ON "backgroundTasks"
    FOR EACH ROW EXECUTE FUNCTION b4hub_meter_row();
CREATE TRIGGER meter_row AFTER INSERT OR UPDATE ON "runtimeRequests"
    FOR EACH ROW EXECUTE FUNCTION b4hub_meter_row();
CREATE TRIGGER meter_row AFTER INSERT OR UPDATE ON "drafts"
    FOR EACH ROW EXECUTE FUNCTION b4hub_meter_row();
CREATE TRIGGER meter_row AFTER INSERT OR UPDATE ON "connectionUsage"
    FOR EACH ROW EXECUTE FUNCTION b4hub_meter_row();
CREATE TRIGGER meter_row AFTER INSERT OR UPDATE ON "viewSettings"
    FOR EACH ROW EXECUTE FUNCTION b4hub_meter_row();

-- The backfill reads and writes rows of every org without a tenant, so forcing is lifted for these
-- tables and then restored. DDL is transactional here, so a failure leaves the flags untouched, and
-- the locks it takes hold off writers until the triggers are in place.
ALTER TABLE "connections" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "environments" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "environmentFolders" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "threads" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "turns" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "displayItems" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "backgroundTasks" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "runtimeRequests" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "drafts" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "connectionUsage" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE "viewSettings" NO FORCE ROW LEVEL SECURITY;
ALTER TABLE user_usage NO FORCE ROW LEVEL SECURITY;

INSERT INTO user_usage (org_id, user_id, stored_bytes, recounted_at)
SELECT org_id, user_id, sum(bytes)::bigint, now()
FROM (
    SELECT org_id, user_id, sum(b4hub_row_bytes(to_jsonb(t))) AS bytes
        FROM "connections" t GROUP BY org_id, user_id
    UNION ALL
    SELECT org_id, user_id, sum(b4hub_row_bytes(to_jsonb(t))) AS bytes
        FROM "environments" t GROUP BY org_id, user_id
    UNION ALL
    SELECT org_id, user_id, sum(b4hub_row_bytes(to_jsonb(t))) AS bytes
        FROM "environmentFolders" t GROUP BY org_id, user_id
    UNION ALL
    SELECT org_id, user_id, sum(b4hub_row_bytes(to_jsonb(t))) AS bytes
        FROM "threads" t GROUP BY org_id, user_id
    UNION ALL
    SELECT org_id, user_id, sum(b4hub_row_bytes(to_jsonb(t))) AS bytes
        FROM "turns" t GROUP BY org_id, user_id
    UNION ALL
    SELECT org_id, user_id, sum(b4hub_row_bytes(to_jsonb(t))) AS bytes
        FROM "displayItems" t GROUP BY org_id, user_id
    UNION ALL
    SELECT org_id, user_id, sum(b4hub_row_bytes(to_jsonb(t))) AS bytes
        FROM "backgroundTasks" t GROUP BY org_id, user_id
    UNION ALL
    SELECT org_id, user_id, sum(b4hub_row_bytes(to_jsonb(t))) AS bytes
        FROM "runtimeRequests" t GROUP BY org_id, user_id
    UNION ALL
    SELECT org_id, user_id, sum(b4hub_row_bytes(to_jsonb(t))) AS bytes
        FROM "drafts" t GROUP BY org_id, user_id
    UNION ALL
    SELECT org_id, user_id, sum(b4hub_row_bytes(to_jsonb(t))) AS bytes
        FROM "connectionUsage" t GROUP BY org_id, user_id
    UNION ALL
    SELECT org_id, user_id, sum(b4hub_row_bytes(to_jsonb(t))) AS bytes
        FROM "viewSettings" t GROUP BY org_id, user_id
) stored
GROUP BY org_id, user_id;

ALTER TABLE "connections" FORCE ROW LEVEL SECURITY;
ALTER TABLE "environments" FORCE ROW LEVEL SECURITY;
ALTER TABLE "environmentFolders" FORCE ROW LEVEL SECURITY;
ALTER TABLE "threads" FORCE ROW LEVEL SECURITY;
ALTER TABLE "turns" FORCE ROW LEVEL SECURITY;
ALTER TABLE "displayItems" FORCE ROW LEVEL SECURITY;
ALTER TABLE "backgroundTasks" FORCE ROW LEVEL SECURITY;
ALTER TABLE "runtimeRequests" FORCE ROW LEVEL SECURITY;
ALTER TABLE "drafts" FORCE ROW LEVEL SECURITY;
ALTER TABLE "connectionUsage" FORCE ROW LEVEL SECURITY;
ALTER TABLE "viewSettings" FORCE ROW LEVEL SECURITY;
ALTER TABLE user_usage FORCE ROW LEVEL SECURITY;
