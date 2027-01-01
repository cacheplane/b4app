-- Optional beta-only policy. Run as owner after schema.sql in one transaction.
-- Offers are never recovered from a project backup. No invitation is created here.
CREATE SCHEMA IF NOT EXISTS b4beta;
REVOKE ALL ON SCHEMA b4beta FROM PUBLIC;
CREATE TABLE IF NOT EXISTS b4beta.offer (
    grant_id uuid PRIMARY KEY,
    org_id uuid NOT NULL,
    owner_id uuid NOT NULL,
    terms text NOT NULL,
    tree_sha256 text NOT NULL CHECK (tree_sha256 ~ '^[0-9a-f]{64}$'),
    expires_at timestamptz NOT NULL,
    closed boolean NOT NULL DEFAULT false,
    project_id uuid,
    writer_token uuid,
    accepted_at timestamptz,
    CHECK ((project_id IS NULL AND writer_token IS NULL AND accepted_at IS NULL)
        OR (project_id IS NOT NULL AND writer_token IS NOT NULL AND accepted_at IS NOT NULL))
);

-- Preserve v1's single, one-way grant (including expired grants) on upgrade.
-- A v2 grant is reserved for its exact project before a writer can accept it.
ALTER TABLE b4beta.offer
    DROP COLUMN IF EXISTS singleton,
    DROP CONSTRAINT IF EXISTS offer_terms_check,
    DROP CONSTRAINT IF EXISTS offer_policy,
    ADD COLUMN IF NOT EXISTS approved_project_id uuid,
    ADD COLUMN IF NOT EXISTS workspace uuid,
    ADD COLUMN IF NOT EXISTS stage_sha256 text,
    ADD COLUMN IF NOT EXISTS recipe_sha256 text,
    ADD COLUMN IF NOT EXISTS image text,
    ADD COLUMN IF NOT EXISTS editable text[],
    ADD COLUMN IF NOT EXISTS max_submissions integer NOT NULL DEFAULT 2,
    ADD COLUMN IF NOT EXISTS worker_oid oid,
    ADD COLUMN IF NOT EXISTS accepted_generation bigint;

ALTER TABLE b4beta.offer ADD CONSTRAINT offer_policy CHECK ((
    (terms='b4run-us-release-notes-v1' AND approved_project_id IS NULL
      AND accepted_generation IS NULL AND workspace IS NULL AND stage_sha256 IS NULL AND recipe_sha256 IS NULL
      AND image IS NULL AND editable IS NULL AND max_submissions=2)
    OR (terms='b4run-us-project-v2' AND approved_project_id <> grant_id
      AND ((project_id IS NULL AND accepted_generation IS NULL) OR
           (project_id=approved_project_id AND accepted_generation>0))
      AND workspace IS NOT NULL AND stage_sha256 ~ '^[a-f0-9]{64}$'
      AND recipe_sha256 ~ '^[a-f0-9]{64}$' AND image ~ '^sha256:[a-f0-9]{64}$'
      AND cardinality(editable) BETWEEN 1 AND 1000 AND array_position(editable,NULL) IS NULL
      AND max_submissions IN (1,2))
) IS TRUE);
CREATE UNIQUE INDEX IF NOT EXISTS single_starter ON b4beta.offer(terms)
    WHERE terms='b4run-us-release-notes-v1';
CREATE UNIQUE INDEX IF NOT EXISTS project_grant ON b4beta.offer
    (org_id,owner_id,(COALESCE(approved_project_id,project_id)));

ALTER TABLE b4beta.offer ENABLE ROW LEVEL SECURITY;
ALTER TABLE b4beta.offer FORCE ROW LEVEL SECURITY;
DROP POLICY IF EXISTS offer_scope ON b4beta.offer;
CREATE POLICY offer_scope ON b4beta.offer USING
    (org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid);
GRANT USAGE ON SCHEMA b4beta TO b4hub_app;
GRANT SELECT, UPDATE(project_id, writer_token, accepted_at, accepted_generation) ON b4beta.offer TO b4hub_app;

CREATE OR REPLACE FUNCTION b4beta.fixed_binding() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog AS $$
DECLARE mutable text[] := ARRAY['project_id','writer_token','accepted_at','accepted_generation','closed'];
BEGIN
    IF (to_jsonb(OLD)-mutable) IS DISTINCT FROM (to_jsonb(NEW)-mutable)
       OR (OLD.closed AND NOT NEW.closed)
       OR ((OLD.project_id IS NOT NULL OR OLD.closed OR OLD.expires_at<=clock_timestamp())
           AND (OLD.project_id,OLD.writer_token,OLD.accepted_at,OLD.accepted_generation) IS DISTINCT FROM
               (NEW.project_id,NEW.writer_token,NEW.accepted_at,NEW.accepted_generation)) THEN
        RAISE EXCEPTION 'beta offer is immutable';
    END IF;
    RETURN NEW;
END;
$$;
CREATE OR REPLACE TRIGGER fixed_binding BEFORE UPDATE ON b4beta.offer
    FOR EACH ROW EXECUTE FUNCTION b4beta.fixed_binding();

-- Pausing, releasing or handing off the writer permanently ends this grant.
CREATE OR REPLACE VIEW b4beta.binding WITH (security_barrier = true) AS
SELECT o.org_id,o.owner_id,o.grant_id,o.project_id,o.tree_sha256,
       o.expires_at,o.terms,
       (NOT o.closed AND o.expires_at > clock_timestamp() AND EXISTS (
          SELECT 1 FROM b4projects.projects p
          JOIN public.users u ON u.org_id=p.org_id AND u.id=p.owner_id
            AND u.deleted_at IS NULL AND u.suspended_at IS NULL
          JOIN public.orgs tenant ON tenant.id=p.org_id AND tenant.suspended_at IS NULL
          WHERE p.org_id=o.org_id AND p.owner_id=o.owner_id AND p.project_id=o.project_id
            AND p.writer_token=o.writer_token AND NOT p.paused AND NOT p.writer_released
            AND p.writer_generation=0 AND EXISTS (
              SELECT 1 FROM b4projects.receipts r WHERE r.org_id=o.org_id AND r.owner_id=o.owner_id
                AND r.project_id=o.project_id AND r.generation=COALESCE(o.accepted_generation,1) AND r.preview IS FALSE
                AND r.tree_sha256=o.tree_sha256
            ) AND NOT EXISTS (
              SELECT 1 FROM b4projects.receipts r WHERE r.org_id=o.org_id AND r.owner_id=o.owner_id
                AND r.project_id=o.project_id AND r.generation>COALESCE(o.accepted_generation,1) AND r.preview IS NOT TRUE
            )
       )) AS active, o.closed, o.approved_project_id, o.workspace, o.stage_sha256,
       o.recipe_sha256, o.image, o.editable, o.max_submissions
FROM b4beta.offer o
WHERE o.org_id=NULLIF(current_setting('b4hub.org_id', true), '')::uuid;
GRANT SELECT ON b4beta.binding TO b4hub_app;

-- Automatic server retirement can precede final trace cleanup. Preserve
-- those receipts through deletion for the operator's explicit drain too.
CREATE OR REPLACE TRIGGER discard_inactive AFTER UPDATE OF source_generation ON b4projects.jobs
    FOR EACH ROW WHEN (NEW.source_generation IS NULL)
    EXECUTE FUNCTION b4projects.discard_inactive('retain_removed');
