# Use a fresh, filtered context from package.sh. No credentials, Git or host build trees.
FROM rust@sha256:5b9332190bb3b9ece73b810cd1f1e9f06343b294ce184bcb067f0747d7d333ea AS rust
WORKDIR /src
COPY Hub Hub
COPY Preview/hub Preview/hub
ENV CARGO_TARGET_DIR=/build CARGO_PROFILE_DEV_DEBUG=0 CARGO_INCREMENTAL=0
RUN cargo build -j 4 --locked --manifest-path Preview/hub/Cargo.toml --example fixture && \
    cargo build -j 4 --locked --manifest-path Hub/Cargo.toml -p b4hub --bin b4hub && \
    cargo build -j 4 --locked --manifest-path Preview/hub/Cargo.toml --bin b4-project-hub && \
    strip /build/debug/examples/fixture /build/debug/b4hub /build/debug/b4-project-hub

FROM node:24-slim@sha256:0e0ff40c39bc087845bfb27465a0df4ea419520094bc35842ff83dd8cbe6f9b6 AS web-base
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates caddy openssl curl && \
    rm -rf /var/lib/apt/lists/*
WORKDIR /app/Preview
COPY --chmod=0444 LICENSE /usr/share/doc/b4app/copyright
COPY Preview/package*.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund && npm cache clean --force

# ECS projects only. Pin the public trust bundle from Hub/Dockerfile at build time.
FROM web-base AS shared-web
RUN curl --fail --silent --show-error --proto '=https' https://truststore.pki.rds.amazonaws.com/global/global-bundle.pem \
        -o /etc/ssl/certs/rds-global-bundle.pem && \
    echo '90a6f1a7978a1b1b096dca6c57511ca48d3b8cf052f8e704baf358f34ea2f21b  /etc/ssl/certs/rds-global-bundle.pem' | sha256sum --check --status && \
    chmod 0444 /etc/ssl/certs/rds-global-bundle.pem
COPY --from=rust /build/debug/b4-project-hub /usr/local/bin/
# The filtered host context is private (umask 077). Give the unprivileged
# task read access only to the public runtime files inside its own image.
COPY --chmod=0444 Preview/common.mjs Preview/storage.mjs ./
COPY --chmod=0444 Preview/hosted/shared-web.sh Preview/hosted/Shared.Caddyfile ./hosted/
RUN chmod 0444 package*.json && chmod 0555 hosted
USER 10001:10001
RUN bash -n hosted/shared-web.sh && node -e "import('./storage.mjs')" && \
    caddy validate --config hosted/Shared.Caddyfile --adapter caddyfile
EXPOSE 8080
ENTRYPOINT ["bash", "hosted/shared-web.sh"]

FROM web-base AS runtime
RUN apt-get update && apt-get install -y --no-install-recommends postgresql && \
    rm -rf /var/lib/apt/lists/* && ln -s /usr/lib/postgresql/*/bin /pg
COPY --from=rust /build/debug/examples/fixture /build/debug/b4hub /build/debug/b4-project-hub /usr/local/bin/
COPY Preview/*.mjs ./
COPY Preview/build/*.mjs ./build/
COPY Preview/example ./example
COPY Preview/hosted ./hosted
ENV PATH="/pg:$PATH"
ENTRYPOINT ["bash", "hosted/start.sh"]
