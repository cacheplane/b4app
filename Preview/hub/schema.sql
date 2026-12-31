-- Optional pilot. Apply once as database owner after the normal Hub migration 0029 or later.
-- Never applied by the Hub image, never inserted into public._sqlx_migrations.
BEGIN;
CREATE SCHEMA b4projects;
REVOKE ALL ON SCHEMA b4projects FROM PUBLIC;

-- The first save or pause binds a project to one registration. A release
-- retains that FK until a claim moves it to the new writer. Only deleting the
-- currently bound device cascades through this project's metadata.
CREATE TABLE b4projects.projects (
    org_id uuid NOT NULL,
    owner_id uuid NOT NULL,
    project_id uuid NOT NULL,
    writer_id uuid NOT NULL REFERENCES public.devices(id) ON DELETE CASCADE,
    writer_revision uuid NOT NULL,
    writer_token uuid NOT NULL,
    generation bigint NOT NULL CHECK (generation > 0),
    tree_sha256 text NOT NULL,
    paused boolean NOT NULL,
    preview boolean NOT NULL,
    preview_state text NOT NULL CHECK (preview_state IN
        ('disabled','queued','building','submitting','unconfirmed','failed','ready','superseded','removing','removed')),
    writer_generation bigint NOT NULL DEFAULT 0 CHECK (writer_generation BETWEEN 0 AND generation),
    writer_released boolean NOT NULL DEFAULT false
        CHECK (NOT writer_released OR (paused AND NOT preview AND preview_state='disabled')),
    PRIMARY KEY (org_id, owner_id, project_id)
);

CREATE TABLE b4projects.revisions (
    org_id uuid NOT NULL,
    owner_id uuid NOT NULL,
    project_id uuid NOT NULL,
    generation bigint NOT NULL,
    request_id uuid NOT NULL,
    tree_sha256 text NOT NULL,
    files jsonb NOT NULL CHECK (jsonb_typeof(files) = 'array'),
    created_at timestamptz NOT NULL DEFAULT now(),
    PRIMARY KEY (org_id, owner_id, project_id, generation),
    FOREIGN KEY (org_id, owner_id, project_id) REFERENCES b4projects.projects ON DELETE CASCADE
);

-- All operations share one request ID namespace. Handoffs must be replayable
-- by their caller even after the binding changed. Store row IDs, never secrets.
CREATE TABLE b4projects.receipts (
    org_id uuid NOT NULL,
    owner_id uuid NOT NULL,
    project_id uuid NOT NULL,
    request_id uuid NOT NULL,
    base_generation bigint NOT NULL,
    tree_sha256 text NOT NULL,
    preview boolean, -- NULL marks a pause or handoff. False marks a backup.
    generation bigint NOT NULL,
    preview_state text NOT NULL,
    handoff text CHECK (handoff IN ('release','claim')),
    actor_id uuid,
    actor_revision uuid,
    actor_token uuid,
    CHECK ((handoff IS NULL AND actor_id IS NULL AND actor_revision IS NULL AND actor_token IS NULL)
        OR (handoff IS NOT NULL AND actor_id IS NOT NULL AND actor_revision IS NOT NULL
            AND actor_token IS NOT NULL AND preview IS NULL AND preview_state='disabled')),
    PRIMARY KEY (org_id, owner_id, project_id, request_id),
    FOREIGN KEY (org_id, owner_id, project_id, generation) REFERENCES b4projects.revisions ON DELETE CASCADE
);

CREATE TABLE b4projects.jobs (
    org_id uuid NOT NULL,
    owner_id uuid NOT NULL,
    project_id uuid NOT NULL,
    generation bigint NOT NULL,
    state text NOT NULL DEFAULT 'queued' CHECK (state IN
        ('queued','building','submitting','unconfirmed','failed','ready','superseded','removing','removed')),
    receipt jsonb NOT NULL DEFAULT '{}' CHECK (jsonb_typeof(receipt) = 'object'),
    created_at timestamptz NOT NULL DEFAULT now(),
    updated_at timestamptz NOT NULL DEFAULT now(),
    -- Only this pointer follows account deletion. Keep undrained attempts.
    source_generation bigint CHECK (source_generation=generation),
    PRIMARY KEY (org_id, owner_id, project_id, generation),
    FOREIGN KEY (org_id,owner_id,project_id,source_generation)
        REFERENCES b4projects.revisions ON DELETE SET NULL (source_generation)
);
CREATE UNIQUE INDEX one_queued ON b4projects.jobs (org_id, owner_id, project_id) WHERE state = 'queued';

DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['projects','revisions','receipts','jobs'] LOOP
        EXECUTE format('ALTER TABLE b4projects.%I ENABLE ROW LEVEL SECURITY', t);
        EXECUTE format('ALTER TABLE b4projects.%I FORCE ROW LEVEL SECURITY', t);
        EXECUTE format('CREATE POLICY tenant_isolation ON b4projects.%I USING
            (org_id = NULLIF(current_setting(''b4hub.org_id'', true), '''')::uuid)', t);
    END LOOP;
END $$;

-- No token data crosses into the worker. Enforce tenant context explicitly
-- even if the view is provisioned by a role which bypasses row-level security.
CREATE VIEW b4projects.authorized_jobs WITH (security_barrier = true) AS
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

GRANT USAGE ON SCHEMA b4projects TO b4hub_app;
GRANT SELECT, INSERT ON b4projects.revisions, b4projects.receipts TO b4hub_app;
GRANT SELECT, INSERT, UPDATE (generation, tree_sha256, preview, preview_state, paused,
                              writer_id, writer_revision, writer_token, writer_generation, writer_released)
    ON b4projects.projects TO b4hub_app;
GRANT SELECT (org_id, owner_id, project_id, generation, state),
    INSERT (org_id, owner_id, project_id, generation), UPDATE (state, updated_at)
    ON b4projects.jobs TO b4hub_app;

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
