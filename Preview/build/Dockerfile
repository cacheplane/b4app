# The operator's private build context contains only the two approved npm
# descriptors, this file, the worker entry point and its license. No project code or secrets.
FROM node:24-slim@sha256:0e0ff40c39bc087845bfb27465a0df4ea419520094bc35842ff83dd8cbe6f9b6 AS seed
WORKDIR /deps
COPY package.json package-lock.json ./
# Only this image preparation step requires registry access. No install hooks.
RUN npm ci --cache=/cache --ignore-scripts --no-fund --no-audit --include=dev
RUN npm ci --offline --cache=/cache --ignore-scripts --no-fund --no-audit --include=dev

FROM node:24-slim@sha256:0e0ff40c39bc087845bfb27465a0df4ea419520094bc35842ff83dd8cbe6f9b6
COPY --from=seed /deps /deps
COPY LICENSE /usr/share/doc/b4app/copyright
COPY run.mjs /run.mjs
USER 1000:1000
WORKDIR /tmp
ENV HOME=/tmp B4_TELEMETRY_DISABLED=1
ENTRYPOINT ["node", "/run.mjs"]
