# The hub image. Build context is Hub/ (docker build Hub). Builds for linux/arm64 and linux/amd64
# (both base images are multi-platform indexes, pinned by index digest). Both come from ECR Public's
# copy of Docker Hub's official library, which serves the same digests, never from Docker Hub (D-315).
#
# The Rust stages run on the build machine's own platform ($BUILDPLATFORM) and compile for the
# target's ($TARGETARCH): natively when the two match (CI builds each architecture on its own
# runner), and with Debian's cross toolchain when they do not, so `docker buildx build --platform
# linux/amd64` on an Apple-silicon Mac never runs rustc under emulation (Hub/scripts/build-image.sh).

# rust:1.93.1-slim-bookworm
FROM --platform=$BUILDPLATFORM public.ecr.aws/docker/library/rust@sha256:5b9332190bb3b9ece73b810cd1f1e9f06343b294ce184bcb067f0747d7d333ea AS chef
# cargo-chef splits dependency compilation from the hub's own, so a source-only change reuses the
# dependency layer.
RUN cargo install cargo-chef --locked --version 0.1.78
WORKDIR /src

FROM chef AS planner
# rust-toolchain.toml is deliberately not copied: the base image already is Rust 1.93.1, and the
# file would make cargo try to install components over the network.
COPY Cargo.toml Cargo.lock ./
COPY crates ./crates
RUN cargo chef prepare --recipe-path recipe.json

FROM chef AS builder
ARG BUILDARCH
ARG TARGETARCH
# The triplet-named compilers are Debian's native gcc when the platforms match and the cross
# toolchain when they do not; ring's C code (cc) and the final link both use them.
ENV CARGO_TARGET_X86_64_UNKNOWN_LINUX_GNU_LINKER=x86_64-linux-gnu-gcc \
    CC_x86_64_unknown_linux_gnu=x86_64-linux-gnu-gcc \
    AR_x86_64_unknown_linux_gnu=x86_64-linux-gnu-ar \
    CARGO_TARGET_AARCH64_UNKNOWN_LINUX_GNU_LINKER=aarch64-linux-gnu-gcc \
    CC_aarch64_unknown_linux_gnu=aarch64-linux-gnu-gcc \
    AR_aarch64_unknown_linux_gnu=aarch64-linux-gnu-ar
RUN set -eu; \
    case "$TARGETARCH" in \
      amd64) triple=x86_64-unknown-linux-gnu; cross="gcc-x86-64-linux-gnu libc6-dev-amd64-cross" ;; \
      arm64) triple=aarch64-unknown-linux-gnu; cross="gcc-aarch64-linux-gnu libc6-dev-arm64-cross" ;; \
      *) echo "unsupported TARGETARCH: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    if [ "$TARGETARCH" != "$BUILDARCH" ]; then \
      apt-get update; \
      apt-get install --no-install-recommends --yes $cross; \
      rm -rf /var/lib/apt/lists/*; \
      rustup target add "$triple"; \
    fi; \
    echo "$triple" > /rust-target
# The recipe changes only when a manifest or the lockfile does, which keeps the cook layer cached.
COPY --from=planner /src/recipe.json recipe.json
RUN cargo chef cook --release --locked --target "$(cat /rust-target)" --recipe-path recipe.json
COPY Cargo.toml Cargo.lock ./
COPY crates ./crates
RUN cargo fetch --locked
RUN cargo build --release --locked --offline --target "$(cat /rust-target)" --bin b4hub \
    && cp "target/$(cat /rust-target)/release/b4hub" /b4hub

# debian:bookworm-slim
FROM --platform=$BUILDPLATFORM public.ecr.aws/docker/library/debian@sha256:99c0b25c46d0214d5a2091092e7908907dcaecd6a962cde0ac700acee222b6f3 AS rdsca
# The Amazon RDS CA bundle (a platform-independent file) is fetched at build time so the image has no network dependency at run
# time, and the deploy's attestation covers it.
RUN apt-get update \
    && apt-get install --no-install-recommends --yes ca-certificates curl \
    && rm -rf /var/lib/apt/lists/* \
    && curl -fsSL https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem -o /rds-global-bundle.pem

# debian:bookworm-slim
FROM public.ecr.aws/docker/library/debian@sha256:99c0b25c46d0214d5a2091092e7908907dcaecd6a962cde0ac700acee222b6f3 AS runtime
RUN apt-get update \
    && apt-get install --no-install-recommends --yes ca-certificates curl \
    && rm -rf /var/lib/apt/lists/* \
    && groupadd --gid 10001 b4hub \
    && useradd --uid 10001 --gid 10001 --no-create-home --home-dir /nonexistent --shell /usr/sbin/nologin b4hub \
    && mkdir -p /usr/share/doc/b4hub
LABEL org.opencontainers.image.licenses="MIT"
# The directory is made above: a directory that COPY --chmod creates takes the file's mode, and 0444 cannot be entered.
COPY --chmod=0444 LICENSE /usr/share/doc/b4hub/copyright
COPY --from=builder --chmod=0555 /b4hub /usr/local/bin/b4hub
COPY --from=rdsca --chmod=0444 /rds-global-bundle.pem /etc/ssl/certs/rds-global-bundle.pem
USER 10001:10001
EXPOSE 8080
STOPSIGNAL SIGTERM
HEALTHCHECK --interval=5s --timeout=4s --start-period=5s --retries=3 CMD curl --fail --silent http://127.0.0.1:8080/readyz
ENTRYPOINT ["/usr/local/bin/b4hub"]
CMD ["serve"]
