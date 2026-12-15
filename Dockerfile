# syntax=docker/dockerfile:1

# Slim OmniRoute Linux image.
#
# The pinned upstream multi-arch image is the source of truth for the runtime:
# it ships the published Next.js standalone build, the matching Node.js/Wolfi
# userland and the traced node_modules. Starting from that exact artifact keeps
# native ABI compatibility (glibc, better-sqlite3, wreq-js) and the application's
# launch contract intact.
#
# The build then removes only content that is demonstrably not needed at runtime
# (each removal is measured and justified in README.md) and copies the curated
# filesystem into a fresh scratch stage. Because the final stage copies the
# *merged* filesystem instead of inheriting layers, deleted bytes do not exist in
# any shipped layer - this is a real squash, not an rm layer on top of a big image.
#
# The digest below is the OCI index digest, so the same Dockerfile resolves the
# amd64 or arm64 manifest for the requested platform.

FROM cheaperinference/omniroute:3.8.55@sha256:92329fb56a0bc7f938e6919e53c678f925e88f6f2933de96b8a36373104d1ac1 AS upstream

# ── Curation ──────────────────────────────────────────────────────────────
# Throwaway stage: deletions made here never reach the final image.
FROM upstream AS curated

# Localized documentation mirror (~421 MB). The built dashboard embeds the
# documentation it serves, so HTTP responses are byte-identical without this
# tree (verified across en/pt-BR/de/ja/zh-CN docs routes). English docs stay.
RUN rm -rf /app/docs/i18n

# Optional runtime packs, not part of the default feature set:
#   ml-runtime      onnxruntime-node/-web, @huggingface/transformers, js-tiktoken
#                   (local SLM compression and memory embeddings)
#   browser-runtime playwright-core (web-cookie providers)
# The base image runs without them; features that need a pack report it as
# unavailable instead of loading it. See README.md for the exact difference.
RUN rm -rf \
      /app/node_modules/onnxruntime-node \
      /app/node_modules/onnxruntime-web \
      /app/node_modules/onnxruntime-common \
      /app/node_modules/@huggingface \
      /app/node_modules/js-tiktoken \
      /app/node_modules/playwright \
      /app/node_modules/playwright-core

# ngrok ships one binary per libc. This image is glibc (Wolfi); the musl builds
# can never load here.
RUN rm -rf /app/node_modules/@ngrok/ngrok-linux-*-musl

# Source maps and TypeScript declarations are build-time debugging aids. The
# server never loads them, and keeping them out also keeps stack traces from
# pointing at unshipped sources.
RUN find /app -type f \( -name '*.map' -o -name '*.d.ts' \) -delete

# ── Final image ──────────────────────────────────────────────────────────
# Fresh stage: no upstream layer survives. The curated filesystem is copied as
# a single layer, preserving ownership, modes and symlinks.
FROM scratch AS runtime

COPY --from=curated / /

# OCI runtime metadata reconstructed from the pinned upstream image config.
ENV PATH=/usr/local/sbin:/usr/local/bin:/usr/bin:/usr/sbin:/sbin:/bin \
    SSL_CERT_FILE=/etc/ssl/certs/ca-certificates.crt \
    NODE_ENV=production \
    PORT=20128 \
    HOSTNAME=0.0.0.0 \
    OMNIROUTE_MEMORY_MB=1024 \
    NODE_OPTIONS=--max-old-space-size=1024 \
    DATA_DIR=/app/data \
    REQUIRE_API_KEY=true \
    QUOTA_WIDGET_EMBED_ORIGINS= \
    OMNIROUTE_MIGRATIONS_DIR=/app/migrations

# Upstream attribution is preserved; the title marks this as the slim rebuild.
LABEL org.opencontainers.image.title="omniroute-slim" \
      org.opencontainers.image.description="Unified AI proxy - route any LLM through one endpoint (slim Linux rebuild of cheaperinference/omniroute)" \
      org.opencontainers.image.url="https://omniroute.online" \
      org.opencontainers.image.source="https://github.com/cheaper-inference/OmniRoute" \
      org.opencontainers.image.licenses="MIT"

WORKDIR /app

EXPOSE 20128

# Same non-root user (UID/GID 1000) as upstream, so existing /app/data volumes
# keep working.
USER node

# /healthz is an in-memory lifecycle probe; the start period covers first-boot
# SQLite migrations.
HEALTHCHECK --interval=30s --timeout=5s --start-period=180s --retries=3 \
  CMD ["node", "healthcheck.mjs"]

ENTRYPOINT ["/app/check-permissions.sh"]
CMD ["node", "dev/run-standalone.mjs"]
