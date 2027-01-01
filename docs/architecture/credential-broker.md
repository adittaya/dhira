# Central Credential Broker (Cloudflare Management Worker)

**Status: implemented locally, NOT yet deployed or verified on a live Codespace.** No
production-readiness claim is made until live deployment and a fresh native
Codespace E2E pass (owner-authorized).

## Goal

Fresh GitHub Codespaces must start with **no persistent application credentials
and no `ADMIN_TOKEN`**. All persistent application credentials (Supabase,
Tigris, AI providers, MCP, scheduler tokens) live once, encrypted, in the
Cloudflare control plane's Fleet Durable Object and are brokered to authorized
runtimes at startup.

A Codespace receives only:

| Value | Source | Secret? |
|-------|--------|---------|
| `CONTROL_PLANE_URL` | deploy-time env (devcontainer `remoteEnv`) | no |
| `CODESPACE_NAME` | built-in Codespaces env | no |
| `GITHUB_TOKEN` | built-in, repo-scoped Codespaces token | ephemeral, GitHub-managed |
| runtime token | issued by enrollment, TTL-limited | short-lived, revocable |
| `BACKEND_BASE_URL` / `BACKEND_AUTH_TOKEN` | control plane lifecycle (client-facing; unchanged) | temporary |

## Protocol

### 1. Runtime enrollment (identity without persistent secrets)

```
Codespace runtime                    Control plane (Worker + Fleet DO)
      |  POST /api/v1/infra/runtime/enroll      |
      |  { codespace_name, github_token }  -->  |
      |                                         |-- GET github.com/user          (token owner)
      |                                         |-- GET /user/codespaces/{name}  (codespace belongs to owner)
      |                                         |-- reject repository-admin account
      |                                         |-- match runner by codespace_name + github_account_login
      |  <-- { runtime_token, expires_at, ... } |   (Fleet DO, kind="runtime", hash-only)
```

- The runtime token is 32 random bytes (base64url), TTL `RUNTIME_TOKEN_TTL_SECONDS`
  (default 3600s, bounds 300–86400s), stored **hash-only** in the Fleet DO
  token sessions with `kind: "runtime"`, `scopes: ["credentials:read"]`.
- Re-enrollment **rotates**: prior `runtime` sessions for the runner are
  revoked; client (`BACKEND_AUTH_TOKEN`) sessions are untouched.
- Failure responses are deliberately generic (`enrollment_denied`) to prevent
  probing.

Client-side enrollment lives in `backend/scripts/runtime_enroll.py`, invoked by
`backend/scripts/codespace-start.sh` before `start.sh`. The token is stored
only in the ephemeral scratch file `/tmp/dhira-runtime-token`
(mode `0600`, never in the repository, wiped on rebuild) and refreshed by the
backend's in-process rotation.

### 2. Credential broker (fetch authorized credentials)

```
Backend (Codespace)                  Control plane
      |  POST /api/v1/infra/runtime/credentials |
      |  Authorization: Bearer <runtime_token> ->|
      |                                          |-- re-validate token session (kind, expiry, revocation)
      |                                          |-- resolve runner binding
      |  <-- { credentials: { KEY: value } }     |-- decrypt enabled entries scoped to "runtime"
      |                                          |-- append redacted audit record (key names only)
```

- Every call re-validates the token session, so **revocation and expiry take
  effect immediately**.
- Only keys in the fixed catalog (`CREDENTIAL_CATALOG` in
  `cloudflare/control-plane/src/credential_vault.ts`) can be stored; operator-only
  secrets (`ADMIN_TOKEN`, `SUPABASE_ACCESS_TOKEN`, `CLOUDFLARE_ACCESS_TOKEN`,
  `RENDER_ACCESS_TOKEN`) are excluded and can never reach a runtime.
- Audit: bounded (200-record) redacted trail in the Fleet DO
  (`/_do/vault/audit`), also surfaced at `GET /api/v1/infra/credentials/audit`.
  Records contain runner id + key names only — never values.

### 3. Credential vault (encrypted at rest)

- Storage: Fleet DO `credential_vault` key (authoritative DO storage; KV is a
  read-through cache for runners only and never holds vault data).
