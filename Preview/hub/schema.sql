-- Optional pilot. Apply once as database owner after the normal Hub migration 0026.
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
    PRIMARY KEY (org_id, owner_id, project_id, generation),
    FOREIGN KEY (org_id, owner_id, project_id, generation) REFERENCES b4projects.revisions ON DELETE CASCADE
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
JOIN public.devices d ON d.id = p.writer_id AND d.org_id = p.org_id AND d.user_id = p.owner_id
JOIN public.device_tokens t ON t.id = p.writer_token AND t.org_id = d.org_id AND t.device_id = d.id
WHERE j.org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid
  AND p.preview AND d.platform = 'macos' AND d.revoked_at IS NULL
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
COMMIT;
