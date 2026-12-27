#!/usr/bin/env bash
# Dedicated Linux CI runner. Keep the same official major version on either registry.
set -euo pipefail
image=public.ecr.aws/docker/library/postgres:17
if ! docker pull "$image"; then
  echo "::warning::Could not pull PostgreSQL from ECR Public. Trying Docker Hub."
  image=docker.io/library/postgres:17
  docker pull "$image"
fi

docker run --pull=never --detach --rm --name b4-ci-postgres \
  -e POSTGRES_PASSWORD=postgres -p 127.0.0.1:5432:5432 "$image"
# The entrypoint's temporary setup server listens on a Unix socket. Wait for TCP.
for ((i=0; i<50; i++)); do
  if docker exec b4-ci-postgres pg_isready -h 127.0.0.1 -U postgres; then
    exit 0
  fi
  sleep 1
done
echo "::error::PostgreSQL did not accept TCP connections" >&2
exit 1
