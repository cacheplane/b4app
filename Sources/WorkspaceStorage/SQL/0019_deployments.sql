-- Each account has its own database. No change-log triggers or archive rows.
-- The Keychain holds the values. A workspace selects one credential version.
CREATE TABLE "deploymentProfiles" (
  "workspaceID" uuid PRIMARY KEY,
  "credentialVersion" uuid NOT NULL
);

-- One operation follows a reviewed plan through submission and observation.
-- Derive the primary key and compare-and-swap version from the durable record.
CREATE TABLE "deployments" (
  "record" jsonb NOT NULL,
  "reserved" boolean NOT NULL,
  "id" uuid GENERATED ALWAYS AS (("record" #>> '{receipt,id}')::uuid) STORED PRIMARY KEY,
  "version" bigint GENERATED ALWAYS AS (("record" ->> 'version')::bigint) STORED NOT NULL,
  CHECK ("version" >= 0),
  CHECK ("record" #>> '{receipt,workspaceID}' IS NOT NULL AND "record" #>> '{receipt,name}' IS NOT NULL)
);

-- Reviews may coexist. The transition to submitting must win this reservation
-- in the same transaction that records intent, including across coordinators.
CREATE UNIQUE INDEX "deploymentDestination" ON "deployments"
  ((("record" #>> '{receipt,workspaceID}')::uuid), lower("record" #>> '{receipt,name}')) WHERE "reserved";
