-- Optional beta-only policy. Install as the owner after schema.sql. No grants exist by default.
-- Keep the offer outside the backup schemas. A restore must not authorize deployments.
CREATE SCHEMA IF NOT EXISTS b4beta;
REVOKE ALL ON SCHEMA b4beta FROM PUBLIC;
CREATE TABLE IF NOT EXISTS b4beta.offer (
    singleton boolean PRIMARY KEY DEFAULT true CHECK (singleton),
    grant_id uuid NOT NULL UNIQUE,
    org_id uuid NOT NULL,
    owner_id uuid NOT NULL,
    terms text NOT NULL CHECK (terms='b4run-us-release-notes-v1'),
    tree_sha256 text NOT NULL CHECK (tree_sha256 ~ '^[0-9a-f]{64}$'),
    expires_at timestamptz NOT NULL,
    closed boolean NOT NULL DEFAULT false,
    project_id uuid,
    writer_token uuid,
    accepted_at timestamptz,
    CHECK ((project_id IS NULL AND writer_token IS NULL AND accepted_at IS NULL)
        OR (project_id IS NOT NULL AND writer_token IS NOT NULL AND accepted_at IS NOT NULL))
);
ALTER TABLE b4beta.offer ENABLE ROW LEVEL SECURITY;
ALTER TABLE b4beta.offer FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS offer_scope ON b4beta.offer;
CREATE POLICY offer_scope ON b4beta.offer USING
    (org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid);
GRANT USAGE ON SCHEMA b4beta TO b4hub_app;
GRANT SELECT, UPDATE(project_id, writer_token, accepted_at) ON b4beta.offer TO b4hub_app;

CREATE OR REPLACE FUNCTION b4beta.fixed_binding() RETURNS trigger LANGUAGE plpgsql AS $$
BEGIN
    IF OLD.project_id IS NOT NULL AND
       (OLD.project_id,OLD.writer_token,OLD.accepted_at) IS DISTINCT FROM
       (NEW.project_id,NEW.writer_token,NEW.accepted_at) THEN
        RAISE EXCEPTION 'beta offer is already bound';
    END IF;
    RETURN NEW;
END;
$$;
CREATE OR REPLACE TRIGGER fixed_binding BEFORE UPDATE ON b4beta.offer
    FOR EACH ROW EXECUTE FUNCTION b4beta.fixed_binding();

-- An offer may only be bound once. Pausing, releasing or handing off the writer
-- is permanent for this offer, even when the original device later reclaims it.
CREATE OR REPLACE VIEW b4beta.binding WITH (security_barrier = true) AS
SELECT o.org_id,o.owner_id,o.grant_id,o.project_id,o.tree_sha256,
       o.expires_at,o.terms,
       (NOT o.closed AND o.expires_at > now() AND EXISTS (
          SELECT 1 FROM b4projects.projects p
          WHERE p.org_id=o.org_id AND p.owner_id=o.owner_id AND p.project_id=o.project_id
            AND p.writer_token=o.writer_token AND NOT p.paused AND NOT p.writer_released
            AND p.writer_generation=0 AND NOT EXISTS (
              SELECT 1 FROM b4projects.receipts r WHERE r.org_id=o.org_id AND r.owner_id=o.owner_id
                AND r.project_id=o.project_id AND r.generation>1 AND r.preview IS NOT TRUE
            )
       )) AS active, o.closed
FROM b4beta.offer o
WHERE o.org_id=NULLIF(current_setting('b4hub.org_id', true), '')::uuid;
GRANT SELECT ON b4beta.binding TO b4hub_app;
