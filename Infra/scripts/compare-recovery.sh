#!/usr/bin/env bash
# Run inside the non-serving PostgreSQL client with its existing PG* settings.
# Keep all rows and per-tenant values inside the process, even on error.
set +x
set -euo pipefail
export PGCONNECT_TIMEOUT=8 PGOPTIONS='-c default_transaction_read_only=on -c statement_timeout=30000 -c lock_timeout=2000'
stage=connect
fail() { echo "CHECK_FAILED $stage"; exit 1; }
trap fail ERR
[[ -n ${PGHOST:-} && -n ${SCRATCH:-} && "$SCRATCH" != "$PGHOST" ]] || fail
[[ ${PGSSLMODE:-} == require || ${PGSSLMODE:-} == verify-full ]] || fail
case "${1:-}" in
  test) version=26; floor=2 ;;
  prod-before-0026) version=25; floor=1 ;;
  prod-after-0026) version=26; floor=1 ;;
  *) fail ;;
esac
query() {
  psql -X -w -qAt -h "$1" -d b4hub -v ON_ERROR_STOP=1 -v org="${2:-}" -v cutoff="${3:-0}" 2>/dev/null
}
for host in "$SCRATCH" "$PGHOST"; do
  stage=schema
  result=$(query "$host" <<'SQL'
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL ROLE b4hub_owner;
SET LOCAL lock_timeout = '2s';
SET LOCAL statement_timeout = '5s';
WITH ledger AS (
  SELECT min(version) AS first, max(version) AS last,
         count(*) AS n, bool_and(success) AS success,
         count(*) FILTER (WHERE version = 25 AND success AND
            encode(checksum,'hex') = '6cb018349135d00a165e440a9f748d0c5bb03f6a046a4fd5aa35cbcb8abbdba4235851f153969b3ed360511bd869bbd2') = 1 AS previous,
         count(*) FILTER (WHERE version = 26 AND success AND
            encode(checksum,'hex') = 'c945258411d42d087e640205412f8fca264a92e4e13a6a4df5faf8473c8f4769d6f4db36aa101612071a8e97a3da1772') = 1 AS matched
  FROM public._sqlx_migrations
), columns_seen AS (
  SELECT count(*) AS found,
         count(*) FILTER (WHERE atttypid = 'uuid'::regtype AND
           CASE WHEN attname = 'revision' THEN attnotnull AND atthasdef ELSE NOT attnotnull END) AS valid
  FROM pg_catalog.pg_attribute
  WHERE NOT attisdropped AND (
       (attrelid = 'public.devices'::regclass AND attname = 'revision')
    OR (attrelid = 'public.enrollment_codes'::regclass AND attname IN ('pairing_id','redeemed_device_id')))
), trigger_seen AS (
  SELECT count(*) AS found, count(*) FILTER (
    WHERE tgenabled IN ('O','A') AND tgtype = 5
      AND tgfoid = to_regprocedure('public.renew_device_revision()')) AS valid
  FROM pg_catalog.pg_trigger
  WHERE tgrelid = 'public.device_tokens'::regclass AND tgname = 'device_revision'
)
SELECT CASE
    WHEN l.first = 1 AND l.success AND l.previous AND l.n = 25 AND l.last = 25 AND c.found = 0 AND t.found = 0 THEN 25
    WHEN l.first = 1 AND l.success AND l.previous AND l.n = 26 AND l.last = 26 AND l.matched AND c.valid = 3 AND t.valid = 1 THEN 26
    ELSE NULL
  END AS schema_gate,
  (SELECT (value->>'minClientProtocol')::integer FROM public.hub_settings WHERE key = 'client_protocol') AS protocol_floor
FROM ledger l CROSS JOIN columns_seen c CROSS JOIN trigger_seen t;
ROLLBACK;
SQL
) || fail
  [[ "$result" = "$version|$floor" ]] || fail
  stage=tenants
  orgs=$(query "$host" <<'SQL'
BEGIN READ ONLY;
SET LOCAL ROLE b4hub_owner;
SELECT count(*) FROM public.changes;
SELECT id FROM public.orgs ORDER BY id;
ROLLBACK;
SQL
) || fail
  [[ "${orgs%%$'\n'*}" = "0" && "$orgs" = *$'\n'* ]] || fail
  if [[ "$host" = "$SCRATCH" ]]; then
    ids="${orgs#*$'\n'}"
  else
    [[ "$ids" = "${orgs#*$'\n'}" ]] || fail
  fi
done
fingerprint() {
  query "$@" <<'SQL'
BEGIN ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL ROLE b4hub_owner;
SET LOCAL b4hub.org_id = :'org';
SELECT coalesce(max(hub_seq),0), count(*),
       md5(coalesce(string_agg(md5(jsonb_build_array(org_id,hub_seq,device_id,
       device_seq,user_id,wall,"table",row_id,op,"column",value)::text),
       '' ORDER BY hub_seq), '')), count(*) FILTER (WHERE org_id <> :'org'::uuid)
FROM public.changes WHERE hub_seq <= :cutoff;
ROLLBACK;
SQL
}
total=0
tenants=0
while IFS= read -r id; do
  stage=restored
  [[ "$id" =~ ^[a-f0-9-]{36}$ ]] || fail
  restored=$(fingerprint "$SCRATCH" "$id" 9223372036854775807) || fail
  [[ "$restored" =~ ^([0-9]+)\|([0-9]+)\|[0-9a-f]{32}\|0$ ]] || fail
  cutoff=${BASH_REMATCH[1]}
  count=${BASH_REMATCH[2]}
  stage=live
  reference=$(fingerprint "$PGHOST" "$id" "$cutoff") || fail
  stage=compare
  [[ "$reference" = "$restored" ]] || fail
  total=$((total+count))
  tenants=$((tenants+1))
done <<< "$ids"
[[ "$total" -gt 0 && "$tenants" -gt 0 ]] || fail
echo "CHECK_PASSED tenants=$tenants changes=$total migration=$version floor=$floor"
