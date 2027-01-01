# DHIRA Flutter client

Cross-platform client for Android, iOS and Web. It talks directly to the FastAPI
backend on Render (`API_BASE_URL`, default `https://dhira-cr7u.onrender.com`)
under `/api/v1`, using Supabase for authentication and Tigris for object storage.
All provider credentials stay server-side.

## Stack

- **Frontend:** Flutter Web, served by Cloudflare Pages at `/app/`
- **Backend:** FastAPI on Render (`https://dhira-cr7u.onrender.com`)
- **Database / Auth:** Supabase (`https://bgyebnjrrkifaqdylxry.supabase.co`)
- **Storage:** Tigris (S3-compatible, via the backend)

## Requirements

- Flutter SDK (stable channel)
- A reachable DHIRA API on Render (or a local API for development)

## Run locally

```bash
flutter pub get

# Against a local API in development identity mode:
flutter run -d chrome \
  --dart-define=API_BASE_URL=http://localhost:8000 \
  --dart-define=DEV_USER_ID=local-dev-user
```

`DEV_USER_ID` is accepted by the backend only while real Supabase secrets are absent.
Never set it in production builds.

## Sign-in (Supabase OAuth and email/password)

The sign-in screen offers **Continue with Google**, which opens the standard
Supabase OAuth authorize URL directly:

```
${NEXT_PUBLIC_SUPABASE_URL}/auth/v1/authorize?provider=google&redirect_to=<origin>/app/
```

Supabase redirects back to `/app/` with `#access_token=...`. On startup the app
consumes that fragment once via `AppState.consumeOAuthCallback()`, saves the
Supabase access token to secure storage and removes it from the address bar.
That same token is sent as `Authorization: Bearer <token>` to the Render API.
Developer **Sign in with Email** uses Supabase `/auth/v1/token?grant_type=password`.

`AUTH_REDIRECT_URL` defaults to `<current-origin>/app/`, which matches the
deployed Pages route. `NEXT_PUBLIC_SUPABASE_URL` is the preferred env alias;
`SUPABASE_URL` still works. Both have defaults in `lib/config/app_config.dart`
and can be overridden with `--dart-define`. `SUPABASE_ANON_KEY` is a public
client identifier, not a server secret. No service-role key, NVIDIA key, MCP
token or Google client secret is ever compiled into this app.

Register `AUTH_REDIRECT_URL` in **Supabase → Authentication → URL Configuration → Redirect
URLs**. The Google Cloud OAuth client's authorized redirect URI is the Supabase
callback `https://<project>.supabase.co/auth/v1/callback`. For this deployment
the Supabase redirect URL and site URL are set to `https://dhira.pages.dev/app/`.

## MCP links (automatic)

The MCP screen has one **Add server** action. Paste an HTTPS Streamable HTTP link and the
backend checks it immediately:

- Open server: every tool from `tools/list` is discovered and shown at once. Tools stay
  disabled until you switch them on (and optionally require approval).
- Protected server: the API returns an authorization URL and the browser navigates to it.
  The backend completes OAuth 2.1/PKCE, stores tokens encrypted, discovers tools and returns
  to `/app/#mcp-oauth=success&server=…&tools=…`. The app consumes this fragment once and
  shows a single status notice. No token, client secret or code verifier ever reaches Flutter.
- If OAuth is unavailable, an optional bearer token field is kept for manual server-side
  storage. It is write-only and never read back.

Use **Connect/Recheck** to retry authorization or discovery. The public Client ID Metadata
Document is served by the landing layer at `/.well-known/mcp-client.json`.

## Build for Cloudflare Pages

```bash
flutter build web --release --base-href /app/ \
  --dart-define=API_BASE_URL=https://dhira-cr7u.onrender.com \
  --dart-define=NEXT_PUBLIC_SUPABASE_URL=https://bgyebnjrrkifaqdylxry.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=<public-anon-key>

mkdir -p /tmp/opencode/pages-dist/app
cp -R ../landing/. /tmp/opencode/pages-dist/
cp -R build/web/. /tmp/opencode/pages-dist/app/
wrangler pages deploy /tmp/opencode/pages-dist --project-name=dhira
```

The client always calls the Render API directly via `API_BASE_URL`.

The fast static landing pages in `../landing/` are served at `/`; the Flutter app is
served at `/app/`, so the first visit does not wait for the Dart bundle. Root security
headers are set in `../landing/_headers`, which covers `/app/*` as well. See
`../landing/README.md` for the full layout, including privacy and terms pages.
Cloudflare Pages is deployed manually with the commands above; GitHub Actions is
limited to CI/testing and there is no deploy workflow.

## Structure

```
lib/
  main.dart, app.dart        bootstrap and root routing/auth gate
  config/app_config.dart     non-secret --dart-define values and defaults
  core/                      API client, auth/session state, error envelopes
  models/                    typed API models (all JSON treated as untrusted)
  theme/                     charcoal/orange light & dark tokens
  widgets/                   shared composer, bubbles, status chips, empty states
  features/
    auth/                    Supabase Google OAuth and email/password sign-in
    shell/                   responsive navigation (rail / bar / More hub)
    chat/                    chat list, messages, runs, context labels
    agents/                  templates, builder, versions, tool policy, playground
    skills/                  versioned instruction bundles with file editor
    connectors/              prominent Drive connector for large files, catalogue
    admin/                   access, models, sandboxes, tools, monitor, platform
    knowledge/               explicit file selection and source sync
    schedules/               recurring agent prompts and run history
    approvals/               approvals, usage, audit trail
    settings/                profile, appearance, workspaces, organisations
```

## Notes

- Publishing UI only toggles internal draft/published status; no destination is wired.
- Google Drive uses `drive.file` scope and explicit file selection only. The Connectors screen surfaces it as the large-file option.
- Admin (More → Admin) appears for everyone but only loads for the Google account in `ADMIN_ALLOWED_EMAILS`. Models supports searchable provider/model selection, “Rescan & select”, stable rows and alerts for unavailable defaults. Sandboxes supports add → scan → confirm plus “Refresh tools” rescans, with tool counts and busy states. Storage/quota/retention is the other section. MCP endpoints and tokens are write-only.
- MCP servers accept `streamable_http` over HTTPS only. Paste one link to auto-discover all
  tools or open the server's authorization page; tokens are held by the API and refreshed
  server-side, never retained in the client.
- Run events are available from the API as polling-backed SSE; the client renders durable deltas/statuses and supports Stop and Retry for active/failed runs.
- Pushed secondary pages use `SecondaryPageScaffold` so they always show a visible back button. The pushed wide-layout chat adds its own `AppBar` back button; mobile chat keeps its close control.
