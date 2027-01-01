# DHIRA landing pages

Static, framework-free pages that load instantly before the Flutter web app:

- `index.html` — product landing page and launch CTA
- `privacy.html` — privacy policy
- `terms.html` — terms of service
- `styles.css`, `favicon.svg` — shared visual assets
- `.well-known/mcp-client.json` — public OAuth Client ID Metadata Document for user-added MCP servers
- `_headers`, `robots.txt`, `sitemap.xml` — Cloudflare Pages controls

No JavaScript, build step or external assets are required. Legal pages direct users to the workspace support channel or the deployment owner.

## Deployment shape

Cloudflare Pages serves this directory at `/` and the Flutter build at `/app/`:

```text
pages-dist/
  index.html
  privacy.html
  terms.html
  styles.css
  favicon.svg
  _headers
  robots.txt
  sitemap.xml
  .well-known/
    mcp-client.json
  app/
    index.html
    flutter_bootstrap.js
    main.dart.js
    ...
```

GitHub Actions is limited to CI/testing; there is no Pages deploy workflow. Assemble the
layout locally and deploy with Wrangler:

```bash
cd flutter
flutter build web --release --base-href /app/ \
  --dart-define=CONTROL_PLANE_URL=https://dhira-control.adityahalder829.workers.dev \
  --dart-define=NEXT_PUBLIC_SUPABASE_URL=<from-env> \
  --dart-define=SUPABASE_ANON_KEY=<from-env>

cd ..
mkdir -p /tmp/opencode/pages-dist/app
cp -R landing/. /tmp/opencode/pages-dist/
cp -R flutter/build/web/. /tmp/opencode/pages-dist/app/
wrangler pages deploy /tmp/opencode/pages-dist --project-name=dhira
```

`API_BASE_URL` is intentionally not baked into production builds: the Flutter app
discovers the active Codespaces backend URL and short-lived token at runtime through the
control plane bootstrap handshake. Set `API_BASE_URL` only for local development.

The Flutter app itself still owns the Google sign-in screen; the landing page only makes
the first visit fast and gives the deployment a browsable public surface. The CIMD at
`/.well-known/mcp-client.json` is public by design: it identifies the OAuth client for
user-added MCP servers and contains no secret. `cp -R .../landing/.` copies hidden paths
such as `.well-known/` and `_headers`, so they ship with each Pages deployment.
