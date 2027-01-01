# dhira-control — Cloudflare control plane

## Purpose

Authoritative control plane for the DHIRA Codespaces fleet:

- Codespace lifecycle (`PROVISIONING → STARTING → DEPLOYING → VERIFYING → READY`,
  stop/shutdown/recovery) executed asynchronously and returned as `202`.
- Repository access checks and deploy-account eligibility (admin account is never
  deployable).
- Short-lived `BACKEND_AUTH_TOKEN` bootstrap/revocation via backend
  `/api/v1/infra/token/activate|revoke`; only token hashes are stored.
- Durable operation outbox + sanitized execution event ingestion/log flushing
  into the backend (`infra_operations`, `infra_execution_events`, private storage).
- Admin GitHub repository configuration (private repo, admin account login/email,
  write-only token) encrypted AES-256-GCM in the Fleet DO.
- **Central credential broker**: persistent application credentials are stored
  AES-256-GCM encrypted in the Fleet DO vault and brokered to Codespace runtimes
  that enroll with their built-in `CODESPACE_NAME` + `GITHUB_TOKEN`
  (see `../../docs/architecture/credential-broker.md`).
- Manager → backend control calls are authenticated with short-lived Ed25519
  assertions (`X-Control-Assertion`, `CONTROL_SIGNING_KEY` secret); the static
  `ADMIN_TOKEN` bearer remains as a legacy fallback.
- Cron `* * * * *` scheduled automation reconciliation via `SchedulerCoordinator`;
  cron `*/5 * * * *` health monitoring and 15-minute grace idle shutdown.

Durable Objects are authoritative (`CodespaceFleetCoordinator`,
`SchedulerCoordinator`, `RunnerCoordinator`); `CONFIG_KV` is a read-through cache.
Worker lifecycle operations use deploy-account PATs only — never the repository-admin
account or token. Chat/SSE traffic is never proxied here.

## Endpoints

| Area | Paths |
|------|-------|
| Public health | `GET /health`, `GET /`, `GET /api/v1/infra/health` |
| User bootstrap | `POST /api/v1/infra/bootstrap` (202 pending / 200 ready), `POST /api/v1/infra/bootstrap/revoke` |
| Runners | `GET/POST /api/v1/infra/runners`, `GET/DELETE /api/v1/infra/runners/{id}`, `POST .../{id}/start|stop`, `GET|POST .../{id}/health` |
| Tokens | `POST /api/v1/infra/tokens/issue`, `POST /api/v1/infra/tokens/revoke` |
| Accounts/fleet | `GET/POST /api/v1/infra/accounts`, `POST /api/v1/infra/accounts/refresh`, `GET /api/v1/infra/fleet/stats|runners|accounts` |
| Operations | `GET /api/v1/infra/operations`, `GET .../{id}`, `POST .../sync`, `POST .../{id}/flush` |
| Scheduler stats | `GET /api/v1/infra/scheduler/stats` |
| Admin GitHub config | `GET/PUT/DELETE /api/v1/infra/github/config` |
| Credential vault (admin, write-only) | `GET/PUT/DELETE /api/v1/infra/credentials`, `POST .../credentials/validate`, `POST .../credentials/set-enabled`, `GET .../credentials/audit` |
| GitHub deploy accounts | `GET/POST /api/v1/infra/accounts`, `POST /api/v1/infra/accounts/refresh` (PATs live in the vault as `GITHUB_DEPLOY_TOKEN_N`; env secrets `GITHUB_TOKEN_N` still work) |
| Runtime broker | `POST /api/v1/infra/runtime/enroll` (Codespace identity), `POST /api/v1/infra/runtime/credentials` (runtime token) |
| Control auth | `GET /api/v1/infra/control/pubkey` (public verifying JWK) |

Admin routes accept `Authorization: Bearer <ADMIN_TOKEN>` (legacy) **or** a verified
Supabase user JWT whose email is in `ADMIN_ALLOWED_EMAILS` (the Admin Panel path;
fail-closed when the allowlist is unset). Bootstrap/revoke require a verified Supabase
user JWT (optional `BOOTSTRAP_ALLOWED_EMAILS`); runtime broker routes require the
runner-bound runtime token issued by enrollment.

## Bindings and secrets

`wrangler.toml` binds:

- `CONFIG_KV` — read-through cache
- `RUNNER_DO` → `RunnerCoordinator`
- `SCHEDULER_DO` → `SchedulerCoordinator` (migration `v3`, SQLite class)
- `FLEET_DO` → `CodespaceFleetCoordinator` (migration `v4`, SQLite class)
- Vars: `BACKEND_AUTH_TOKEN_TTL_SECONDS`, `GITHUB_REPOSITORY`,
  `GITHUB_CODESPACE_BRANCH`, `GITHUB_CODESPACE_MACHINE`,
  `PROVISIONING_TIMEOUT_SECONDS`, `IDLE_GRACE_MINUTES`

Worker secrets (never in `wrangler.toml` or source):

- `GITHUB_TOKEN_1..N` — deploy-account PATs (`codespace` scope); never used for the
  repository-admin identity
- `SCHEDULER_TOKEN` (or `SCHEDULER_TICK_TOKEN`) — shared with backend internal
  scheduler routes
- `GITHUB_CONFIG_ENCRYPTION_KEY` — AES-GCM key material for the stored admin
  repository token (falls back to `ADMIN_TOKEN` when unset; prefer a dedicated secret)
- `SUPABASE_JWT_SECRET` or `SUPABASE_URL` + `SUPABASE_ANON_KEY` — user JWT validation
- `CONTROL_SIGNING_KEY` — Ed25519 private key (base64 PKCS8) signing manager→backend
  control assertions; public verifying JWK is served at `/api/v1/infra/control/pubkey`.
  May also be vault-managed (entry `CONTROL_SIGNING_KEY`) for Admin Panel rotation;
  the env secret wins when both exist.
- `VAULT_ENCRYPTION_KEY` — master material for the credential vault
  (falls back to `GITHUB_CONFIG_ENCRYPTION_KEY`, then `ADMIN_TOKEN`)
- `ADMIN_TOKEN` — legacy admin API auth + bearer fallback for control calls;
  Codespaces never receive it

Optional vars: `BOOTSTRAP_ALLOWED_EMAILS`, `ALLOWED_ORIGINS`, `RUNTIME_TOKEN_TTL_SECONDS`
(default `3600`, bounds 300–86400).

Set secrets with `npx wrangler secret put <NAME>`; deploy PATs are secrets only and are
rejected in account API request bodies (`secret_in_body`).

## Test and deploy

```bash
cd cloudflare/control-plane
npm ci
npm test
npm run typecheck
npx wrangler deploy
```

Deploying the current Phase 1 code requires applying DO migrations `v3`/`v4` and
configuring all secrets above. Phase 1 is locally verified but has **not** been deployed
or proven with a fresh native Codespace E2E; see
`../../docs/architecture/phase-1-completion-report.md`.
