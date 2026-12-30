#!/bin/bash
# Run as root over pinned SSH on the throwaway EC2 machine only.
set -euo pipefail
umask 077
bucket=$1
digest=$2
project=$3
account=$4
runtime=$5
builder=$6
[[ "$bucket" =~ ^b4-preview-[0-9a-f]{12}-stage$ && "$digest" =~ ^[0-9a-f]{64}$ ]]
[[ "$account" == 355069727528 && "$project" =~ ^[a-f0-9-]{36}$ ]]
test -f /run/pilot-ready
! docker inspect b4-pilot >/dev/null 2>&1 || exit 1
dir=$(mktemp -d)
trap 'rm -f "$dir/runtime.tgz"; rmdir "$dir"' EXIT
aws --region us-east-2 s3api get-object --bucket "$bucket" --key runtime.tgz \
    --expected-bucket-owner "$account" "$dir/runtime.tgz" >/dev/null
echo "$digest  $dir/runtime.tgz" | sha256sum --check --status
docker load --input "$dir/runtime.tgz" >/dev/null
[[ "$runtime" =~ ^sha256:[a-f0-9]{64}$ ]]
[[ "$builder" =~ ^sha256:[a-f0-9]{64}$ ]]
# Administrative image only. The project builder gets no socket, metadata, network or AWS keys.
docker run -d --name b4-pilot --pull never --network host --init --ulimit core=0:0 \
    --tmpfs /pilot:mode=0700,nosuid,nodev,noexec,size=8m --log-opt max-size=2m --log-opt max-file=2 \
    -v /usr/bin/docker:/usr/bin/docker:ro -v /var/run/docker.sock:/var/run/docker.sock \
    -v /var/lib/pilot-build:/var/lib/pilot-build -e TMPDIR=/var/lib/pilot-build \
    -e AWS_REGION=us-east-2 -e AWS_EC2_METADATA_V1_DISABLED=true \
    -e TEST_DIRECTORY=/pilot -e B4_HOSTED_PILOT=isolated -e "B4_HOSTED_ACCOUNT_ID=$account" \
    -e "B4_PROJECT_TEST_ID=$project" -e "B4_PREVIEW_BUCKET=${bucket%-stage}-data" \
    -e "B4_PREVIEW_BUILD_IMAGE=$builder" "$runtime" >/dev/null
docker exec b4-pilot docker version --format '{{.Client.Version}} {{.Server.Version}}'
for _ in {1..60}; do
    if docker exec b4-pilot bash hosted/actions.sh health 2>/dev/null; then exit 0; fi
    sleep 2
done
echo "Hub readiness failed" >&2
exit 1
