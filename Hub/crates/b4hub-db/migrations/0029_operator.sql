-- What the operator commands need: suspending an account, knowing whether an org's transcripts have
-- been measured, and a record of what operators did.
--
-- A user is suspended while `suspended_at` is set on their own row or on their org's;
-- `suspended_reason` is the operator's text.
--
-- `orgs.window_recomputed_at` is when `b4hub_db::window::recompute` last completed for the org, and
-- null while it never has since this migration: until then its transcripts' sizes may be missing or
-- short (see 0028), so a history entitlement must not be set. An org that exists now stays null. One
-- created from here on starts measured, because the `window_item` trigger has counted every
-- transcript row it ever had; hence the default, set after the column is added.
--
-- `operator_actions` holds one row per change an operator command made. It has no foreign keys, so
-- a record outlives the account it names, and it keeps the slug and username to stay readable then.
-- The hub never copies an account's email address into it; text the operator types (the operator's
-- name, a reason, a note) is recorded as typed. It is the operators' own, not a tenant's, so it has
-- no row-level security; instead the application role has no privilege on it at all.

-- As in 0027: a lock not granted in 10 s fails the migration, which rolls back whole, rather than
-- stalling every request behind it.
SET LOCAL lock_timeout = '10s';

ALTER TABLE orgs
    ADD COLUMN suspended_at         timestamptz,
    ADD COLUMN suspended_reason     text,
    ADD COLUMN window_recomputed_at timestamptz;
ALTER TABLE orgs ALTER COLUMN window_recomputed_at SET DEFAULT now();

ALTER TABLE users
    ADD COLUMN suspended_at     timestamptz,
    ADD COLUMN suspended_reason text;

CREATE TABLE operator_actions (
    id       uuid PRIMARY KEY,
    at       timestamptz NOT NULL DEFAULT now(),
    operator text NOT NULL,
    action   text NOT NULL,
    org_id   uuid,
    org_slug text,
    user_id  uuid,
    username text,
    detail   jsonb NOT NULL DEFAULT '{}'
);
CREATE INDEX operator_actions_newest ON operator_actions (at DESC, id);

-- The default privileges an earlier `migrate` set have just opened the table to the application
-- role. `migrate` revokes that after every run; this does the same here, so the table is closed even
-- if `migrate` fails between the migrator and that step. The role does not exist yet on a fresh
-- database, hence the condition (as in 0006).
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'b4hub_app') THEN
        REVOKE ALL ON operator_actions FROM b4hub_app;
    END IF;
END
$$;
