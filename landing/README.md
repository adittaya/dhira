# DHIRA landing pages

Static, framework-free pages that load instantly before the Flutter web app:

- `index.html` — product landing page and launch CTA
- `privacy.html` — privacy policy
- `terms.html` — terms of service
- `styles.css`, `favicon.svg` — shared visual assets
- `.well-known/mcp-client.json` — public OAuth Client ID Metadata Document for user-added MCP servers
- `_headers`, `_redirects`, `robots.txt`, `sitemap.xml` — Cloudflare Pages controls
- `functions/auth/[[path]].ts` — Pages Function proxying `/auth/v1/*` to Supabase Auth

## Deployment shape

Cloudflare Pages serves this directory at `/` and the Flutter build at `/app/`,
with the Flutter app calling the Render backend directly:

```text
pages-dist/
  index.html
  privacy.html
  terms.html
  styles.css
  favicon.svg
  _headers
  _redirects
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

Assemble `pages-dist/` locally from `landing/.` plus `flutter/build/web/` under
`app/`, then deploy with Wrangler:

```bash
cd flutter
flutter build web --release --base-href /app/ \
  --dart-define=API_BASE_URL=https://dhira-cr7u.onrender.com \
  --dart-define=NEXT_PUBLIC_SUPABASE_URL=<from-env> \
  --dart-define=SUPABASE_ANON_KEY=<from-env>

cd ..
mkdir -p pages-dist/app
cp -R landing/. pages-dist/
cp -R flutter/build/web/. pages-dist/app/
wrangler pages deploy pages-dist --project-name=dhira
```

Do not pass `CONTROL_PLANE_URL` to the Flutter build: the client talks directly to
the Render API at `https://dhira-cr7u.onrender.com`. No server secrets are baked
into the Pages build.

The Flutter app itself still owns the Google sign-in screen; the landing page only makes
the first visit fast and gives the deployment a browsable public surface. The CIMD at
`/.well-known/mcp-client.json` is public by design: it identifies the OAuth client for
user-added MCP servers and contains no secret. `cp -R landing/. pages-dist/` copies
hidden paths such as `.well-known/` and `_headers`, so they ship with each Pages deployment.