- Encryption: AES-256-GCM, key derived as
  `SHA-256("dhira:credential-vault:v1:" + (VAULT_ENCRYPTION_KEY || GITHUB_CONFIG_ENCRYPTION_KEY || ADMIN_TOKEN))`.
- Scope classes: `runtime` (Codespace broker), `github-deploy` (Worker
  Codespace account operations only), `manager` (owner/deploy only — never
  sent to runtimes; used for e.g. `CLOUDFLARE_API_TOKEN`,
  `SUPABASE_ACCESS_TOKEN`, `RENDER_ACCESS_TOKEN`, `CONTROL_SIGNING_KEY`).
- Admin APIs (write-only; values never returned):
  - `GET  /api/v1/infra/credentials` — metadata + catalog + environment-key map
  - `PUT  /api/v1/infra/credentials` — `{ credentials: [{ key, value, label?, rotation_due_at?, scopes? }], replace? }`
  - `DELETE /api/v1/infra/credentials` — `{ keys: [...] }` or `{ all: true }`
  - `POST /api/v1/infra/credentials/validate` — `{ keys }` or `{ all: true }`; runs per-category
    connection checks (GitHub token, Supabase auth health, NVIDIA models,
    Cloudflare token verify, Fernet/Ed25519/format checks) and stores
    `last_validated_at/ok/error` as entry metadata
  - `POST /api/v1/infra/credentials/set-enabled` — `{ key, enabled }` (access-policy change, audited)
  - `GET  /api/v1/infra/credentials/audit` — bounded redacted trail
    (`actor`, `action` stored/enabled/disabled/validated/fetched…, key names)
- Entries carry metadata: `label`, `rotation_due_at`, validation status,
  `updated_by/at`. Replacing a value resets its validation state.
- GitHub deploy accounts are vault-managed: `GITHUB_DEPLOY_TOKEN_1..16`
  (dynamic catalog family, category `github`, scope `github-deploy`). Fleet
  account selection/lifecycle resolves tokens env-secret-first, then vault,
  so Admin-Panel-managed accounts work for Codespace discovery, selection,
  creation, reuse, start/stop and deletion without Worker secret changes.
- `CONTROL_SIGNING_KEY` can be vault-managed for rotation from the Admin
  Panel; the env secret (if set) always wins. `VAULT_ENCRYPTION_KEY` and
  `ADMIN_TOKEN` remain Worker-secrets-only (chicken-and-egg) and are surfaced
  as `environment_keys` metadata.

### 3a. Admin Panel integration (Flutter)

The Admin Panel's **Credentials** tab talks to the control plane directly
(`AppConfig.controlPlaneUrl`) using the signed-in administrator's Supabase
JWT. Control-plane admin routes accept either the legacy
`Authorization: Bearer <ADMIN_TOKEN>` **or** a verified Supabase user JWT whose
email is in the Worker's `ADMIN_ALLOWED_EMAILS` (fail-closed when unset). The
same allowlist governs the backend's `/api/v1/admin/*` routes — keep both
values identical. All mutations (store/replace/delete/enable/validate) are
audited with the admin's email as actor; GET endpoints never return values.

### 4. Manager → backend control authentication (Ed25519)

Codespaces don't hold `ADMIN_TOKEN`, so control-plane → backend calls
(token activate/revoke/status, register, activity, operations sync, log flush,
shutdown) are authenticated with short-lived signed assertions:

- Header `X-Control-Assertion`: compact JWS, `alg: EdDSA` (Ed25519).
- Claims: `iss=dhira-control`, `aud=dhira-backend`, `act`
  (action scope: `token.activate`, `operations.sync`, `shutdown`, …),
  `runner_id`, `method`, `path`, `body_hash` (SHA-256 of the raw body),
  `jti`, `iat`, `exp` (~120s).
- Signing key: `CONTROL_SIGNING_KEY` Worker secret (base64 PKCS8). Generate:
  `openssl genpkey -algorithm ed25519 | openssl pkcs8 -topk8 -nocrypt -outform DER | base64 -w0`
- Public key (JWK, `x` only) is served at `GET /api/v1/infra/control/pubkey`;
  the backend fetches and caches it (300s).
