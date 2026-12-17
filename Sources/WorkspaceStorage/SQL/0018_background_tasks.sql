-- Background tasks: the long-running things a turn leaves behind (a dev server, a watched command, a
-- sub-agent's shell), one row per task. Only the owning Mac writes the table, so none of its columns is
-- clocked (the function's `ELSE` list stays empty for it); a change logs whole on insert and per column
-- on update, and goes to the hub whole. `turnId` and `displayItemId` carry no foreign key: a history
-- reload rewrites a thread's items and the task outlives them. A thread's delete removes its tasks.
CREATE TABLE "backgroundTasks" (
  "id" text PRIMARY KEY,
  "threadId" text NOT NULL REFERENCES "threads" ("id") ON DELETE CASCADE,
  "turnId" text,
  "displayItemId" text,
  "parentTaskId" text,
  "runtime" text NOT NULL,
  "kind" text NOT NULL,
  "nativeId" text NOT NULL,
  "stopHandle" text,
  "status" text NOT NULL,
  "endReason" text,
  "title" text NOT NULL DEFAULT '',
  "details" jsonb NOT NULL DEFAULT '{}',
  "stopRequestedAt" text,
  "startedAt" text NOT NULL,
  "endedAt" text,
  "updatedAt" text NOT NULL,
  UNIQUE ("threadId", "nativeId")
);
CREATE INDEX "backgroundTasksByThread" ON "backgroundTasks" ("threadId");
CREATE TRIGGER "backgroundTasksChanges" AFTER INSERT OR UPDATE OR DELETE ON "backgroundTasks"
  FOR EACH ROW EXECUTE FUNCTION b4app_record_change('id');

-- When the owner last looked at the thread's tasks; the phone may write it, so it is clocked.
ALTER TABLE "threads" ADD COLUMN "tasksSeenAt" text;

-- The 0015 trigger function again, with `tasksSeenAt` appended to the `threads` clocked list; nothing
-- else changes. The lists must equal SyncColumns.clocked in WorkspaceProtocol; a test reads them back.
CREATE OR REPLACE FUNCTION b4app_record_change() RETURNS trigger LANGUAGE plpgsql AS $$
DECLARE
  device text := coalesce(nullif(current_setting('b4app.device_id', true), ''), 'local');
  wall bigint := (extract(epoch from clock_timestamp()) * 1000)::bigint;
  stamp text := coalesce(
    nullif(current_setting('b4app.hlc', true), ''), lpad(to_hex(wall), 12, '0') || '-0000-' || device);
  key text := TG_ARGV[0];
  clocked text[] := CASE TG_TABLE_NAME
    WHEN 'threads' THEN ARRAY[
      'title', 'pinned', 'archived', 'readTurnId', 'environmentId', 'userDeletedAt', 'model', 'permission',
      'tasksSeenAt']
    WHEN 'environments' THEN ARRAY['name']
    WHEN 'drafts' THEN ARRAY['threadId', 'text', 'updatedAt']
    WHEN 'viewSettings' THEN ARRAY['id', 'arrangement', 'quietThreads', 'showArchived', 'updatedAt', 'density']
    ELSE ARRAY[]::text[]
  END;
  newj jsonb;
  oldj jsonb;
  k text;
  v jsonb;
BEGIN
  IF coalesce(current_setting('b4app.replaying', true), '') = 'on' THEN
    IF TG_OP = 'DELETE' THEN RETURN OLD; ELSE RETURN NEW; END IF;
  END IF;
  IF TG_OP = 'INSERT' THEN
    newj := to_jsonb(NEW);
    IF TG_TABLE_NAME = 'viewSettings' THEN newj := jsonb_strip_nulls(newj); END IF;
    INSERT INTO "changes" ("deviceId", "wall", "table", "rowId", "op", "value", "hlc")
      VALUES (device, wall, TG_TABLE_NAME, newj ->> key, 'insert', newj, stamp);
    FOREACH k IN ARRAY clocked LOOP
      CONTINUE WHEN TG_TABLE_NAME = 'viewSettings' AND NOT newj ? k;
      INSERT INTO "columnClocks" ("table", "rowId", "column", "hlc")
        VALUES (TG_TABLE_NAME, newj ->> key, k, stamp)
        ON CONFLICT ("table", "rowId", "column") DO UPDATE SET "hlc" = EXCLUDED."hlc"
        WHERE "columnClocks"."hlc" COLLATE "C" < EXCLUDED."hlc" COLLATE "C";
    END LOOP;
    RETURN NEW;
  ELSIF TG_OP = 'UPDATE' THEN
    newj := to_jsonb(NEW);
    oldj := to_jsonb(OLD);
    FOR k, v IN SELECT * FROM jsonb_each(newj) LOOP
      IF oldj -> k IS DISTINCT FROM v THEN
        INSERT INTO "changes" ("deviceId", "wall", "table", "rowId", "op", "column", "value", "hlc")
          VALUES (device, wall, TG_TABLE_NAME, newj ->> key, 'update', k, v, stamp);
        IF k = ANY (clocked) THEN
          INSERT INTO "columnClocks" ("table", "rowId", "column", "hlc")
            VALUES (TG_TABLE_NAME, newj ->> key, k, stamp)
            ON CONFLICT ("table", "rowId", "column") DO UPDATE SET "hlc" = EXCLUDED."hlc"
            WHERE "columnClocks"."hlc" COLLATE "C" < EXCLUDED."hlc" COLLATE "C";
        END IF;
      END IF;
    END LOOP;
    RETURN NEW;
  ELSE
    oldj := to_jsonb(OLD);
    INSERT INTO "changes" ("deviceId", "wall", "table", "rowId", "op", "hlc")
      VALUES (device, wall, TG_TABLE_NAME, oldj ->> key, 'delete', stamp);
    RETURN OLD;
  END IF;
END
$$;
