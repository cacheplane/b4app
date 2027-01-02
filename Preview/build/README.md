# Isolated B4 build for an approved preview project

Use a dedicated Linux Docker engine and Node 24 on the preview worker host.
This is a single-operator pilot. Docker access is privileged. Keep this host
separate from the Hub and production workloads. The trusted host process
controls the engine. Never grant an engine socket to a build container.
Use Docker 27 or later with CPU, memory and PID controllers and the default
seccomp profile. The client must be in /usr/local/bin or /usr/bin.

## Prepare one dependency image

Review the project manifest, registry lock, dependencies and private preview
grant before running these commands from the app repository root. Use a clean
copy with no secrets. Only an operator should prepare or change the image.
The server must never prepare an image in response to a new revision.

```sh
# Optional for Docker Desktop with a local Unix socket
# export B4_PREVIEW_DOCKER_SOCKET="$HOME/.docker/run/docker.sock"
project=/absolute/path/to/reviewed/project
B4_PREVIEW_BUILD_IMAGE=$(node Preview/build/image.mjs "$project") || exit 1
export B4_PREVIEW_BUILD_IMAGE
```

Pass the captured image ID to the worker as B4_PREVIEW_BUILD_IMAGE. The default
socket is /var/run/docker.sock. Prepare one private image per approved pair
of package.json and package-lock.json and assign it to its own worker. Keep
dependency descriptors and the local build cache private. The standalone
ESM project must be private. Pin `@b4run/cli` to 0.15.18, 0.15.19 or 0.15.20 and
declare exact versions of `@b4run/sdk`, `@b4run/langchain` and
`@langchain/langgraph-sdk`. Each runtime version must match the installed
package in the v3 lock. The lock needs public registry archives
and SHA-512 integrity. A change to either file, including whitespace, blocks
packing until the operator reviews the new inputs and updates the approval
and image together.

The image context contains only these descriptors, the Dockerfile, the
container entry point and the repository license. The pinned Node 24 base installs with lifecycle scripts
disabled to seed an npm cache, then repeats the install offline. This operator
step requires registry access. The final image contains that offline install.
No worker invocation downloads dependencies.

For the shared beta, prepare a separate reviewed package report and
[project grant](../hosted/SUPERVISOR.md#review-a-project-for-the-existing-beta).
Use `bash Preview/hosted/package.sh "$out" --beta "$project"` on an approved
arm64 build host to bundle this project's dependency image with the worker.
Use absolute paths to the private output directory and reviewed project.
The image builder reads only the two dependency descriptors from that project.
Keep the trusted report outside the synchronized source tree. A different
Node patch, B4 CLI version or lock hash changes the pack recipe and requires
review, even when the files in the stage are unchanged.

## Runtime contract

The queue calls `await buildProject({ source, output })` from index.mjs with
the private, immutable directory from the trusted fetcher and a separate
unused absolute output path. Only a copy of the eligible source is mounted
read-only. The container has no network, no writable root, no capabilities
and no provider credentials. It gets 1 CPU, 1 GiB memory, a 256 MiB temporary
filesystem, 128 PIDs and a two-minute client deadline. The input ceiling is
1,000 files, 2 MiB per file and 8 MiB in total. Generated output can grow
to 2,048 files and 16 MiB. A unique name scopes timeout cleanup. If the engine itself becomes unavailable, check for and
remove that attempt's remaining container and temporary directory after
recovery. There is no unsandboxed fallback.

The host checks the CLI's v2 source and stage fingerprints, byte limits,
paths and file hashes before writing stage/ and report.json. The report is
still untrusted. The separate deployer must independently check the expected
source, authorization policy, inventory and graph mappings before upload.
Do not use the build as evidence of successful publication.

## Verification and teardown

```sh
node --test Preview/build/*.test.mjs

# Optional Docker acceptance. Use the same approved, clean Release Team
# export with sibling project/ and package/ directories used for the image.
B4_CONTAINER_CANARY=local-only B4_PREVIEW_BUILD_FIXTURE=/path/to/Release-Team \
  node --test Preview/build/*.test.mjs

# Only after retiring the worker and checking ownership of its local image
docker image rm "$B4_PREVIEW_BUILD_IMAGE"
```

The opt-in test compares the full 18-file stage, packs an edited prompt
while checking the sandbox, and verifies that a changed lock cannot build.
Neither test mode uses cloud credentials. Keep the worker disabled until the
image, grants and separate deployment policy have been checked.
