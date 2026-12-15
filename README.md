# omniroute-linux-slim

A slim Linux container for [OmniRoute](https://github.com/cheaper-inference/OmniRoute) -
the self-hosted AI gateway that puts many providers behind one OpenAI-compatible
endpoint.

This repository does not rebuild OmniRoute from source. It pins the official
upstream image, keeps the runtime it ships (Node.js, Wolfi userland, the built
Next.js standalone application and its traced dependencies), removes content
that the server does not need, and republishes the result as a single flattened
layer. The upstream project remains the source of truth; this is a packaging
project.

## Quick start

```sh
docker run -d --name omniroute \
  -p 20128:20128 \
  -v omniroute-data:/app/data \
  ghcr.io/disafronov/omniroute-linux-slim:latest
```

The dashboard is served on <http://localhost:20128>. The API listens on the
same port (`/v1/...`). The image defaults to `REQUIRE_API_KEY=true`, matching
upstream's published image.

Configure it with environment variables (any of upstream's documented settings)
and keep `/app/data` on a persistent volume - it holds SQLite, credentials and
settings:

```sh
docker run -d --name omniroute \
  -p 20128:20128 \
  -e JWT_SECRET="$(openssl rand -base64 48)" \
  -e API_KEY_SECRET="$(openssl rand -hex 32)" \
  -e OMNIROUTE_MEMORY_MB=2048 \
  -v omniroute-data:/app/data \
  ghcr.io/disafronov/omniroute-linux-slim:latest
```

Or with Compose:

```yaml
services:
  omniroute:
    image: ghcr.io/disafronov/omniroute-linux-slim:latest
    ports:
      - "127.0.0.1:20128:20128"
    environment:
      REQUIRE_API_KEY: "true"
    volumes:
      - omniroute-data:/app/data
    restart: unless-stopped

volumes:
  omniroute-data:
```

The container runs as the non-root `node` user (UID/GID 1000), same as
upstream, so existing data volumes keep working.

## Build

The build needs no repository context beyond the Dockerfile:

```sh
docker build -t omniroute-slim .
```

The only input is the pinned upstream image. To move to a new OmniRoute
release, update both the tag and the OCI index digest in the `FROM` line
(Dependabot watches this repository's Dockerfiles as well).

## What is different from the upstream image

Upstream publishes several flavors of the same version. Measured compressed
registry sizes for `3.8.55` (amd64):

| Flavor | Compressed size |
| --- | ---: |
| `omniroute:3.8.55` (base, the one used here) | 527.8 MB |
| `omniroute:3.8.55-bun` | 912.2 MB |
| `omniroute:3.8.55-web` | 997.3 MB |
| `omniroute:3.8.55-web-bun` | 1.41 GB |

The base flavor is the right starting point: the `-web` flavor adds Chromium and
GTK/X11 for web-cookie providers, the `-bun` flavors add a second JavaScript
runtime and bundled AI CLIs. Those are separate products, not "the OmniRoute
image".

Starting from the base image, this build removes:

| Removed | Bytes | Why it is safe |
| --- | ---: | --- |
| `docs/i18n` | 422 MB | Localized copy of the documentation. The built dashboard embeds the docs it serves; responses for en/pt-BR/de/ja/zh-CN docs routes are byte-identical with and without this tree. English docs are kept. |
| `onnxruntime-node`, `onnxruntime-web`, `onnxruntime-common`, `@huggingface/transformers`, `js-tiktoken` | 472 MB | The optional `ml-runtime` pack (local SLM prompt compression and transformer embeddings). Not part of the default feature set; the code degrades gracefully when the pack is absent. |
| `playwright`, `playwright-core` | 13.4 MB | The optional `browser-runtime` pack (web-cookie providers). Already incomplete in the base flavor - upstream ships those providers in the `-web` image. |
| `@ngrok/ngrok-linux-*-musl` | 11.1 MB | musl build of the ngrok helper. This image is glibc (Wolfi); the musl binary can never load. |
| `*.map`, `*.d.ts` | 68.6 MB | Source maps and TypeScript declarations. They are build-time debugging aids and are never loaded by Node.js at runtime. |

No application code, migration, dashboard asset, provider definition or native
binding is touched. `better-sqlite3`, `sql.js`, `sharp`, `wreq-js` bindings,
tiktoken data and the full `node_modules` traced closure stay as upstream built
them.

Features that are *not* available because of the removed optional packs:

- local SLM prompt compression (`@atjsh/llmlingua-2`) and transformer-based
  memory embeddings;
- browser-automation providers (Gemini Web, Claude Web/Turnstile) - which also
  require the `-web` flavor's Chromium.

Everything else (dashboard, API, routing, combos, provider support, SQLite,
migrations, auth, MCP/A2A, tunnels, CLI runners) is unchanged.

## Measured result

| Metric | Upstream `3.8.55` amd64 | This image |
| --- | ---: | ---: |
| Compressed registry size | 527,836,915 B (manifest layers) | ~227,585,185 B |
| Unpacked tree (`du`) | 1.7 GB | 746 MB |
| Layers | 21 | 1 |
| Reduction | - | ~57% compressed |

The upstream size is read from the registry manifest. The slim size is measured
locally by `tar` + `gzip -6` of the exact curated rootfs (the final image is a
single copied layer), so the pushed layer may differ by a small amount; the CI
build reports the actual artifact size for every pull request.

## Tests

`tests/smoke.sh` runs against a live server and covers:

- startup and `/healthz`, monitoring health;
- dashboard HTML, a referenced static asset, English and localized docs;
- negative auth (`/v1/models`, `/v1/chat/completions`, management API) and a
  valid API key;
- an actual routed request and an SSE stream through a deterministic mock
  provider (`tests/mock-provider.mjs`, wired in through OmniRoute's self-hosted
  OpenAI-compatible entry);
- API key persistence.

`.github/workflows/smoke.yml` builds the image, runs the smoke test inside the
container as the non-root user, checks that `/app/data` is writable, restarts
the container to verify persistence, and asserts a graceful shutdown.

Run it locally against a built container:

```sh
docker build -t omniroute-slim .
node tests/mock-provider.mjs &
docker run -d --name omniroute-slim --network host \
  -e OMNIROUTE_SELF_HOSTED_PROVIDERS_FILE=/run/mock-providers.yaml \
  -v "$PWD/tests/self-hosted-providers.yaml:/run/mock-providers.yaml:ro" \
  -v omniroute-smoke-data:/app/data omniroute-slim
tests/smoke.sh http://127.0.0.1:20128
```

## Not verified here

- arm64: the Dockerfile is architecture-agnostic and the upstream digest is a
  multi-arch index, but only amd64 is built and smoke-tested in CI.
- Optional packs and browser providers: intentionally unsupported (see above).
- Incremental pull savings between versions: not measured. A single flattened
  layer improves cold pulls but removes layer reuse between releases; if that
  trade-off matters for your deployment, the upstream multi-layer image is the
  better choice.

## License

OmniRoute is MIT-licensed. The upstream `LICENSE` and third-party notices stay
inside the image; see [LICENSE](LICENSE) in this repository as well.
