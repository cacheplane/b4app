-- Once on a writer-enabled pilot after Hub migration 0029 or later. Stop the API and worker first.
BEGIN;
-- Only the source pointer follows a deletion. Preserve provider attempts
-- independently of the account while their targets may still need removal.
-- Use PostgreSQL 15+ selective SET NULL so unrelated owners cannot collide.
ALTER TABLE b4projects.jobs ADD COLUMN source_generation bigint;
ALTER TABLE b4projects.jobs NO FORCE ROW LEVEL SECURITY;
UPDATE b4projects.jobs SET source_generation=generation;
ALTER TABLE b4projects.jobs FORCE ROW LEVEL SECURITY;
ALTER TABLE b4projects.jobs
    DROP CONSTRAINT jobs_org_id_owner_id_project_id_generation_fkey,
    ADD CHECK (source_generation=generation),
    ADD FOREIGN KEY (org_id,owner_id,project_id,source_generation)
        REFERENCES b4projects.revisions ON DELETE SET NULL (source_generation);

CREATE OR REPLACE VIEW b4projects.authorized_jobs WITH (security_barrier = true) AS
SELECT j.* FROM b4projects.jobs j
JOIN b4projects.projects p USING (org_id, owner_id, project_id, generation)
JOIN public.users u ON u.org_id=p.org_id AND u.id=p.owner_id AND u.deleted_at IS NULL
    AND u.suspended_at IS NULL
JOIN public.orgs o ON o.id=p.org_id AND o.suspended_at IS NULL
JOIN public.devices d ON d.id = p.writer_id AND d.org_id = p.org_id AND d.user_id = p.owner_id
JOIN public.device_tokens t ON t.id = p.writer_token AND t.org_id = d.org_id AND t.device_id = d.id
WHERE j.org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid
  AND j.source_generation IS NOT NULL AND p.preview AND d.platform = 'macos' AND d.revoked_at IS NULL
  AND d.revision = p.writer_revision AND t.revoked_at IS NULL
  AND NOT EXISTS (SELECT 1 FROM public.hub_settings WHERE key = 'maintenance');

CREATE FUNCTION b4projects.attach_source() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog AS $$
BEGIN
    NEW.source_generation := NEW.generation;
    RETURN NEW;
END;
$$;
CREATE TRIGGER attach_source BEFORE INSERT ON b4projects.jobs
    FOR EACH ROW EXECUTE FUNCTION b4projects.attach_source();

-- Include nested rollback receipts. Builds that never recorded intent can
-- disappear with their source. An unknown outcome must stay recoverable.
CREATE FUNCTION b4projects.pending(state text, receipt jsonb, retain_removed boolean DEFAULT false)
RETURNS boolean
LANGUAGE sql IMMUTABLE SET search_path=pg_catalog AS $$
    SELECT EXISTS (
        SELECT 1 FROM (
            SELECT $1 AS phase,$2 AS attempt
            UNION ALL
            SELECT r->>'state',r->'receipt' FROM jsonb_array_elements($2->'rollbacks') r
        ) attempts
        WHERE ($3 OR phase IS DISTINCT FROM 'removed') AND
          (phase IN ('submitting','unconfirmed','ready','removing')
           OR attempt ?| ARRAY['name','id','reservation','intent'])
    )
$$;
CREATE VIEW b4projects.job_status WITH (security_barrier=true) AS
SELECT org_id,owner_id,project_id,generation,state,b4projects.pending(state,receipt) AS pending
FROM b4projects.jobs
WHERE org_id=NULLIF(current_setting('b4hub.org_id',true),'')::uuid;
GRANT SELECT ON b4projects.job_status TO b4hub_app;

-- FK cascades run triggers as the original caller. Give this narrowly scoped
-- trigger owner rights instead of granting the API role DELETE on the ledger.
CREATE FUNCTION b4projects.discard_inactive() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog AS $$
BEGIN
    DELETE FROM b4projects.jobs
    WHERE org_id=NEW.org_id AND owner_id=NEW.owner_id AND project_id=NEW.project_id
        AND generation=NEW.generation AND source_generation IS NULL
        AND NOT b4projects.pending(state,receipt,TG_ARGV[0]='retain_removed');
    RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION b4projects.discard_inactive() FROM PUBLIC;
CREATE TRIGGER discard_inactive AFTER UPDATE OF source_generation ON b4projects.jobs
    FOR EACH ROW WHEN (NEW.source_generation IS NULL)
    EXECUTE FUNCTION b4projects.discard_inactive();

-- Reusing a deleted project UUID could otherwise bring a detached job back
-- under a new writer or bury the only surviving record of a provider target.
CREATE FUNCTION b4projects.reserve_cleanup_id() RETURNS trigger LANGUAGE plpgsql
SET search_path=pg_catalog AS $$
BEGIN
    IF EXISTS (SELECT 1 FROM b4projects.jobs WHERE org_id=NEW.org_id AND owner_id=NEW.owner_id
               AND project_id=NEW.project_id) THEN
        RAISE EXCEPTION 'project identifier reserved for cleanup' USING ERRCODE='23505';
    END IF;
    RETURN NULL;
END;
$$;
CREATE TRIGGER reserve_cleanup_id AFTER INSERT ON b4projects.projects
    FOR EACH ROW EXECUTE FUNCTION b4projects.reserve_cleanup_id();
COMMIT;
