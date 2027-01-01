# Dhira Codespaces tunnel (ngrok)

Dhira's Codespace worker is published through an ngrok HTTPS endpoint. The Codespaces
forwarded port remains private and is used only for local development. Render and the
worker registry receive the ngrok URL as the worker's `current_url`.

## One-time account setup

1. Create or sign in to an ngrok account at https://dashboard.ngrok.com/.
2. Copy an agent authtoken from https://dashboard.ngrok.com/get-started/your-authtoken.
3. In GitHub, open **Settings → Secrets and variables → Codespaces** (or the repository's
   Codespaces secrets settings) and create a secret named `NGROK_AUTHTOKEN`.
4. Make sure the secret is available to the `adittaya/dhira` repository's Codespaces.
5. Restart the Codespace. Do not commit the token or paste it into source code.

ngrok automatically uses the account's stable dev domain when no custom domain is
configured. If you have reserved a domain in ngrok, add a Codespaces environment variable
named `NGROK_DOMAIN` with its hostname (for example `dhira.example.ngrok.app`) or full
HTTPS URL. The agent will use that address instead.

## Required application secrets

The Codespace also needs the backend's existing secrets to register and heartbeat:

- `SUPABASE_URL`
- `SUPABASE_ANON_KEY`
- `SUPABASE_SERVICE_ROLE_KEY`
- `TIGRIS_ENDPOINT`
- `TIGRIS_ACCESS_KEY_ID`
- `TIGRIS_SECRET_ACCESS_KEY`
- `TIGRIS_BUCKET`
- `DHIRA_WORKER_TOKEN` (shared with the Render backend)

Use GitHub Codespaces secrets for sensitive values. Never commit them.

## Startup and verification

On every Codespace start, `.devcontainer/codespace-start.sh`:

1. Builds the workspace.
2. Starts ngrok and waits for its local agent API to report an HTTPS endpoint.
3. Starts Dhira with `CURRENT_URL` set to that exact ngrok URL.
4. Checks `/health/live` so a temporary Supabase or Tigris outage does not look like a
   Node process startup failure.

Check the endpoint with `curl https://YOUR_NGROK_DOMAIN/health/live`. Worker registration,
heartbeat, and other protected worker routes still require the `DHIRA_WORKER_TOKEN`
Bearer token. Do not expose the ngrok agent's local inspection API (port 4040).

If the Codespace is stopped or times out, its processes and tunnel stop too. When GitHub
starts it again, the post-start command recreates the ngrok endpoint and refreshes the
worker URL in Supabase. A tunnel cannot keep a stopped Codespace alive.
