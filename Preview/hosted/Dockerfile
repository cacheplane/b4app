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

FROM node:24-slim@sha256:0e0ff40c39bc087845bfb27465a0df4ea419520094bc35842ff83dd8cbe6f9b6
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates caddy postgresql openssl curl && \
    rm -rf /var/lib/apt/lists/* && ln -s /usr/lib/postgresql/*/bin /pg
WORKDIR /app/Preview
COPY Preview/package*.json ./
RUN npm ci --ignore-scripts --no-audit --no-fund && npm cache clean --force
COPY --from=rust /build/debug/examples/fixture /build/debug/b4hub /build/debug/b4-project-hub /usr/local/bin/
COPY Preview/*.mjs ./
COPY Preview/build/*.mjs ./build/
COPY Preview/example ./example
COPY Preview/hosted ./hosted
ENV PATH="/pg:$PATH"
ENTRYPOINT ["bash", "hosted/start.sh"]
