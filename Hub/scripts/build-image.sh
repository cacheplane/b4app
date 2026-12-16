#!/usr/bin/env bash
# Hub/scripts/build-image.sh [--platform linux/amd64|linux/arm64] [--tag <name>] [--check]
# Builds the hub image for one platform into the local Docker image store, from any machine: the
# Dockerfile compiles natively for the build machine and cross-compiles for the other
# architecture, so an Apple-silicon Mac builds the hosted hubs' linux/amd64 image without running
# rustc under emulation (D-312). Nothing is pushed.
#
# --check then runs the image contract (check-image.sh) and the production Compose smoke test
# (deploy/compose/test.sh, which answers /readyz against PostgreSQL); a foreign-architecture image
# runs under Docker's emulation there, which is slow to start but enough to answer a request.
# Defaults: --platform linux/amd64, --tag b4hub:local-<arch>.
set -euo pipefail

platform=linux/amd64
tag=""
check=false
while [ $# -gt 0 ]; do
  case "$1" in
    --platform) platform="${2:?--platform needs a value}"; shift 2 ;;
    --tag) tag="${2:?--tag needs a value}"; shift 2 ;;
    --check) check=true; shift ;;
    -h | --help) sed -n '2,11p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "unknown argument: $1" >&2; exit 2 ;;
  esac
done
case "$platform" in
  linux/amd64 | linux/arm64) ;;
  *) echo "unsupported platform: $platform (linux/amd64 or linux/arm64)" >&2; exit 2 ;;
esac
tag="${tag:-b4hub:local-${platform#linux/}}"
hub="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

docker buildx build --platform "$platform" --load --tag "$tag" "$hub"
echo "built $tag ($platform)"

if [ "$check" = true ]; then
  "$hub/scripts/check-image.sh" "$tag"
  echo "image contract: ok"
  "$hub/deploy/compose/test.sh" "$tag"
fi
