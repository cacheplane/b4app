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

-- Stored totals per owner. An object counts once in each project across all
-- of that project's revisions, so rollbacks are free and copies are not.
CREATE TABLE b4projects.objects (
    org_id uuid NOT NULL,
    owner_id uuid NOT NULL,
    project_id uuid NOT NULL,
    sha256 text NOT NULL,
    size bigint NOT NULL CHECK (size >= 0),
    PRIMARY KEY (org_id, owner_id, project_id, sha256),
    FOREIGN KEY (org_id, owner_id, project_id) REFERENCES b4projects.projects ON DELETE CASCADE
);
CREATE TABLE b4projects.usage (
    org_id uuid NOT NULL,
    owner_id uuid NOT NULL,
    project_count bigint NOT NULL DEFAULT 0,
    retained_bytes bigint NOT NULL DEFAULT 0,
    PRIMARY KEY (org_id, owner_id)
);
DO $$
DECLARE t text;
BEGIN
    FOREACH t IN ARRAY ARRAY['objects','usage'] LOOP
        EXECUTE format('ALTER TABLE b4projects.%I ENABLE ROW LEVEL SECURITY', t);
        EXECUTE format('ALTER TABLE b4projects.%I FORCE ROW LEVEL SECURITY', t);
        EXECUTE format('CREATE POLICY tenant_isolation ON b4projects.%I USING
            (org_id = NULLIF(current_setting(''b4hub.org_id'', true), '''')::uuid)', t);
    END LOOP;
END $$;
GRANT SELECT ON b4projects.objects, b4projects.usage TO b4hub_app;

-- Only these triggers and the recount write the totals. They count every row,
-- also when no tenant is set (an operator statement, a cascade from a deleted
-- account), because nothing schedules a recount. Their owner is subject to
-- forced row security, so each borrows the tenant of the rows it counts
-- and then puts the caller's setting back. A total that drifted low stops at
-- zero until a recount. It must never make deleting a project or account fail.
-- An owner left with nothing loses the row, so none outlives its account.
CREATE FUNCTION b4projects.record_objects() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog AS $$
DECLARE tenant CONSTANT text := COALESCE(current_setting('b4hub.org_id', true), '');
BEGIN
    PERFORM set_config('b4hub.org_id', NEW.org_id::text, true);
    INSERT INTO b4projects.objects (org_id,owner_id,project_id,sha256,size)
    SELECT NEW.org_id,NEW.owner_id,NEW.project_id,f->>'sha256',max((f->>'size')::bigint)
    FROM jsonb_array_elements(NEW.files) f GROUP BY f->>'sha256'
    ON CONFLICT DO NOTHING;
    PERFORM set_config('b4hub.org_id', tenant, true);
    RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION b4projects.record_objects() FROM PUBLIC;
CREATE TRIGGER record_objects AFTER INSERT ON b4projects.revisions
    FOR EACH ROW EXECUTE FUNCTION b4projects.record_objects();

CREATE FUNCTION b4projects.count_project() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog AS $$
DECLARE tenant CONSTANT text := COALESCE(current_setting('b4hub.org_id', true), '');
BEGIN
    IF TG_OP='INSERT' THEN
        PERFORM set_config('b4hub.org_id', NEW.org_id::text, true);
        INSERT INTO b4projects.usage AS u (org_id,owner_id,project_count)
        VALUES (NEW.org_id,NEW.owner_id,1)
        ON CONFLICT (org_id,owner_id) DO UPDATE SET project_count=u.project_count+1;
    ELSE
        PERFORM set_config('b4hub.org_id', OLD.org_id::text, true);
        UPDATE b4projects.usage SET project_count=GREATEST(0,project_count-1)
        WHERE org_id=OLD.org_id AND owner_id=OLD.owner_id;
        DELETE FROM b4projects.usage WHERE org_id=OLD.org_id AND owner_id=OLD.owner_id
            AND project_count=0 AND retained_bytes=0;
    END IF;
    PERFORM set_config('b4hub.org_id', tenant, true);
    RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION b4projects.count_project() FROM PUBLIC;
CREATE TRIGGER count_project AFTER INSERT OR DELETE ON b4projects.projects
    FOR EACH ROW EXECUTE FUNCTION b4projects.count_project();

-- Once per statement, so a save or a deletion of many objects updates the
-- owner's row once. A cascade can remove the objects of several owners.
CREATE FUNCTION b4projects.count_objects() RETURNS trigger LANGUAGE plpgsql SECURITY DEFINER
SET search_path=pg_catalog AS $$
DECLARE
    tenant CONSTANT text := COALESCE(current_setting('b4hub.org_id', true), '');
    total record;
BEGIN
    FOR total IN
        SELECT org_id,owner_id,sum(size)::bigint AS bytes FROM changed
        GROUP BY org_id,owner_id ORDER BY org_id,owner_id
    LOOP
        PERFORM set_config('b4hub.org_id', total.org_id::text, true);
        IF TG_OP='INSERT' THEN
            INSERT INTO b4projects.usage AS u (org_id,owner_id,retained_bytes)
            VALUES (total.org_id,total.owner_id,total.bytes)
            ON CONFLICT (org_id,owner_id) DO UPDATE SET
                retained_bytes=u.retained_bytes+EXCLUDED.retained_bytes;
        ELSE
            UPDATE b4projects.usage SET retained_bytes=GREATEST(0,retained_bytes-total.bytes)
            WHERE org_id=total.org_id AND owner_id=total.owner_id;
            DELETE FROM b4projects.usage WHERE org_id=total.org_id AND owner_id=total.owner_id
                AND project_count=0 AND retained_bytes=0;
        END IF;
    END LOOP;
    PERFORM set_config('b4hub.org_id', tenant, true);
    RETURN NULL;
END;
$$;
REVOKE ALL ON FUNCTION b4projects.count_objects() FROM PUBLIC;
CREATE TRIGGER count_added AFTER INSERT ON b4projects.objects
    REFERENCING NEW TABLE AS changed FOR EACH STATEMENT EXECUTE FUNCTION b4projects.count_objects();
CREATE TRIGGER count_removed AFTER DELETE ON b4projects.objects
    REFERENCING OLD TABLE AS changed FOR EACH STATEMENT EXECUTE FUNCTION b4projects.count_objects();

-- Repair for one organization, run by the schema owner with b4hub.org_id set.
-- Safe while the server runs. Returns how many owners' totals changed. Holds
-- the locks of every owner it has reached until its transaction ends. It may
-- deadlock with a concurrent operator statement or a user's account deletion.
-- If PostgreSQL ends the recount, nothing changed and it needs a retry.
CREATE FUNCTION b4projects.recount_usage() RETURNS bigint LANGUAGE plpgsql
SET search_path=pg_catalog AS $$
DECLARE
    -- Named in every statement: a superuser is not held to row security.
    tenant CONSTANT uuid := NULLIF(current_setting('b4hub.org_id', true), '')::uuid;
    who uuid;
    stored record;
    actual record;
    repaired bigint := 0;
BEGIN
    IF tenant IS NULL THEN
        RAISE EXCEPTION 'set b4hub.org_id to the organization to recount';
    END IF;
    FOR who IN
        SELECT owner_id FROM b4projects.projects WHERE org_id=tenant
        UNION SELECT owner_id FROM b4projects.usage WHERE org_id=tenant ORDER BY 1
    LOOP
        -- The order a commit uses: its project, then the owner's usage. A
        -- restored object needs the project row, which a commit may hold.
        PERFORM 1 FROM b4projects.projects WHERE org_id=tenant AND owner_id=who
        ORDER BY project_id FOR KEY SHARE;
        PERFORM pg_advisory_xact_lock(
            hashtextextended('b4projects:usage:' || tenant || ':' || who, 0));

        -- An operator's own statement takes no advisory lock, only this row as
        -- it counts. Hold the row so the totals written last cannot miss it.
        -- Another session can delete the row between the two statements.
        LOOP
            INSERT INTO b4projects.usage (org_id,owner_id) VALUES (tenant,who)
            ON CONFLICT DO NOTHING;
            SELECT project_count,retained_bytes INTO stored FROM b4projects.usage
            WHERE org_id=tenant AND owner_id=who FOR UPDATE;
            EXIT WHEN FOUND;
        END LOOP;
        -- Count one project too many until the end, so that the triggers fired
        -- below never find both totals at zero and delete the row being held.
        UPDATE b4projects.usage SET project_count=project_count+1
        WHERE org_id=tenant AND owner_id=who;

        -- Leave correct rows alone. The triggers count these changes too, but
        -- the totals written last do not build on theirs.
        DELETE FROM b4projects.objects o WHERE org_id=tenant AND owner_id=who
            AND NOT EXISTS (SELECT 1 FROM (
                SELECT project_id,f->>'sha256' AS sha256,max((f->>'size')::bigint) AS size
                FROM b4projects.revisions, jsonb_array_elements(files) f
                WHERE org_id=tenant AND owner_id=who GROUP BY project_id,f->>'sha256'
            ) kept WHERE (kept.project_id,kept.sha256,kept.size)=(o.project_id,o.sha256,o.size));
        INSERT INTO b4projects.objects (org_id,owner_id,project_id,sha256,size)
        SELECT tenant,who,project_id,f->>'sha256',max((f->>'size')::bigint)
        FROM b4projects.revisions, jsonb_array_elements(files) f
        WHERE org_id=tenant AND owner_id=who GROUP BY project_id,f->>'sha256'
        ON CONFLICT DO NOTHING;

        SELECT (SELECT count(*) FROM b4projects.projects
                WHERE org_id=tenant AND owner_id=who) AS project_count,
               (SELECT COALESCE(sum(size),0)::bigint FROM b4projects.objects
                WHERE org_id=tenant AND owner_id=who) AS retained_bytes INTO actual;
        IF actual.project_count=0 AND actual.retained_bytes=0 THEN
            DELETE FROM b4projects.usage WHERE org_id=tenant AND owner_id=who;
        ELSE
            UPDATE b4projects.usage SET
                project_count=actual.project_count,retained_bytes=actual.retained_bytes
            WHERE org_id=tenant AND owner_id=who;
        END IF;
        IF (stored.project_count,stored.retained_bytes)
            IS DISTINCT FROM (actual.project_count,actual.retained_bytes) THEN
            repaired := repaired+1;
        END IF;
    END LOOP;
    RETURN repaired;
END;
$$;
REVOKE ALL ON FUNCTION b4projects.recount_usage() FROM PUBLIC;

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
