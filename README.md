# exponential-swift-server

A server-side Swift showcase for [Exponential](https://github.com/se7enxweb/exponential): a
[Vapor 4](https://vapor.codes) application (Swift 6, Linux and macOS) that reads an Exponential site's content through
its content REST API with the Swift client
[exponentialcms-client-swift](https://github.com/se7enxweb/exponentialcms-client-swift) and serves it as a fast,
server-rendered website ([Leaf](https://docs.vapor.codes/leaf/overview/) templates), with a JSON end point for apps.

It shows https://demo.exponential.earth by default; one setting points it at any Exponential site.

- **Pages**: the home page (the top of the content tree and what is below it), every location by its URL alias
  (`/news/hello`) or its id (`/l/60`), with breadcrumbs, children and paging; search; an about page.
- **Rich text, safely**: the site's rendered rich text is passed through an allowlist sanitizer (no scripts, styles,
  frames, event handlers or `javascript:` addresses, however encoded); links to the site become links of this server.
- **Images**: image fields with the image alias you choose (`EXP_IMAGE_ALIAS`), lazy loaded.
- **JSON for apps**: `/bff/v1/...`, the same pages as small, flat JSON (a backend for frontend).
- **Caching**: every upstream answer is kept with its ETag and its cache tags, in memory or in Redis/Valkey; stale
  answers are revalidated with `If-None-Match` (304), served when the site is down, and purged by the site's signed
  webhook when content is published. The server's own pages carry ETags and answer 304 too.
- **Operations**: `/healthz` and `/readyz`, one structured log line per request (JSON with `LOG_FORMAT=json`), a
  slim container image, docker compose, systemd, Fly, Render and Kubernetes examples.
- **White label**: name, tagline, logo, accent color and footer from the environment.

## Run it

With Docker (the image is public on the GitHub Container Registry):

```bash
docker run --rm -p 8080:8080 ghcr.io/se7enxweb/exponential-swift-server:0.1.0
# open http://localhost:8080
docker run --rm -p 8080:8080 -e EXP_BASE_URL=https://www.example.com -e BRAND_NAME="Example" \
  ghcr.io/se7enxweb/exponential-swift-server:0.1.0
```

From source (Swift 6 toolchain: Xcode 16 or later on macOS, or [swift.org](https://www.swift.org/install/) on Linux):

```bash
git clone https://github.com/se7enxweb/exponential-swift-server.git
cd exponential-swift-server
swift run ExponentialSwiftServer serve --hostname 127.0.0.1 --port 8080
swift test
```

With a Valkey cache shared by several instances: `docker compose up -d` ([docker-compose.yml](docker-compose.yml)).

### Demo

There is no hosted demo of this server: it is a showcase to run yourself, and it starts in a minute with the
`docker run` line above (it reads the public demo site). Deploying it somewhere is up to you; see
[Deploy](#deploy).

## Configuration

Everything is read from the environment; every setting has a default.

| Variable | Default | Meaning |
|---|---|---|
| `EXP_BASE_URL` | `https://demo.exponential.earth` | The Exponential site (its content REST API is `/api/content/v1`) |
| `EXP_ROOT_LOCATION` | `2` | The location shown on the home page |
| `EXP_LANGUAGE` | (the siteaccess languages) | The translation to read (`eng-GB`) |
| `EXP_IMAGE_ALIASES` | (the site's default list) | Image aliases to ask for, comma separated |
| `EXP_IMAGE_ALIAS` | (the original) | The alias shown when an image has it |
| `EXP_BEARER_TOKEN` | | An API key or access token sent as `Authorization: Bearer` (only for content that is not public) |
| `EXP_TIMEOUT` | `10` | Seconds before an upstream request is given up |
| `CACHE_TTL` | `60` | Seconds an answer is used without asking the site; also the pages' `max-age` |
| `CACHE_MAX_ENTRIES` | `5000` | Most entries of the in-memory cache |
| `REDIS_URL` | | `redis://` or `rediss://` address of Redis or Valkey; without it the cache is in memory |
| `EXP_WEBHOOK_SECRET` | | The webhook's signing secret; without it `/hooks/exponential` answers 503 |
| `PAGE_SIZE` | `20` | Items per page in listings and search (at most 100) |
| `LOG_FORMAT` | `text` | `json`: one JSON object per line |
| `LOG_LEVEL` | `info` | With `LOG_FORMAT=json`; otherwise `--log <level>` |
| `HOST`, `PORT` | `127.0.0.1`, `8080` | Where to listen (the `serve --hostname --port` options win) |
| `BRAND_NAME` | `Exponential` | The site's name in the header and the titles |
| `BRAND_TAGLINE` | `Content served by Swift` | Below the name |
| `BRAND_LOGO_URL` | | An http(s) image shown before the name |
| `BRAND_ACCENT` | `#0b6bcb` | The accent color (a hex color; anything else is ignored) |
| `BRAND_FOOTER` | `Powered by Exponential and Swift` | The footer line |
| `BRAND_SHOW_ABOUT` | `true` | Whether the navigation links the about page |

The stylesheet is [Public/css/site.css](Public/css/site.css) (light and dark); the templates are in
[Resources/Views](Resources/Views). Change them in a fork for a design of your own.

## Routes

| Route | What |
|---|---|
| `GET /` | The home page: the root location and its children |
| `GET /<url alias>` | The content at a URL alias of the site, as the site has it (`/news/hello`) |
| `GET /l/<location id>` | The content at a location |
| `GET /search?q=` | Search (`&page=` for the next pages) |
| `GET /about` | About: documentation, the app demos and this server |
| `GET /bff/v1/home`, `/bff/v1/locations/<id>`, `/bff/v1/resolve?path=`, `/bff/v1/search?q=` | JSON for apps |
| `POST /hooks/exponential` | The site's webhook: purges the cache |
| `GET /healthz` | Liveness: the process answers (never asks the site) |
| `GET /readyz` | Readiness: the site's API answers (503 when it does not) |
| `GET /brand.css` | The accent color as a CSS variable |

Every answer has `X-Cache`: `HIT` (fresh from the cache), `MISS` (read from the site), `REVALIDATED` (the site said
304) or `STALE` (the site could not be reached; the last answer was used).

### The JSON end points

`GET /bff/v1/locations/60`:

```json
{
  "cache": "MISS",
  "data": {
    "item": {"locationId": 60, "contentId": 59, "name": "Hello world", "href": "/news/hello", "classIdentifier": "article",
             "className": "Article", "published": "2026-12-01T10:00:00Z", "publishedText": "1 December 2026",
             "siteURL": "https://www.example.com/news/hello", "image": {"url": "…", "alt": "…", "width": 800, "height": 450},
             "intro": "The intro of the article."},
    "breadcrumbs": [{"name": "Exponential", "href": "/"}, {"name": "News", "href": "/news"}, {"name": "Hello world", "href": ""}],
    "fields": [{"kind": "image", "identifier": "image", "image": {…}}, {"kind": "richtext", "identifier": "body", "html": "<p>…</p>"},
               {"kind": "relations", "identifier": "authors", "links": [{"name": "Jane Smith", "href": "/l/72"}]}],
    "children": [],
    "pagination": {"page": 1, "pages": 1, "total": 0},
    "metaDescription": "…"
  }
}
```

`html` is already sanitized; `href` values are addresses of this server. Errors are RFC 9457 problems
(`application/problem+json`). The JSON answers carry ETags like the pages, so an app sends `If-None-Match` and gets
304 when nothing changed.

## Caching and the webhook

Each answer of the site is stored with its `ETag` and its `X-Exponential-Cache-Tags` (`c<object> l<location> pl<parent>
…`). For `CACHE_TTL` seconds it is used as is. After that the next request asks the site with `If-None-Match`: a 304
costs the site almost nothing and makes the entry fresh again; a 200 replaces it. When the site cannot be reached, the
stale entry is served (`X-Cache: STALE`), so a short outage of the site does not take this server down.

To see a publish at once instead of after `CACHE_TTL`, let the site call the webhook. On the Exponential site:

```bash
./console exp:graphql:webhooks --add=swift --url=https://swift.example.com/hooks/exponential \
    --events=publish,update,trash,delete,move,hide,reveal,clear --siteaccess=site --apply
# prints the signing secret once: give it to this server as EXP_WEBHOOK_SECRET
./console exp:graphql:webhooks --test=swift --apply        # sends a ping
```

The server checks `X-Exponential-Signature` (HMAC-SHA-256 over `timestamp.body`, both values during a secret
rotation) and refuses a timestamp more than 300 seconds old, drops repeated deliveries, then purges every entry that
carries one of the event's `purgeTags` (`clear` purges everything) and answers 204. With Redis or Valkey the purge
reaches every instance. The webhooks are described in the kernel's
[Events and webhooks](https://github.com/se7enxweb/exponential/blob/main/doc/eng-us/headless/events-and-webhooks.md)
guide.

## Deploy

The server is one process without state of its own (the cache can be shared in Redis or Valkey), so it runs anywhere
a container or a Linux binary runs. Put it behind HTTPS; the container listens on 8080.

- **Docker / Compose**: [Dockerfile](Dockerfile) (multi-stage: the Swift 6 toolchain builds a release binary with
  the standard library linked in; the image that runs is Ubuntu with only the runtime libraries, as an unprivileged
  user) and [docker-compose.yml](docker-compose.yml) with Valkey.
- **systemd**: [deploy/systemd](deploy/systemd), a hardened unit for a binary built with `swift build -c release`
  (copy `Public/` and `Resources/` next to it) and an environment file.
- **Fly.io**: [deploy/fly/fly.toml](deploy/fly/fly.toml): `fly launch --copy-config --no-deploy`, then
  `fly secrets set EXP_WEBHOOK_SECRET=…` and `fly deploy`. Machines stop when idle and start on the next request.
- **Render**: [deploy/render/render.yaml](deploy/render/render.yaml), a Blueprint that runs the public image with
  `/healthz` as the health check.
- **Kubernetes**: [deploy/kubernetes](deploy/kubernetes/exponential-swift-server.yaml), a Deployment with
  readiness (`/readyz`) and liveness (`/healthz`) probes, a read-only root file system and a Service. With more than
  one replica, set `REDIS_URL` so that a webhook purges every pod's cache.

## How it is built

| Part | File |
|---|---|
| Settings and branding | [Sources/ExponentialSwiftServer/Support/Settings.swift](Sources/ExponentialSwiftServer/Support/Settings.swift) |
| The client, through the cache (ETag, tags, stale) | [Content/ContentGateway.swift](Sources/ExponentialSwiftServer/Content/ContentGateway.swift) |
| The caches | [Cache/ResponseCache.swift](Sources/ExponentialSwiftServer/Cache/ResponseCache.swift), [Cache/RedisCache.swift](Sources/ExponentialSwiftServer/Cache/RedisCache.swift) |
| Rich text sanitizer | [Content/HTMLSanitizer.swift](Sources/ExponentialSwiftServer/Content/HTMLSanitizer.swift) |
| Content to page values | [Content/Presenter.swift](Sources/ExponentialSwiftServer/Content/Presenter.swift), [Content/PageService.swift](Sources/ExponentialSwiftServer/Content/PageService.swift) |
| Routes, webhook, middleware | [Web/](Sources/ExponentialSwiftServer/Web) |
| Tests (against a mock site) | [Tests/AppTests](Tests/AppTests) |

The client is used through its request builders, so the server sees the status, the `ETag` and the cache tags of
each answer; it gets its own HTTP session without a URL cache, so every conditional request reaches the site.

The tests start a mock Exponential site (a second Vapor application on a free local port) and run the server against
it in memory: pages, sanitizing, breadcrumbs, search, JSON, the cache (hit, revalidation, stale), the webhook
(signature, timestamp, purge) and health. CI runs them on GitHub-hosted Ubuntu (in the `swift:6.0` image, with a
Valkey service for the Redis cache) and macOS, and builds and starts the container image.

## Other clients

The same content API, for other platforms: the
[clients of the headless contract](https://github.com/se7enxweb/exponentialcms-client-swift#readme), the
[Exponential App](https://github.com/se7enxweb/exponential-app) and the documentation at
[doc.exponential.earth](https://doc.exponential.earth/).

## Versions

The current version is in [VERSION](VERSION); the changes are in [CHANGELOG.md](CHANGELOG.md). A version is a tag
`v<version>` on `main`; the release builds the container image `ghcr.io/se7enxweb/exponential-swift-server:<version>`
(also `:<major>.<minor>` and `:latest`). A published version is never changed or replaced; a fix is the next version.

## License

Copyright (C) 2026 7x (se7enx.com) and the Exponential Foundation.

GNU General Public License, version 2, or (at your option) any later version (`GPL-2.0-or-later`), like the
Exponential apps: [LICENSE](LICENSE), [LICENSES/GPL-2.0-or-later.txt](LICENSES/GPL-2.0-or-later.txt). The Swift client
it uses is available under MIT, LGPL-2.1-or-later or GPL-2.0-or-later. Vapor, Leaf and their dependencies are MIT or
Apache-2.0 licensed; Apache-2.0 code combines with this code under version 3 of the GPL, which "or later" allows.
