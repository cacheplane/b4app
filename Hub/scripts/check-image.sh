#!/bin/sh
# Hub/scripts/check-image.sh <image>: asserts the runtime image's contract (D-070).
# libssl3 is on the image only as a dependency of curl; the check is that the hub does not link it.
# Running `b4hub --version` and requiring glibc in the ldd output keeps a stub or a static
# placeholder binary from passing.
set -eu
img="$1"
docker run --rm --entrypoint /bin/sh "$img" -c '
  fail() { echo "image contract: $1" >&2; exit 1; }
  test -s /usr/share/doc/b4hub/copyright || fail "/usr/share/doc/b4hub/copyright is missing, empty or unreadable"
  test -s /etc/ssl/certs/rds-global-bundle.pem || fail "the RDS CA bundle is missing or empty"
  test "$(id -u)" = 10001 || fail "the user is not 10001"
  test -x /usr/local/bin/b4hub || fail "/usr/local/bin/b4hub is not executable"
  /usr/local/bin/b4hub --version | grep -q "^b4hub " || fail "b4hub --version did not answer"
  ldd /usr/local/bin/b4hub | grep -q libc.so || fail "b4hub does not link glibc"
  ! ldd /usr/local/bin/b4hub | grep -q libssl || fail "b4hub links libssl"
  grep -c "BEGIN CERTIFICATE" /etc/ssl/certs/rds-global-bundle.pem | awk "{exit !(\$1 > 50)}" ||
    fail "the RDS CA bundle holds 50 certificates or fewer"
'
docker inspect "$img" --format '{{json .Config.Entrypoint}} {{json .Config.Cmd}}' \
  | grep -qx '\["/usr/local/bin/b4hub"\] \["serve"\]' ||
  { echo "image contract: the entrypoint and command are not b4hub serve" >&2; exit 1; }
