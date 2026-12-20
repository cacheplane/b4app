#!/usr/bin/env bats

setup() {
  script="$BATS_TEST_DIRNAME/../compare-recovery.sh"
  export PGHOST=live SCRATCH=restored PGSSLMODE=require
  export PATH="$BATS_TEST_TMPDIR:$PATH"
  cat > "$BATS_TEST_TMPDIR/psql" <<'STUB'
#!/bin/bash
set -eu
[[ "$PGOPTIONS" == *default_transaction_read_only=on* ]]
host="$5"
sql="$(cat)"
[[ "$sql" == *"READ ONLY;"* && "$sql" == *"SET LOCAL ROLE b4hub_owner;"* && "$sql" == *"ROLLBACK;"* ]]
case "$sql" in
  *"_sqlx_migrations"*) echo "${SCHEMA:-26|2}" ;;
  *"public.orgs"*)
    echo 0
    echo aaaaaaaa-aaaa-aaaa-aaaa-aaaaaaaaaaaa
    if [[ "$host" == live && -n ${OTHER_ORG:-} ]]; then
      echo bbbbbbbb-bbbb-bbbb-bbbb-bbbbbbbbbbbb
    fi ;;
  *"SET LOCAL b4hub.org_id"*)
    digest=aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa
    if [[ "$host" == live ]]; then
      [[ "$*" == *"cutoff=8"* ]]
      digest="${LIVE_DIGEST:-$digest}"
    fi
    echo "8|2|$digest|0" ;;
  *) exit 1 ;;
esac
STUB
  chmod +x "$BATS_TEST_TMPDIR/psql"
}

@test "a comparison uses distinct hosts and requires TLS" {
  SCRATCH=live run bash "$script" test
  [ "$status" -ne 0 ]
  PGSSLMODE=disable run bash "$script" test
  [ "$status" -ne 0 ]
}

@test "check the live prefix through the restored high-water mark and report aggregates" {
  run bash "$script" test
  [ "$status" -eq 0 ]
  [ "$output" = "CHECK_PASSED tenants=1 changes=2 migration=26 floor=2" ]
}

@test "production keeps floor one on both sides of migration 0026" {
  SCHEMA='25|1' run bash "$script" prod-before-0026
  [ "$status" -eq 0 ]
  SCHEMA='26|1' run bash "$script" prod-after-0026
  [ "$status" -eq 0 ]
  run bash "$script" prod-after-0026
  [ "$status" -ne 0 ]
  [ "$output" = "CHECK_FAILED schema" ]
}

@test "equal counts with different content fail without logging the tenant or digest" {
  LIVE_DIGEST=cccccccccccccccccccccccccccccccc run bash "$script" test
  [ "$status" -ne 0 ]
  [ "$output" = "CHECK_FAILED compare" ]
}

@test "missing tenant fails before comparing events" {
  OTHER_ORG=1 run bash "$script" test
  [ "$status" -ne 0 ]
  [ "$output" = "CHECK_FAILED tenants" ]
}
