#!/usr/bin/env bats
# Exercise the PostgreSQL signing loop from package.sh without building or signing an app.

setup() {
  APP="$BATS_TEST_TMPDIR/Agent Workspace.app"
  POSTGRES="$APP/Contents/SharedSupport/postgres"
  mkdir -p "$POSTGRES/bin" "$BATS_TEST_TMPDIR/stubs"
  touch "$POSTGRES/bin/postgres"
  chmod +x "$POSTGRES/bin/postgres"

  # shellcheck disable=SC2016
  sed -n '/^find "\$APP\/Contents\/SharedSupport\/postgres"/,/^done$/p' \
    "$BATS_TEST_DIRNAME/../package.sh" > "$BATS_TEST_TMPDIR/sign-postgres.sh"
  [ -s "$BATS_TEST_TMPDIR/sign-postgres.sh" ]

  cat > "$BATS_TEST_TMPDIR/stubs/file" <<'SH'
#!/bin/sh
echo "$1: Mach-O 64-bit executable arm64"
SH
  cat > "$BATS_TEST_TMPDIR/stubs/codesign" <<'SH'
#!/bin/sh
if [ -n "${STUB_CODESIGN_OUTPUT:-}" ]; then
  printf '%s\n' "$STUB_CODESIGN_OUTPUT" >&2
fi
exit "${STUB_CODESIGN_EXIT:-0}"
SH
  chmod +x "$BATS_TEST_TMPDIR/stubs/file" "$BATS_TEST_TMPDIR/stubs/codesign"
}

@test "PostgreSQL signing failure aborts packaging" {
  run env APP="$APP" IDENTITY=- OPTIONS= STUB_CODESIGN_EXIT=23 \
    STUB_CODESIGN_OUTPUT="simulated signing failure" \
    PATH="$BATS_TEST_TMPDIR/stubs:$PATH" /bin/sh -eu "$BATS_TEST_TMPDIR/sign-postgres.sh"
  [ "$status" -ne 0 ]
  [[ "$output" == *"simulated signing failure"* ]]
}

@test "successful PostgreSQL signing hides only replacement noise" {
  env APP="$APP" IDENTITY=- OPTIONS= STUB_CODESIGN_OUTPUT="replacing existing signature" \
    PATH="$BATS_TEST_TMPDIR/stubs:$PATH" /bin/sh -eu "$BATS_TEST_TMPDIR/sign-postgres.sh" \
    > "$BATS_TEST_TMPDIR/output"
  [ ! -s "$BATS_TEST_TMPDIR/output" ]
}

@test "silent successful PostgreSQL signing stays silent" {
  env APP="$APP" IDENTITY=- OPTIONS= \
    PATH="$BATS_TEST_TMPDIR/stubs:$PATH" /bin/sh -eu "$BATS_TEST_TMPDIR/sign-postgres.sh" \
    > "$BATS_TEST_TMPDIR/output"
  [ ! -s "$BATS_TEST_TMPDIR/output" ]
}
