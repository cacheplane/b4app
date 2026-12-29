-- Once only, on the previous local pilot schema with the companion stopped.
-- Existing bindings and pending intents keep their initial writer generation.
BEGIN;
ALTER TABLE b4projects.projects
    ADD COLUMN writer_generation bigint NOT NULL DEFAULT 0 CHECK (writer_generation BETWEEN 0 AND generation),
    ADD COLUMN writer_released boolean NOT NULL DEFAULT false
        CHECK (NOT writer_released OR (paused AND NOT preview AND preview_state='disabled'));
ALTER TABLE b4projects.receipts
    ADD COLUMN handoff text CHECK (handoff IN ('release','claim')),
    ADD COLUMN actor_id uuid,
    ADD COLUMN actor_revision uuid,
    ADD COLUMN actor_token uuid,
    ADD CHECK ((handoff IS NULL AND actor_id IS NULL AND actor_revision IS NULL AND actor_token IS NULL)
        OR (handoff IS NOT NULL AND actor_id IS NOT NULL AND actor_revision IS NOT NULL
            AND actor_token IS NOT NULL AND preview IS NULL AND preview_state='disabled'));
GRANT UPDATE (writer_id, writer_revision, writer_token, writer_generation, writer_released)
    ON b4projects.projects TO b4hub_app;
COMMIT;
