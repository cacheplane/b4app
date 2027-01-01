#!/bin/bash
# Build locally. Only the locked Linux runtime and offline builder are transferred.
set -euo pipefail
umask 077
cd "$(dirname "$0")/../.."
out=${1:?Private artifact directory}
[[ "$out" == /* && "$(stat -f '%Lp' "$out")" == 700 && ! -e "$out/runtime.tgz" ]]
if [[ $# -gt 2 ]]; then
    [[ $# == 3 && "$2" == --beta && "$3" == /* && -d "$3" && ! -L "$3" ]]
fi
ctx=$(mktemp -d)
trap 'rm -rf "$ctx"' EXIT
git archive HEAD Hub/{Cargo.toml,Cargo.lock,crates} Preview/{hub,example} | tar -x -C "$ctx"
mkdir -p "$ctx/Preview/"{build,hosted}
cp LICENSE "$ctx/"
cp Preview/{package.json,package-lock.json,*.mjs} "$ctx/Preview/"
cp Preview/build/*.mjs "$ctx/Preview/build/"
cp Preview/hosted/{Dockerfile,Caddyfile,start.sh,actions.sh,instance.mjs,provider*.mjs,recovery*.mjs} "$ctx/Preview/hosted/"
if [[ "${2:-}" == --beta || "${2:-}" == --shared-web ]]; then
    cp Preview/hub/src/*.rs "$ctx/Preview/hub/src/"
    mkdir -p "$ctx/Preview/hub/src/registry"
    cp Preview/hub/src/registry/*.rs "$ctx/Preview/hub/src/registry/"
    cp Preview/hosted/{Beta.Caddyfile,beta-web.sh,supervisor.mjs,project-policy.mjs} "$ctx/Preview/hosted/"
fi
export DOCKER_CONFIG="$ctx/empty"
mkdir "$DOCKER_CONFIG"
export DOCKER_HOST="unix://${B4_PREVIEW_DOCKER_SOCKET:-/var/run/docker.sock}"
if [[ "${2:-}" == --shared-web ]]; then
    [[ ! -e "$out/shared-web.id" ]]
    cp Preview/hosted/{Shared.Caddyfile,shared-web.sh} "$ctx/Preview/hosted/"
    docker build --platform linux/arm64 --target shared-web --iidfile "$ctx/shared-web.id" -f "$ctx/Preview/hosted/Dockerfile" "$ctx"
    web=$(cat "$ctx/shared-web.id")
    [[ "$web" =~ ^sha256:[0-9a-f]{64}$ ]]
    [[ "$(docker image inspect --format '{{.Architecture}} {{.Config.User}}' "$web")" == 'arm64 10001:10001' ]]
    mv "$ctx/shared-web.id" "$out/shared-web.id"
    exit 0
fi
builder=$(node Preview/build/image.mjs "${3:-$ctx/Preview/example/project}")
docker build --platform linux/arm64 --iidfile "$ctx/runtime.id" -f "$ctx/Preview/hosted/Dockerfile" "$ctx"
runtime=$(cat "$ctx/runtime.id")
for image in "$builder" "$runtime";do
    [[ "$image" =~ ^sha256:[0-9a-f]{64}$ ]]
    [[ "$(docker image inspect --format '{{.Architecture}}' "$image")" == arm64 ]]
done
docker image save "$runtime" "$builder" | gzip -1 >"$ctx/runtime.tgz"
printf '%s %s\n' "$runtime" "$builder" >"$out/images"
mv "$ctx/runtime.tgz" "$out/runtime.tgz"
