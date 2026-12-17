# Changelog

## 0.1.0

- Added: A Vapor 4 application (Swift 6; Linux and macOS) that renders an Exponential site's content with Leaf
  templates through the Swift client exponentialcms-client-swift 0.0.2: the home page (the root location and its
  children), every location by its URL alias or by id with breadcrumbs, children and paging, search and an about page
  (documentation: doc.exponential.earth, eZpedia, exponential.earth; the app demos). https://demo.exponential.earth
  by default (`EXP_BASE_URL`).
- Added: Rich text is sanitized to an allowlist (no scripts, styles, frames, event handlers, or `javascript:`, `data:`
  and protocol-relative addresses, however encoded); links to the site become links of this server; images use the
  chosen image alias.
- Added: JSON for apps under `/bff/v1` (home, location, resolve, search) with RFC 9457 problems for errors.
- Added: A cache of the site's answers, in memory or in Redis/Valkey (`REDIS_URL`), with their ETag and cache tags:
  fresh answers are reused for `CACHE_TTL` seconds, stale ones revalidated with `If-None-Match`, and served when the
  site cannot be reached. The server's pages and JSON carry ETags and answer 304.
- Added: The webhook end point `/hooks/exponential`: checks the HMAC-SHA-256 signature and the timestamp of the site's
  webhook (both secrets during a rotation), drops repeated deliveries and purges by the event's `purgeTags`
  (`clear` purges everything).
- Added: `/healthz` and `/readyz`, a log line per request (JSON with `LOG_FORMAT=json`), security headers and a
  Content Security Policy without scripts.
- Added: White-label branding: name, tagline, logo, accent color, footer.
- Added: A multi-stage Dockerfile (slim Ubuntu runtime, unprivileged user), docker compose with Valkey, a systemd
  unit, and Fly.io, Render and Kubernetes examples.
- Added: Tests against a mock site (XCTVapor), CI on GitHub-hosted Ubuntu (`swift:6.0`, with Valkey) and macOS, and
  the release workflow that publishes the container image to ghcr.io.
