#!/bin/bash
# Run as root over pinned SSH on the throwaway EC2 machine only.
set -euo pipefail
umask 077
bucket=$1
digest=$2
account=355069727528
runtime=$3
builder=$4
[[ "$bucket" =~ ^b4-preview-[0-9a-f]{12}-stage$ && "$digest" =~ ^[0-9a-f]{64}$ ]]

test -f /run/pilot-ready
for name in b4-beta-web b4-beta-worker; do
    if docker container inspect "$name" >/dev/null 2>&1; then exit 1; fi
done
dir=$(mktemp -d)
trap 'rm -f "$dir/runtime.tgz"; rmdir "$dir"' EXIT
aws --region us-east-2 s3api get-object --bucket "$bucket" --key runtime.tgz \
    --expected-bucket-owner "$account" "$dir/runtime.tgz" >/dev/null
echo "$digest  $dir/runtime.tgz" | sha256sum --check --status
docker load --input "$dir/runtime.tgz" >/dev/null
[[ "$runtime" =~ ^sha256:[a-f0-9]{64}$ ]]
[[ "$builder" =~ ^sha256:[a-f0-9]{64}$ ]]
docker tag "$runtime" b4-preview:beta
docker tag "$builder" b4-preview:builder
install -d -m700 /run/b4beta