- Backend verification (`backend/app/control_auth.py`): signature → issuer/
  audience → expiry/clock skew → `act` vs endpoint mapping → method/path
  binding → body hash → `jti` replay cache. Any failure ⇒ 401.
- **Legacy fallback**: deployments that still configure `ADMIN_TOKEN` keep
  working everywhere (control plane falls back to the bearer header when no
  signing key is set; backend accepts either).

## Backend-side injection

- `Settings.load()` (`backend/app/config.py`) calls
  `broker.apply_broker_overlay()` before constructing `Settings`, so **every**
  `start.sh` stage process (config summary, DB check, migrations, schema,
  seed) and uvicorn itself see brokered values.
- Overlay rules: fills **missing or placeholder** keys only; explicit
  environment/flat-file values always win; failures degrade gracefully to
  local configuration; the overlay never self-enrolls (rotation is explicit)
  and never logs values.
- uvicorn runs `broker.broker_refresh_loop()`: re-fetches every 15 min, applies
  rotated values to the live `Settings`, resets the storage adapter, and
  proactively re-enrolls when the token file ages past ~36 min so sibling
  processes always find a fresh token.
- Set `DHIRA_BROKER_DISABLED=1` to opt out (local development, tests).

## Database connectivity (IPv6 note)

The direct Supabase host `db.<ref>.supabase.co` is IPv6-only. Runtimes without
outbound IPv6 (including many Codespace images) must use the Supabase session
pooler. Set the non-secret flat key / env `SUPABASE_DB_POOLER_HOST`
(`host` or `host:port`, e.g. `aws-0-ap-northeast-1.pooler.supabase.com:5432`);
`Settings.database_url` then builds
`postgresql+psycopg://postgres.<ref>:<password>@<pooler>/postgres`. It can also
be brokered as a vault entry so Codespaces pick it up automatically.
`DATABASE_URL_OVERRIDE` still wins when set.

## Deploy-time setup (owner)

1. `npx wrangler secret put CONTROL_SIGNING_KEY` (base64 PKCS8 from above).
2. `npx wrangler secret put VAULT_ENCRYPTION_KEY` (dedicated random material).
3. `npx wrangler secret put GITHUB_TOKEN_N` (deploy accounts; unchanged).
4. Store application credentials:
   `PUT /api/v1/infra/credentials` with `{ credentials: [...] }`.
5. Set the control-plane URL as a Codespace runtime env
   (devcontainer `remoteEnv.CONTROL_PLANE_URL`) and optionally
   `SUPABASE_DB_POOLER_HOST` in the vault.
6. Legacy `ADMIN_TOKEN` remains supported for admin APIs and the bearer
   fallback, but Codespaces never receive it.

## Security invariants

- Plaintext credentials exist only transiently: encrypted in the DO, decrypted
  in Worker memory for the broker response, and in backend process memory.
  Never persisted in the Codespace repository, never logged (control plane
  sanitizes; backend logs key names only).
- Runtime tokens are hash-only, TTL-bounded, runner-bound, scope-limited
  (`credentials:read`), rotated on enrollment, revoked with the runner.
- Client-facing `BACKEND_AUTH_TOKEN` semantics are unchanged and separated
  (`kind: "client"`); runtime tokens cannot call client APIs.
- The vault is never exposed to Flutter/public clients; the edge worker
  continues to see no secrets and to proxy no chat/SSE traffic.
- Revocation paths: runtime token revoke, runner token revoke (stop/delete),
  vault entry disable/delete, enrollment rotation.

## Verification status

- Control plane: 43 unit tests (vault write-only/redaction, catalog
  enforcement, enrollment binding/rotation, broker auth/expiry/revocation,
  Ed25519 assertion roundtrip) + `tsc --noEmit`.
- Backend: 318 tests (assertion verification incl. replay/body-hash/act
  scoping, legacy fallback, broker overlay/fetch/enrollment, secrecy, pooler
  URL) + full startup/restart cycle through `backend/start.sh` (SQLite CI mode).
- Not yet verified: live Worker deployment, real vault provisioning, and a
  fresh native Codespace E2E (requires owner authorization).
