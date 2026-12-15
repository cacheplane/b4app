-- Background tasks: the terminals, agents and watches a runtime started in a thread, as the Mac keeps
-- them in its own `backgroundTasks` table, so the phone can list them. Only the Mac writes the table
-- (no column of it is phone-writable); the phone's one write is `threads.tasksSeenAt`, added here,
-- which merges by clock. Like every synced table it has `deleted_at` (D-089) and is tenant-private
-- under row-level security.
--
-- The push ledger now keys a third kind, `task`, beside `request` and `turn`: a failed or lost task
-- notifies under the key `task:<id>`.
CREATE TABLE "backgroundTasks" (
    "id" text NOT NULL,
    "threadId" text, "turnId" text, "displayItemId" text, "parentTaskId" text,
    "runtime" text, "kind" text, "nativeId" text, "stopHandle" text,
    "status" text, "endReason" text, "title" text, "details" jsonb,
    "stopRequestedAt" text, "startedAt" text, "endedAt" text, "updatedAt" text,
    org_id          uuid NOT NULL REFERENCES orgs (id),
    user_id         uuid NOT NULL REFERENCES users (id),
    device_id       uuid NOT NULL REFERENCES devices (id),
    owner_device_id uuid NOT NULL REFERENCES devices (id),
    deleted_at      timestamptz,
    PRIMARY KEY (org_id, "id")
);
CREATE INDEX "backgroundTasks_by_user" ON "backgroundTasks" (org_id, user_id);
CREATE INDEX "backgroundTasks_by_thread" ON "backgroundTasks" (org_id, user_id, "threadId");
ALTER TABLE "backgroundTasks" ENABLE ROW LEVEL SECURITY;
ALTER TABLE "backgroundTasks" FORCE ROW LEVEL SECURITY;
CREATE POLICY tenant_isolation ON "backgroundTasks"
    USING (org_id = NULLIF(current_setting('b4hub.org_id', true), '')::uuid);
ALTER TABLE "threads" ADD COLUMN "tasksSeenAt" text;
ALTER TABLE notifications_sent DROP CONSTRAINT notifications_sent_kind_check;
ALTER TABLE notifications_sent ADD CONSTRAINT notifications_sent_kind_check
    CHECK (kind IN ('request', 'turn', 'task'));
