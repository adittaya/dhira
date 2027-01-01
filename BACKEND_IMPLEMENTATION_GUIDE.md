# DHIRA Backend Implementation Guide

**Complete documentation for implementing the centralized Cloudflare Codespace Fleet Manager architecture.**

This guide is written to be **general purpose** — replace bracketed placeholders like `[YOUR_REPO]`, `[YOUR_CONTROL_PLANE_URL]`, and `[YOUR_ADMIN_TOKEN]` with your own values.

---

## Table of Contents

1. [Architecture Overview](#architecture-overview)
2. [System Components](#system-components)
3. [Cloudflare Control Plane (Fleet Manager)](#cloudflare-control-plane-fleet-manager)
4. [Edge Worker](#edge-worker)
5. [Backend (FastAPI)](#backend-fastapi)
6. [Flutter Admin Panel](#flutter-admin-panel)
7. [GitHub Codespaces Configuration](#github-codespaces-configuration)
8. [Command Gateway Service](#command-gateway-service)
9. [Session Management](#session-management)
10. [Auto-Update System](#auto-update-system)
11. [Environment Variables](#environment-variables)
12. [Security Model](#security-model)
13. [Testing and Verification](#testing-and-verification)
14. [Deployment Steps](#deployment-steps)
15. [Git Credentials Strategy](#git-credentials-strategy)
16. [Port Configuration](#port-configuration)
17. [Files Changed in Implementation](#files-changed-in-implementation)
18. [Support](#support)

---

## 1. Architecture Overview

DHIRA is a multi-workspace AI-agent platform with one centralized Cloudflare Management Worker acting as the **single authoritative controller** for the entire GitHub Codespaces fleet.

```
┌─────────────────────────────────────────────────────────────────────────┐
│                         Frontend / Admin Panel                          │
│                    (Flutter Web - Cloudflare Pages)                     │
└─────────────────────────────────────────────────────────────────────────┘
                                      │
                                      ▼
┌─────────────────────────────────────────────────────────────────────────┐
│                    Cloudflare Edge Worker                               │
│           [YOUR_EDGE_WORKER_URL]                                        │
│  • Proxies /api/v1/infra/* → Control Plane                              │
│  • Proxies public routes → Codespace backend                            │
│  • Blocks chat/SSE/inference (direct client-to-Codespace)               │
│  • Google OAuth code exchange                                           │
│  • Supabase auth proxy                                                  │
└─────────────────────────────────────────────────────────────────────────┘
                                      │
                                      ▼
┌─────────────────────────────────────────────────────────────────────────┐
│          Cloudflare Control Plane (Fleet Manager)                       │
│         [YOUR_CONTROL_PLANE_URL]                                        │
│                                                                         │
│  ┌─────────────┐  ┌─────────────┐  ┌─────────────┐                    │
│  │ Fleet DO    │  │ Scheduler   │  │ Runner      │                    │
│  │ (Accounts,  │  │ DO          │  │ DO          │                    │
│  │  Runners,   │  │             │  │             │                    │
│  │  Leases,    │  │             │  │             │                    │
│  │  Tokens,    │  │             │  │             │                    │
│  │  Ops,       │  │             │  │             │                    │
│  │  Sessions)  │  │             │  │             │                    │
│  └─────────────┘  └─────────────┘  └─────────────┘                    │
│                                                                         │
│  • GitHub multi-account management                                      │
│  • Codespace lifecycle (provision/start/stop/recover)                   │
│  • Runner registry (authoritative, Durable Objects)                     │
│  • Token lifecycle (runtime + client)                                   │
│  • Health monitoring + idle shutdown                                    │
│  • Session registration for command gateway                             │
│  • Operation tracking and logging                                       │
└─────────────────────────────────────────────────────────────────────────┘
                                      │
                                      ▼ (direct, not proxied)
┌─────────────────────────────────────────────────────────────────────────┐
│              GitHub Codespaces (Python FastAPI Backend)                 │
│                    Port 8001 (public) / 8765 (private)                  │
│                                                                         │
│  • Agent execution                                                      │
│  • Universal MCP Bridge                                                 │
│  • Command gateway (port 8765, X-Github-Token auth)                     │
│  • Health/readiness endpoints                                           │
│  • Auto-update via git pull on start                                    │
└─────────────────────────────────────────────────────────────────────────┘

Persistent Services:
  • Supabase (PostgreSQL + Auth) - primary database
  • Tigris (S3-compatible) - object storage + downloadable logs
```

---

## 2. System Components

| Component | Responsibility | Technology |
|-----------|---------------|------------|
| Control Plane Worker | Fleet management, lifecycle, auth, session coordination | Cloudflare Workers + Durable Objects |
| Edge Worker | Request routing, OAuth, CORS, rate limiting | Cloudflare Workers |
| Backend | Agent execution, chat, SSE, MCP, automations | FastAPI + Python |
| Flutter App | Client UI + Admin Panel | Flutter Web |
| Durable Objects | Authoritative state (runners, accounts, leases, tokens, ops) | Cloudflare DO |
| KV Namespace | Read-through cache only (never source of truth) | Cloudflare KV |
| Supabase | Primary DB, Auth, automation records | Supabase PostgreSQL |
| Tigris | Object storage, downloadable logs | S3-compatible |

---

## 3. Cloudflare Control Plane (Fleet Manager)

### 3.1 Repository Location
`cloudflare/control-plane/`

### 3.2 Key Files

| File | Purpose |
|------|---------|
| `src/index.ts` | Worker entry point, HTTP routing, admin APIs, cron handlers |
| `src/fleet_do.ts` | `CodespaceFleetCoordinator` Durable Object - authoritative state |
| `src/fleet_sessions.ts` | Session management DO routes (challenge, register, verify, status, invalidate) |
| `src/fleet_runners.ts` | Runner CRUD, claim, lease, heartbeat, delete |
| `src/fleet_accounts.ts` | GitHub account upsert, select, release, record-provisioning |
| `src/fleet_tokens.ts` | Token session store, get, revoke, list |
| `src/fleet_operations.ts` | Operation CRUD, event application, sync |
| `src/fleet_github.ts` | GitHub route handlers |
| `src/lifecycle.ts` | Provision/start lifecycle state machine |
| `src/shutdown.ts` | Safe shutdown coordination |
| `src/github.ts` | GitHub API client (codespaces, repos, tokens) |
| `src/github_tokens.ts` | GITHUB_TOKEN_N Worker secret resolution |
| `src/github_admin.ts` | GitHub admin config (encrypted token storage) |
| `src/control_assert.ts` | Ed25519 control assertions (manager->backend auth) |
| `src/runtime_enroll.ts` | Codespace runtime enrollment + token issuance |
| `src/tokens.ts` | Backend auth token issue/revoke/activate |
| `src/operations.ts` | DO communication helpers |
| `src/types.ts` | Type definitions (RunnerState, GitHubAccount, TokenSession, etc.) |
| `src/util.ts` | Utility functions (auth, JSON, CORS, hashing) |
| `wrangler.toml` | Worker configuration (bindings, cron, vars) |

### 3.3 Durable Objects

| DO Class | Responsibility |
|----------|---------------|
| `CodespaceFleetCoordinator` | Accounts, runners, leases, tokens, operations, sessions |
| `SchedulerCoordinator` | Automation scheduler coordination, scan lease |
| `RunnerCoordinator` | Per-runner coordination |

### 3.4 KV Namespaces

| Namespace | Purpose |
|-----------|---------|
| `CONFIG_KV` | Read-through cache for runner summaries (NOT authoritative) |

### 3.5 Cron Triggers

| Cron | Purpose |
|------|---------|
| `* * * * *` | Due-work reconciliation (automation dispatch) |
| `*/5 * * * *` | Health monitoring + idle shutdown |

### 3.6 Cloudflare Worker Secrets

These are set via `wrangler secret put` in `cloudflare/control-plane/`. They are used by the Fleet Manager Worker, not the Codespace backend.

| Secret | Example Value | Purpose |
|--------|---------------|---------|
| `GITHUB_TOKEN_1` | `[YOUR_GITHUB_TOKEN_1]` | Fleet Manager GitHub API (admin account) |
| `GITHUB_TOKEN_2` | `[YOUR_GITHUB_TOKEN_2]` | Fleet Manager GitHub API (deploy account) |
| `GITHUB_TOKEN_3` | `[YOUR_GITHUB_TOKEN_3]` | Fleet Manager GitHub API (additional deploy account) |
| `ADMIN_TOKEN` | `[YOUR_ADMIN_TOKEN]` | Control plane admin API auth |
| `VAULT_ENCRYPTION_KEY` | `[YOUR_VAULT_ENCRYPTION_KEY]` | AES-256-GCM credential vault master key |
| `GITHUB_CONFIG_ENCRYPTION_KEY` | `[YOUR_GITHUB_CONFIG_ENCRYPTION_KEY]` | GitHub admin config token encryption |
| `SUPABASE_URL` | `https://[YOUR_PROJECT].supabase.co` | Supabase project URL |
| `SUPABASE_ANON_KEY` | `[YOUR_SUPABASE_ANON_KEY]` | Supabase anon key |
| `SUPABASE_JWT_SECRET` | `[YOUR_SUPABASE_JWT_SECRET]` | Supabase JWT verification |
| `GOOGLE_OAUTH_CLIENT_ID` | `[YOUR_GOOGLE_OAUTH_CLIENT_ID]` | Google OAuth client ID |
| `GOOGLE_OAUTH_CLIENT_SECRET` | `[YOUR_GOOGLE_OAUTH_CLIENT_SECRET]` | Google OAuth client secret |
| `ADMIN_ALLOWED_EMAILS` | `[YOUR_ADMIN_ALLOWED_EMAILS]` | Admin email allowlist |
| `TIGRIS_ACCESS_KEY_ID` | `[YOUR_TIGRIS_ACCESS_KEY_ID]` | Tigris access key |
| `TIGRIS_SECRET_ACCESS_KEY` | `[YOUR_TIGRIS_SECRET_ACCESS_KEY]` | Tigris secret key |
| `TIGRIS_ENDPOINT` | `https://t3.storage.dev` | Tigris endpoint |
| `TIGRIS_REGION` | `auto` | Tigris region |
| `TIGRIS_BUCKET_PREFIX` | `[YOUR_TIGRIS_BUCKET_PREFIX]` | Tigris bucket prefix |
| `CLOUDFLARE_ACCOUNT_ID` | `[YOUR_CLOUDFLARE_ACCOUNT_ID]` | Cloudflare account ID |
| `CLOUDFLARE_API_TOKEN` | `[YOUR_CLOUDFLARE_API_TOKEN]` | Cloudflare API token |

#### Command to set all Cloudflare secrets:

```bash
cd [YOUR_PROJECT_ROOT]/cloudflare/control-plane

# GitHub PATs
printf '%s' '[YOUR_GITHUB_TOKEN_1]' | npx wrangler secret put GITHUB_TOKEN_1
printf '%s' '[YOUR_GITHUB_TOKEN_2]' | npx wrangler secret put GITHUB_TOKEN_2
printf '%s' '[YOUR_GITHUB_TOKEN_3]' | npx wrangler secret put GITHUB_TOKEN_3

# Admin auth
printf '%s' '[YOUR_ADMIN_TOKEN]' | npx wrangler secret put ADMIN_TOKEN

# Bootstrap material
printf '%s' '[YOUR_VAULT_ENCRYPTION_KEY]' | npx wrangler secret put VAULT_ENCRYPTION_KEY
printf '%s' '[YOUR_GITHUB_CONFIG_ENCRYPTION_KEY]' | npx wrangler secret put GITHUB_CONFIG_ENCRYPTION_KEY

# Supabase
printf '%s' '[YOUR_SUPABASE_JWT_SECRET]' | npx wrangler secret put SUPABASE_JWT_SECRET
printf '%s' '[YOUR_SUPABASE_URL]' | npx wrangler secret put SUPABASE_URL
printf '%s' '[YOUR_SUPABASE_ANON_KEY]' | npx wrangler secret put SUPABASE_ANON_KEY

# Google OAuth
printf '%s' '[YOUR_GOOGLE_OAUTH_CLIENT_ID]' | npx wrangler secret put GOOGLE_OAUTH_CLIENT_ID
printf '%s' '[YOUR_GOOGLE_OAUTH_CLIENT_SECRET]' | npx wrangler secret put GOOGLE_OAUTH_CLIENT_SECRET

# Tigris (external provider, NOT managed by Admin Panel)
printf '%s' '[YOUR_TIGRIS_ACCESS_KEY_ID]' | npx wrangler secret put TIGRIS_ACCESS_KEY_ID
printf '%s' '[YOUR_TIGRIS_SECRET_ACCESS_KEY]' | npx wrangler secret put TIGRIS_SECRET_ACCESS_KEY
printf '%s' '[YOUR_TIGRIS_ENDPOINT]' | npx wrangler secret put TIGRIS_ENDPOINT
printf '%s' '[YOUR_TIGRIS_REGION]' | npx wrangler secret put TIGRIS_REGION
printf '%s' '[YOUR_TIGRIS_BUCKET_PREFIX]' | npx wrangler secret put TIGRIS_BUCKET_PREFIX

# Cloudflare
printf '%s' '[YOUR_CLOUDFLARE_ACCOUNT_ID]' | npx wrangler secret put CLOUDFLARE_ACCOUNT_ID
printf '%s' '[YOUR_CLOUDFLARE_API_TOKEN]' | npx wrangler secret put CLOUDFLARE_API_TOKEN

# Admin emails
printf '%s' '[YOUR_ADMIN_ALLOWED_EMAILS]' | npx wrangler secret put ADMIN_ALLOWED_EMAILS

# Deploy
npx wrangler deploy
```

#### Verify all secrets are set:

```bash
cd [YOUR_PROJECT_ROOT]/cloudflare/control-plane
npx wrangler secret list
```

---

## 4. Edge Worker

### 4.1 Repository Location
`cloudflare/edge-worker/`

### 4.2 Responsibilities
- Proxy `/api/v1/infra/*` to control plane
- Proxy public GET routes (`/health`, `/ready`, `/`, `/.well-known/*`, `/connectors/*`, `/mcp/oauth/*`) to optional Codespace
- Proxy client `/api/v1/automations/*` to optional Codespace
- Block chat/messages/agent-runs/inference/workspace chats (403)
- Block internal scheduler routes (403)
- Return 404 for legacy token issuance
- Google OAuth code exchange (`/auth/exchange-code`)
- Supabase auth proxy (hides supabase.co domain)

### 4.3 Environment Variables

| Variable | Purpose |
|----------|---------|
| `CONTROL_PLANE_URL` | Control plane Worker URL |
| `CODESPACE_URL` | Optional active Codespace backend URL |
| `SUPABASE_PROJECT_URL` | Supabase project URL |
| `SUPABASE_URL` | Supabase URL |
| `SUPABASE_ANON_KEY` | Supabase anon key |
| `SUPABASE_SERVICE_ROLE_KEY` | Supabase service role key |
| `GOOGLE_CLIENT_ID` | Google OAuth client ID |
| `GOOGLE_CLIENT_SECRET` | Google OAuth client secret |
| `CONTROL_SIGNING_KEY` | Control signing key |
| `ADMIN_TOKEN` | Admin token |
| `RATE_LIMIT_KV` | KV namespace for rate limiting |
| `RATE_LIMIT_MAX_REQUESTS` | Max requests per window (default 120) |
| `RATE_LIMIT_WINDOW_SECONDS` (default 60) | Rate limit window |
| `ALLOWED_ORIGINS` | CORS origin allowlist |

---

## 5. Backend (FastAPI)

### 5.1 Repository Location
`backend/`

### 5.2 Key Files

| File | Purpose |
|------|---------|
| `app/main.py` | FastAPI application, middleware, lifespan |
| `app/config.py` | Configuration loading (flat files + env) |
| `app/routers/infra.py` | Infrastructure routes (token activate/revoke, register, activity, heartbeat, shutdown) |
| `app/routers/admin.py` | Admin routes (MCP, models, storage, sandboxes, GitHub config) |
| `app/routers/automations.py` | Automation scheduling |
| `app/routers/chat.py` | Chat endpoints |
| `app/routers/scheduled.py` | Scheduler endpoints |
| `app/services/tools.py` | Tool registry (including `codespace_execute`) |
| `app/services/infra_events.py` | Infrastructure event scrubbing |
| `app/services/infra_logs.py` | Infrastructure log persistence |
| `app/services/activity.py` | Activity tracking |
| `app/migrations.py` | Database migrations |
| `scripts/codespace-start.sh` | Codespace postStartCommand |
| `scripts/setup.sh` | Backend dependency setup |
| `scripts/lib/log.sh` | Structured logging helpers |
| `scripts/lib/cmd_gateway.py` | Command gateway HTTP service |

### 5.3 Configuration Loading

Configuration comes from `credential.json` (repo root) and `.env` files, with environment variable overrides. Secrets are never hardcoded.

### 5.4 Tool: `codespace_execute`

Added to `BUILTIN_TOOL_REFS` in `backend/app/services/tools.py`. Executes commands inside a Codespace via the private command gateway.

**Parameters:**
- `command` (string, required): Shell command to execute
- `runner_id` (string, optional): Runner ID (auto-discovered if omitted)
- `cwd` (string, optional): Working directory (default `/workspaces`)

**Returns:**
- `stdout`, `stderr`, `exit_code`, `runner_id`, `command`, `cwd`, `gateway_url`

### 5.5 Scripts

#### `scripts/codespace-start.sh`
Runs on every Codespace start (`postStartCommand`):
1. Configures git authentication (if `GITHUB_ADMIN_TOKEN` set)
2. `git pull --ff-only` from repository
3. Re-installs dependencies if `pyproject.toml` changed
4. Restarts FastAPI if code changed
5. Starts command gateway on port 8765 (with restart-on-crash loop)
6. Starts FastAPI via `start.sh`
7. Verifies `/health` and `/ready`

#### `scripts/setup.sh`
Runs once on Codespace creation (`postCreateCommand`):
1. Creates Python virtualenv
2. Installs dependencies from `pyproject.toml`
3. Verifies dependency consistency

#### `scripts/lib/cmd_gateway.py`
Lightweight HTTP server on port 8765:
- `GET /health` - Health check (no auth)
- `POST /execute` - Authenticated command execution (X-Github-Token)
- Working directory restricted to `/workspaces`
- 120s execution timeout, 64KB output limits
- Audit logging (no token values)
- Auto-restart loop if process crashes

---

## 6. Flutter Admin Panel

### 6.1 Repository Location
`flutter/lib/features/admin/`

### 6.2 Tabs (when backend ready)
| Tab | Purpose |
|-----|---------|
| Sandbox | MCP sandbox management |
| Models | Model management |
| Tools | MCP tool configuration |
| Monitor | Real-time activity monitoring |
| Platform | GitHub config, storage, retention |

### 6.3 Cloud-Only Mode (no runner ready)
| Tab | Purpose |
|-----|---------|
| GitHub Admin | GitHub repository configuration |

---

## 7. GitHub Codespaces Configuration

### 7.1 devcontainer.json

Located at `.devcontainer/devcontainer.json`:

```json
{
  "name": "DHIRA Python AI Backend",
  "image": "mcr.microsoft.com/devcontainers/python:3.12",
  "customizations": {
    "vscode": {
      "extensions": [
        "ms-python.python",
        "ms-python.vscode-pylance",
        "ms-python.debugpy"
      ]
    }
  },
  "forwardPorts": [8765, 8001],
  "portsAttributes": {
    "8001": {
      "label": "DHIRA Backend API",
      "protocol": "http",
      "autoForward": true,
      "visibility": "public"
    },
    "8765": {
      "label": "AI Command Gateway",
      "protocol": "http",
      "autoForward": true,
      "visibility": "private"
    }
  },
  "remoteEnv": {
    "API_PORT": "8001"
  },
  "postCreateCommand": "bash ${containerWorkspaceFolder}/backend/scripts/setup.sh",
  "postStartCommand": "bash ${containerWorkspaceFolder}/backend/scripts/codespace-start.sh",
  "features": {
    "ghcr.io/devcontainers/features/sshd:1": {
      "version": "latest"
    }
  }
}
```

### 7.2 Critical Port Forwarding Finding

**GitHub Codespaces only forwards ports explicitly listed in `forwardPorts` array.** `portsAttributes[].autoForward: true` alone is **not sufficient** — port 8000 had `autoForward: true` but was never forwarded because it was absent from `forwardPorts`.

**Port visibility does NOT take effect automatically.** It must be set manually:
```bash
gh codespace ports visibility <codespace-name> 8001:public
```

---

## 8. Command Gateway Service

### 8.1 Location
`backend/scripts/lib/cmd_gateway.py`

### 8.2 Endpoints

| Endpoint | Method | Auth | Description |
|----------|--------|------|-------------|
| `/health` | GET | None | Health check |
| `/execute` | POST | X-Github-Token | Execute shell command |

### 8.3 Security

- Port 8765 is **PRIVATE** (not public)
- Authentication via `X-Github-Token` header matching Codespace session `GITHUB_TOKEN`
- Commands restricted to `/workspaces` directory
- 120s execution timeout
- 64KB output size limit per stream
- 1MB request body limit
- Audit logging (no token values)
- Auto-restart loop if process crashes

### 8.4 Startup

Started in `codespace-start.sh` with:
- Background process with PID file
- Restart-on-crash loop (checks every 5 seconds)
- Logs to `/tmp/dhira-cmd-gateway.log`

---

## 9. Session Management

### 9.1 Flow

1. **Fleet Manager** creates challenge: `POST /api/v1/infra/runners/{id}/session/challenge`
2. **Codespace** registers token: `POST /api/v1/infra/runners/{id}/session/register` (challenge + session_token + gateway_url)
3. **Fleet Manager** verifies: `POST /api/v1/infra/runners/{id}/session/verify`
4. **External client** gets status: `GET /api/v1/infra/runners/{id}/session/status`
5. **On restart**: `DELETE /api/v1/infra/runners/{id}/session` invalidates session

### 9.2 Token Storage

| Storage | What | Lifetime |
|---------|------|----------|
| DO memory (plaintext) | `session_token` | 30 min TTL |
| DO storage (hash) | `session_token_hash` | 30 min TTL |
| KV | Never stored | N/A |
| Supabase | Never stored | N/A |
| Logs | Never logged | N/A |

### 9.3 Challenge Lifecycle

- Challenge expires after 5 minutes
- Challenge invalidated immediately after successful use
- Session invalidated on Codespace restart
- Must re-register after restart

---

## 10. Auto-Update System

### 10.1 How It Works

Every time `codespace-start.sh` runs (on Codespace start):

1. **Configure git auth** (if `GITHUB_ADMIN_TOKEN` set)
2. **`git pull --ff-only`** from `[YOUR_GITHUB_REPO]`
3. **Detect SHA change** (compare before/after)
4. **If `pyproject.toml` changed**: Re-run `setup.sh` to reinstall dependencies
5. **If code changed**: Kill existing FastAPI, restart via `start.sh`
6. **If no changes**: Skip start if backend already healthy

### 10.2 Git Authentication

Two methods supported:

| Method | How | When |
|--------|-----|------|
| Codespace built-in `GITHUB_TOKEN` | Auto-injected by GitHub | Always available |
| `GITHUB_ADMIN_TOKEN` secret | Set in GitHub Codespaces secrets | For private repo access |

No GitHub collaborator invitation needed when using `GITHUB_ADMIN_TOKEN`.

### 10.3 Setting GITHUB_ADMIN_TOKEN

1. Go to GitHub Repository Settings → Codespaces → Secrets
2. Add new secret: `GITHUB_ADMIN_TOKEN`
3. Value: Your admin GitHub PAT
4. The `codespace-start.sh` script automatically configures git to use it

---

## 11. Environment Variables

### 11.1 Overview

DHIRA uses **two separate layers** for environment variables:

1. **Cloudflare Worker Secrets** — Stored in Cloudflare Workers, used by the Fleet Manager (control plane). These are **not** accessible from Codespace backend code.
2. **Codespace Environment Variables** — Set inside each running Codespace, used by the FastAPI backend **only at runtime**.

**All values are supplied at runtime. None are hardcoded in source code.**

**Database passwords are NOT Codespace env vars.** They are needed only for database migration/setup. Set them locally when running migrations, not as Codespace env vars.

---

### 11.2 Cloudflare Worker Secrets

These are set via `wrangler secret put` in `cloudflare/control-plane/`. They are used by the Fleet Manager Worker, not the Codespace backend.

| Secret | Example Value | Purpose |
|--------|---------------|---------|
| `GITHUB_TOKEN_1` | `[YOUR_GITHUB_TOKEN_1]` | Fleet Manager GitHub API (admin account) |
| `GITHUB_TOKEN_2` | `[YOUR_GITHUB_TOKEN_2]` | Fleet Manager GitHub API (deploy account) |
| `GITHUB_TOKEN_3` | `[YOUR_GITHUB_TOKEN_3]` | Fleet Manager GitHub API (additional deploy account) |
| `ADMIN_TOKEN` | `[YOUR_ADMIN_TOKEN]` | Control plane admin API auth |
| `VAULT_ENCRYPTION_KEY` | `[YOUR_VAULT_ENCRYPTION_KEY]` | AES-256-GCM credential vault master key |
| `GITHUB_CONFIG_ENCRYPTION_KEY` | `[YOUR_GITHUB_CONFIG_ENCRYPTION_KEY]` | GitHub admin config token encryption |
| `SUPABASE_URL` | `https://[YOUR_PROJECT].supabase.co` | Supabase project URL |
| `SUPABASE_ANON_KEY` | `[YOUR_SUPABASE_ANON_KEY]` | Supabase anon key |
| `SUPABASE_JWT_SECRET` | `[YOUR_SUPABASE_JWT_SECRET]` | Supabase JWT verification |
| `GOOGLE_OAUTH_CLIENT_ID` | `[YOUR_GOOGLE_OAUTH_CLIENT_ID]` | Google OAuth client ID |
| `GOOGLE_OAUTH_CLIENT_SECRET` | `[YOUR_GOOGLE_OAUTH_CLIENT_SECRET]` | Google OAuth client secret |
| `ADMIN_ALLOWED_EMAILS` | `[YOUR_ADMIN_ALLOWED_EMAILS]` | Admin email allowlist |
| `TIGRIS_ACCESS_KEY_ID` | `[YOUR_TIGRIS_ACCESS_KEY_ID]` | Tigris access key |
| `TIGRIS_SECRET_ACCESS_KEY` | `[YOUR_TIGRIS_SECRET_ACCESS_KEY]` | Tigris secret key |
| `TIGRIS_ENDPOINT` | `https://t3.storage.dev` | Tigris endpoint |
| `TIGRIS_REGION` | `auto` | Tigris region |
| `TIGRIS_BUCKET_PREFIX` | `[YOUR_TIGRIS_BUCKET_PREFIX]` | Tigris bucket prefix |
| `CLOUDFLARE_ACCOUNT_ID` | `[YOUR_CLOUDFLARE_ACCOUNT_ID]` | Cloudflare account ID |
| `CLOUDFLARE_API_TOKEN` | `[YOUR_CLOUDFLARE_API_TOKEN]` | Cloudflare API token |

#### Command to set all Cloudflare secrets:

```bash
cd [YOUR_PROJECT_ROOT]/cloudflare/control-plane

# GitHub PATs
printf '%s' '[YOUR_GITHUB_TOKEN_1]' | npx wrangler secret put GITHUB_TOKEN_1
printf '%s' '[YOUR_GITHUB_TOKEN_2]' | npx wrangler secret put GITHUB_TOKEN_2
printf '%s' '[YOUR_GITHUB_TOKEN_3]' | npx wrangler secret put GITHUB_TOKEN_3

# Admin auth
printf '%s' '[YOUR_ADMIN_TOKEN]' | npx wrangler secret put ADMIN_TOKEN

# Bootstrap material
printf '%s' '[YOUR_VAULT_ENCRYPTION_KEY]' | npx wrangler secret put VAULT_ENCRYPTION_KEY
printf '%s' '[YOUR_GITHUB_CONFIG_ENCRYPTION_KEY]' | npx wrangler secret put GITHUB_CONFIG_ENCRYPTION_KEY

# Supabase
printf '%s' '[YOUR_SUPABASE_JWT_SECRET]' | npx wrangler secret put SUPABASE_JWT_SECRET
printf '%s' '[YOUR_SUPABASE_URL]' | npx wrangler secret put SUPABASE_URL
printf '%s' '[YOUR_SUPABASE_ANON_KEY]' | npx wrangler secret put SUPABASE_ANON_KEY

# Google OAuth
printf '%s' '[YOUR_GOOGLE_OAUTH_CLIENT_ID]' | npx wrangler secret put GOOGLE_OAUTH_CLIENT_ID
printf '%s' '[YOUR_GOOGLE_OAUTH_CLIENT_SECRET]' | npx wrangler secret put GOOGLE_OAUTH_CLIENT_SECRET

# Tigris (external provider, NOT managed by Admin Panel)
printf '%s' '[YOUR_TIGRIS_ACCESS_KEY_ID]' | npx wrangler secret put TIGRIS_ACCESS_KEY_ID
printf '%s' '[YOUR_TIGRIS_SECRET_ACCESS_KEY]' | npx wrangler secret put TIGRIS_SECRET_ACCESS_KEY
printf '%s' '[YOUR_TIGRIS_ENDPOINT]' | npx wrangler secret put TIGRIS_ENDPOINT
printf '%s' '[YOUR_TIGRIS_REGION]' | npx wrangler secret put TIGRIS_REGION
printf '%s' '[YOUR_TIGRIS_BUCKET_PREFIX]' | npx wrangler secret put TIGRIS_BUCKET_PREFIX

# Cloudflare
printf '%s' '[YOUR_CLOUDFLARE_ACCOUNT_ID]' | npx wrangler secret put CLOUDFLARE_ACCOUNT_ID
printf '%s' '[YOUR_CLOUDFLARE_API_TOKEN]' | npx wrangler secret put CLOUDFLARE_API_TOKEN

# Admin emails
printf '%s' '[YOUR_ADMIN_ALLOWED_EMAILS]' | npx wrangler secret put ADMIN_ALLOWED_EMAILS

# Deploy
npx wrangler deploy
```

#### Verify all secrets are set:

```bash
cd [YOUR_PROJECT_ROOT]/cloudflare/control-plane
npx wrangler secret list
```

---

### 11.3 Codespace Environment Variables

These are set **inside each running Codespace** and used by the FastAPI backend **at runtime only**. They are **not** Cloudflare secrets.

#### Complete env file (`/tmp/dhira-env.sh`):

```bash
cat > /tmp/dhira-env.sh << "ENVEOF"
# ===== Control Plane (Fleet Manager) =====
export CONTROL_PLANE_URL=https://[YOUR_CONTROL_PLANE_URL]
export ADMIN_TOKEN=[YOUR_ADMIN_TOKEN]

# ===== Backend Runtime =====
export API_PORT=8001
export APP_ENVIRONMENT=production
export LOG_LEVEL=INFO
export BACKEND_AUTH_TOKEN_TTL_SECONDS=3600

# ===== Supabase (Direct Database Connection) =====
export SUPABASE_URL=https://[YOUR_SUPABASE_PROJECT].supabase.co
export SUPABASE_ANON_KEY=[YOUR_SUPABASE_ANON_KEY]
export SUPABASE_SERVICE_ROLE_KEY=[YOUR_SUPABASE_SERVICE_ROLE_KEY]
export SUPABASE_JWT_SECRET=[YOUR_SUPABASE_JWT_SECRET]
export SUPABASE_DATABASE_PASSWORD=[YOUR_SUPABASE_DATABASE_PASSWORD]
export SUPABASE_DB_POOLER_HOST=[YOUR_SUPABASE_DB_POOLER_HOST]
export DATABASE_URL=postgresql://postgres:[YOUR_SUPABASE_DATABASE_PASSWORD]@db.[YOUR_SUPABASE_PROJECT].supabase.co:5432/postgres
export NEXT_PUBLIC_SUPABASE_URL=https://[YOUR_SUPABASE_PROJECT].supabase.co

# ===== Tigris (NOT managed by Admin Panel - external provider) =====
export TIGRIS_ACCESS_KEY_ID=[YOUR_TIGRIS_ACCESS_KEY_ID]
export TIGRIS_SECRET_ACCESS_KEY=[YOUR_TIGRIS_SECRET_ACCESS_KEY]
export TIGRIS_ENDPOINT=[YOUR_TIGRIS_ENDPOINT]
export TIGRIS_REGION=[YOUR_TIGRIS_REGION]
export STORAGE_BACKEND=tigris
export TIGRIS_BUCKET_PREFIX=[YOUR_TIGRIS_BUCKET_PREFIX]

# ===== App =====
export NODE_ENV=production
export NEXT_PUBLIC_APP_URL=https://[YOUR_PAGES_URL]
export AUTH_REDIRECT_URL=https://[YOUR_PAGES_URL]/auth/callback
ENVEOF

source /tmp/dhira-env.sh
```

---

### 11.4 Decision Matrix: What Goes Where

| Variable | Cloudflare Secret | Codespace Env | Managed by Admin Panel | Reason |
|----------|-------------------|---------------|------------------------|--------|
| `GITHUB_TOKEN_1/2/3` | ✅ | ❌ | ❌ | Fleet Manager only |
| `ADMIN_TOKEN` | ✅ | ✅ | ❌ | Both Fleet Manager + Backend |
| `SUPABASE_URL` | ✅ | ✅ | ❌ | Fleet Manager verifies JWTs; Backend connects to DB |
| `SUPABASE_ANON_KEY` | ✅ | ✅ | ❌ | Both need it |
| `SUPABASE_JWT_SECRET` | ✅ | ✅ | ❌ | Both verify user JWTs |
| `GOOGLE_OAUTH_CLIENT_ID` | ✅ | ❌ | ❌ | Cloudflare Edge Worker only |
| `GOOGLE_OAUTH_CLIENT_SECRET` | ✅ | ❌ | ❌ | Cloudflare Edge Worker only |
| `ADMIN_ALLOWED_EMAILS` | ✅ | ✅ | ❌ | Both need it |
| `CLOUDFLARE_ACCOUNT_ID` | ✅ | ✅ | ❌ | Fleet Manager deploys; Backend may need |
| `CLOUDFLARE_API_TOKEN` | ✅ | ✅ | ❌ | Fleet Manager deploys; Backend may need |
| `TIGRIS_ACCESS_KEY_ID` | ✅ | ✅ | ❌ | **NOT managed by Admin Panel** — both Cloudflare + Backend |
| `TIGRIS_SECRET_ACCESS_KEY` | ✅ | ✅ | ❌ | **NOT managed by Admin Panel** — both Cloudflare + Backend |
| `TIGRIS_ENDPOINT` | ✅ | ✅ | ❌ | **NOT managed by Admin Panel** — both Cloudflare + Backend |
| `TIGRIS_REGION` | ✅ | ✅ | ❌ | **NOT managed by Admin Panel** — both Cloudflare + Backend |
| `TIGRIS_BUCKET_PREFIX` | ✅ | ✅ | ❌ | **NOT managed by Admin Panel** — both Cloudflare + Backend |
| `VAULT_ENCRYPTION_KEY` | ✅ | ❌ | ❌ | Only Fleet Manager |
| `GITHUB_CONFIG_ENCRYPTION_KEY` | ✅ | ❌ | ❌ | Only Fleet Manager |
| `NVIDIA_API_KEY` | ❌ | ❌ | ✅ | **Managed by Admin Panel** — stored in Supabase DB |
| `MCP_SECRET_ENCRYPTION_KEY` | ❌ | ❌ | ✅ | **Managed by Admin Panel** — stored in Supabase DB |

**Rule:**

| Layer | What Goes There | Example |
|-------|----------------|---------|
| **Cloudflare Worker Secrets** | Infrastructure credentials Fleet Manager needs | `GITHUB_TOKEN_1/2/3`, `ADMIN_TOKEN`, `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_JWT_SECRET`, `GOOGLE_OAUTH_*`, `ADMIN_ALLOWED_EMAILS`, `CLOUDFLARE_*`, `TIGRIS_*`, `VAULT_ENCRYPTION_KEY`, `GITHUB_CONFIG_ENCRYPTION_KEY` |
| **Codespace Env Vars** | Backend runtime needs directly | `CONTROL_PLANE_URL`, `ADMIN_TOKEN`, `API_PORT`, `APP_ENVIRONMENT`, `LOG_LEVEL`, `BACKEND_AUTH_TOKEN_TTL_SECONDS`, `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_JWT_SECRET`, `SUPABASE_DATABASE_PASSWORD`, `SUPABASE_DB_POOLER_HOST`, `DATABASE_URL`, `NEXT_PUBLIC_SUPABASE_URL`, `TIGRIS_ACCESS_KEY_ID`, `TIGRIS_SECRET_ACCESS_KEY`, `TIGRIS_ENDPOINT`, `TIGRIS_REGION`, `STORAGE_BACKEND`, `TIGRIS_BUCKET_PREFIX`, `NODE_ENV`, `NEXT_PUBLIC_APP_URL`, `AUTH_REDIRECT_URL` |
| **Admin Panel** | Stored in Supabase database, edited via UI | `NVIDIA_API_KEY`, `MCP_SECRET_ENCRYPTION_KEY`, any other app-level credentials |

**Key Rule:** `GITHUB_OAUTH_CLIENT_ID` and `GITHUB_OAUTH_CLIENT_SECRET` are Cloudflare Edge Worker **only** — NOT Codespace environment variables. The backend reads them via Supabase, not as env vars.

**Database password (`SUPABASE_DATABASE_PASSWORD`):** Needed only for database migration at setup time. **Do NOT set as a Codespace environment variable.** Set it locally when running migrations only.

---

### 11.5 Environment Setup Workflow (Step-by-Step)

#### Step 1: Write the env file inside the Codespace

Inside the running Codespace, create `/tmp/dhira-env.sh` with all required variables:

```bash
cat > /tmp/dhira-env.sh << "ENVEOF"
# ===== Control Plane (Fleet Manager) =====
export CONTROL_PLANE_URL=https://[YOUR_CONTROL_PLANE_URL]
export ADMIN_TOKEN=[YOUR_ADMIN_TOKEN]

# ===== Backend Runtime =====
export API_PORT=8001
export APP_ENVIRONMENT=production
export LOG_LEVEL=INFO
export BACKEND_AUTH_TOKEN_TTL_SECONDS=3600

# ===== Supabase (Database & Auth - External Provider) =====
export SUPABASE_URL=https://[YOUR_SUPABASE_PROJECT].supabase.co
export SUPABASE_ANON_KEY=[YOUR_SUPABASE_ANON_KEY]
export SUPABASE_SERVICE_ROLE_KEY=[YOUR_SUPABASE_SERVICE_ROLE_KEY]
export SUPABASE_JWT_SECRET=[YOUR_SUPABASE_JWT_SECRET]
export SUPABASE_DATABASE_PASSWORD=[YOUR_SUPABASE_DATABASE_PASSWORD]
export SUPABASE_DB_POOLER_HOST=[YOUR_SUPABASE_DB_POOLER_HOST]
export DATABASE_URL=postgresql://postgres:[YOUR_SUPABASE_DATABASE_PASSWORD]@db.[YOUR_SUPABASE_PROJECT].supabase.co:5432/postgres
export NEXT_PUBLIC_SUPABASE_URL=https://[YOUR_SUPABASE_PROJECT].supabase.co

# ===== Tigris (NOT managed by Admin Panel - external provider) =====
export TIGRIS_ACCESS_KEY_ID=[YOUR_TIGRIS_ACCESS_KEY_ID]
export TIGRIS_SECRET_ACCESS_KEY=[YOUR_TIGRIS_SECRET_ACCESS_KEY]
export TIGRIS_ENDPOINT=[YOUR_TIGRIS_ENDPOINT]
export TIGRIS_REGION=[YOUR_TIGRIS_REGION]
export STORAGE_BACKEND=tigris
export TIGRIS_BUCKET_PREFIX=[YOUR_TIGRIS_BUCKET_PREFIX]

# ===== App =====
export NODE_ENV=production
export NEXT_PUBLIC_APP_URL=https://[YOUR_PAGES_URL]
export AUTH_REDIRECT_URL=https://[YOUR_PAGES_URL]/auth/callback
ENVEOF

source /tmp/dhira-env.sh
```

#### Step 2: Source the env file

```bash
source /tmp/dhira-env.sh
```

Verify key variables:
```bash
echo "CONTROL_PLANE_URL=$CONTROL_PLANE_URL"
echo "API_PORT=$API_PORT"
echo "SUPABASE_URL=$SUPABASE_URL"
echo "STORAGE_BACKEND=$STORAGE_BACKEND"
echo "ADMIN_ALLOWED_EMAILS=$ADMIN_ALLOWED_EMAILS"
```

#### Step 3: Restart the backend with new env vars

Create and run `/tmp/start-backend.sh`:

```bash
cat > /tmp/start-backend.sh << "SCRIPTEOF"
#!/bin/bash
set -e
cd /workspaces/dhira/backend

# Kill existing backend
pkill -f "uvicorn app.main:app" 2>/dev/null || true
sleep 2

# Source all env vars
source /tmp/dhira-env.sh

echo "=== Starting backend ==="
echo "CONTROL_PLANE_URL=$CONTROL_PLANE_URL"
echo "API_PORT=$API_PORT"
echo "SUPABASE_URL=$SUPABASE_URL"
echo "STORAGE_BACKEND=$STORAGE_BACKEND"

# Start backend detached
nohup .venv/bin/python -m uvicorn app.main:app --host 0.0.0.0 --port 8001 --proxy-headers >> /tmp/dhira-backend.log 2>&1 </dev/null &
PID=$!
echo $PID > /tmp/dhira-backend.pid
disown $PID 2>/dev/null || true
echo "Backend PID: $PID"

# Wait for readiness
for i in $(seq 1 30); do
  if curl -s http://127.0.0.1:8001/health > /dev/null 2>&1; then
    echo "Backend is READY!"
    curl -s http://127.0.0.1:8001/health
    echo ""
    curl -s http://127.0.0.1:8001/ready
    echo ""
    exit 0
  fi
  sleep 2
done
echo "Backend failed to start"
tail -20 /tmp/dhira-backend.log
exit 1
SCRIPTEOF
chmod +x /tmp/start-backend.sh
bash /tmp/start-backend.sh
```

#### Step 4: Verify external access

```bash
# Backend health (public port)
curl https://[CODESPACE]-8001.app.github.dev/health

# Backend ready (public port)
curl https://[CODESPACE]-8001.app.github.dev/ready
```

Expected response:
```json
{"status":"ok","service":"dhira","version":"0.1.0","environment":"production"}
```

```json
{"status":"ready","database":"ok"}
```

#### Step 5: Register with Fleet Manager

Get the Codespace session token and register with Fleet Manager:

```bash
# Get session token from inside Codespace
GITHUB_TOKEN=$(env | grep GITHUB_TOKEN | cut -d= -f2)

# Create challenge
curl -X POST https://[CONTROL_PLANE_URL]/api/v1/infra/runners/[RUNNER_ID]/session/challenge   -H "Authorization: Bearer [ADMIN_TOKEN]"   -H "Content-Type: application/json"   -d '{"runner_id":"[RUNNER_ID]"}'

# Register session
curl -X POST https://[CONTROL_PLANE_URL]/api/v1/infra/runners/[RUNNER_ID]/session/register   -H "Authorization: Bearer [ADMIN_TOKEN]"   -H "Content-Type: application/json"   -d '{
    "runner_id":"[RUNNER_ID]",
    "challenge":"[CHALLENGE]",
    "session_token":"[GITHUB_TOKEN]",
    "command_gateway_url":"https://[CODESPACE]-8765.app.github.dev"
  }'

# Verify session
curl -X POST https://[CONTROL_PLANE_URL]/api/v1/infra/runners/[RUNNER_ID]/session/verify   -H "Authorization: Bearer [ADMIN_TOKEN]"   -H "Content-Type: application/json"   -d '{"runner_id":"[RUNNER_ID]"}'
```

#### Security Rules

- **Never print** environment variable values to console or logs
- **Never commit** env files to git
- **Never expose** tokens in error responses
- **Always use** `source` to load env vars, not `echo` or `cat` for values
- **Rotate** tokens regularly via GitHub UI
## 12. Security Model

### 12.1 Token Separation

| Token | Stored As | Used By | Never Exposed To |
|-------|-----------|---------|------------------|
| `GITHUB_TOKEN_N` | Cloudflare Worker Secret | Fleet Manager (GitHub API) | Frontend, Codespace runtime, Customer APIs |
| Codespace `GITHUB_TOKEN` | Codespace session (DO memory) | Command gateway auth | Logs, errors, public responses |
| `ADMIN_TOKEN` | Cloudflare Worker Secret | Control plane admin API | Frontend |
| `BACKEND_AUTH_TOKEN` | Short-lived, hash-only in DO | Client→Backend auth | Plaintext in logs |
| `CONTROL_SIGNING_KEY` | Cloudflare Worker Secret | Ed25519 assertions | Plaintext |

### 12.2 Network Security

- Chat/SSE/inference traffic: **Direct client-to-Codespace** (never proxied by Workers)
- Command gateway port 8765: **Private** (requires X-Github-Token)
- Backend port 8001: **Public** (after manual visibility setting)
- Edge Worker blocks: chat, messages, agent-runs, inference, internal scheduler

### 12.3 Admin Access

- Controlled by `ADMIN_ALLOWED_EMAILS` allowlist
- Admin endpoints require `Authorization: Bearer <ADMIN_TOKEN>` or verified Supabase JWT
- Repository-admin GitHub account cannot deploy Codespaces
- All actions audited through operation tracking

---

## 13. Testing and Verification

### 13.1 Test Suites

| Category | Command | Expected |
|----------|---------|----------|
| Backend | `cd backend && python -m pytest -q` | All passed |
| Flutter | `cd flutter && flutter test` | All passed |
| Edge Worker | `cd cloudflare/edge-worker && node --test test/*.test.mjs` | All passed |
| Control Plane | `cd cloudflare/control-plane && node --test test/*.test.mjs` | All passed |

### 13.2 Manual Verification Steps

1. Create Codespace from `[YOUR_GITHUB_REPO]`
2. Set `GITHUB_ADMIN_TOKEN` Codespace secret
3. Set port 8001 to public: `gh codespace ports visibility <cs> 8001:public`
4. Test backend: `curl https://<cs>-8001.app.github.dev/health`
5. Get session token: `env | grep GITHUB_TOKEN`
6. Test gateway: `curl -H "X-Github-Token: <token>" https://<cs>-8765.app.github.dev/health`
7. Test command: `curl -H "X-Github-Token: <token>" -d '{"command":"pwd"}' https://<cs>-8765.app.github.dev/execute`
8. Register with Fleet Manager via session API
9. Test `codespace_execute` agent tool through backend

---

## 14. Deployment Steps

### 14.1 Prerequisites

- Cloudflare account with Workers enabled
- GitHub repository
- Supabase project
- Tigris bucket (optional, for object storage)
- Flutter SDK (for web build)

### 14.2 Deploy Control Plane

```bash
cd cloudflare/control-plane

# Set secrets (replace with your values)
printf '%s' '[YOUR_GITHUB_TOKEN_1]' | npx wrangler secret put GITHUB_TOKEN_1
printf '%s' '[YOUR_GITHUB_TOKEN_2]' | npx wrangler secret put GITHUB_TOKEN_2
printf '%s' '[YOUR_GITHUB_TOKEN_3]' | npx wrangler secret put GITHUB_TOKEN_3
printf '%s' '[YOUR_ADMIN_TOKEN]' | npx wrangler secret put ADMIN_TOKEN
printf '%s' '[YOUR_SUPABASE_JWT_SECRET]' | npx wrangler secret put SUPABASE_JWT_SECRET
# ... set other secrets

# Deploy
npx wrangler deploy
```

### 14.3 Deploy Edge Worker

```bash
cd cloudflare/edge-worker

# Set secrets
printf '%s' '[YOUR_GOOGLE_OAUTH_CLIENT_ID]' | npx wrangler secret put GOOGLE_OAUTH_CLIENT_ID
printf '%s' '[YOUR_GOOGLE_OAUTH_CLIENT_SECRET]' | npx wrangler secret put GOOGLE_OAUTH_CLIENT_SECRET
# ... set other secrets

# Deploy
npx wrangler deploy
```

### 14.4 Configure GitHub Admin Config

```bash
curl -X PUT https://[YOUR_CONTROL_PLANE_URL]/api/v1/infra/github/config \
  -H "Authorization: Bearer [YOUR_ADMIN_TOKEN]" \
  -H "Content-Type: application/json" \
  -d '{"admin_login":"[YOUR_GITHUB_LOGIN]","repository":"[YOUR_REPO]","email":"[YOUR_EMAIL]","token":"[YOUR_ADMIN_TOKEN]"}'
```

### 14.5 Register Deploy Accounts

```bash
# Register each deploy account
curl -X POST https://[YOUR_CONTROL_PLANE_URL]/api/v1/infra/accounts \
  -H "Authorization: Bearer [YOUR_ADMIN_TOKEN]" \
  -H "Content-Type: application/json" \
  -d '{"pat_index":2}'
```

### 14.6 Build and Deploy Flutter

```bash
cd flutter

PUB_CACHE=/tmp/opencode/pub-cache \
GIT_CONFIG_COUNT=1 \
GIT_CONFIG_KEY_0=safe.directory \
GIT_CONFIG_VALUE_0=/google/flutter \
/google/flutter/bin/flutter build web \
  --release \
  -o /tmp/opencode/work/flutter-build/web \
  --base-href /app/ \
  --dart-define=CONTROL_PLANE_URL=https://[YOUR_CONTROL_PLANE_URL] \
  --dart-define=NEXT_PUBLIC_SUPABASE_URL=[...] \
  --dart-define=SUPABASE_ANON_KEY=[...] \
  --dart-define=GOOGLE_OAUTH_CLIENT_ID=[...]

# Deploy to Cloudflare Pages
npx wrangler pages deploy /tmp/opencode/work/flutter-build/web --project-name=dhira
```

### 14.7 Set GITHUB_ADMIN_TOKEN Codespace Secret

1. Go to GitHub: `[YOUR_GITHUB_REPO]` → Settings → Codespaces → Secrets
2. Add `GITHUB_ADMIN_TOKEN` = your admin GitHub PAT
3. This enables `git pull` from private repo on Codespace start

---

## 15. Git Credentials Strategy

### 15.1 Three Separate Systems

```
┌─────────────────────────────────────────────────────────────┐
│ 1. Cloudflare Worker GitHub PATs                            │
│    Stored as: GITHUB_TOKEN_1, GITHUB_TOKEN_2, GITHUB_TOKEN_3│
│    Used by: Fleet Manager for GitHub API (create/manage CS) │
│    Never exposed to: Frontend, Codespace runtime            │
├─────────────────────────────────────────────────────────────┤
│ 2. Codespace Built-in GITHUB_TOKEN                          │
│    Auto-injected by GitHub (ghu_*)                          │
│    Used by: Command gateway auth (X-Github-Token)           │
│    Never exposed to: Fleet Manager, logs, public responses  │
├─────────────────────────────────────────────────────────────┤
│ 3. Admin GitHub Token (GITHUB_ADMIN_TOKEN)                  │
│    Set as: Codespace secret (GitHub UI)                     │
│    Used by: git pull from private repo on Codespace start   │
│    Never exposed to: Fleet Manager, logs, frontend          │
└─────────────────────────────────────────────────────────────┘
```

### 15.2 Admin Account Rules

| Allowed | Not Allowed |
|---------|-------------|
| `git pull` from repository | Provisioning Codespaces |
| Repository admin access | Deploying Codespaces |
| Repository management | Being a deploy account |

### 15.3 Deploy Account Rules

| Allowed | Not Allowed |
|---------|-------------|
| Create/start/stop Codespaces | Being the admin account |
| Push+triage to repository | Circumventing GitHub limits |
| Repository access verification | Creating unnecessary Codespaces |

---

## 16. Port Configuration

| Port | Service | Visibility | Auth | Purpose |
|------|---------|------------|------|---------|
| 8001 | FastAPI Backend | Public | X-Backend-Auth-Token | Main API |
| 8765 | Command Gateway | Private | X-Github-Token | Remote command execution |

### 16.1 Port 8001 Setup

1. Add `8001` to `forwardPorts` in `devcontainer.json`
2. Set `visibility: "public"` in `portsAttributes`
3. Set `API_PORT=8001` in `remoteEnv`
4. **Manually** set visibility: `gh codespace ports visibility <cs> 8001:public`

### 16.2 Port 8765 Setup

1. Add `8765` to `forwardPorts` in `devcontainer.json`
2. Set `visibility: "private"` in `portsAttributes`
3. Authenticate with `X-Github-Token: <codespace-session-token>`

---

## 17. Files Changed in Implementation

| File | Change |
|------|--------|
| `cloudflare/control-plane/src/fleet_sessions.ts` | **New** - Session management DO routes |
| `cloudflare/control-plane/src/types.ts` | Added session fields to `RunnerState`, stripped from `publicRunner()` |
| `cloudflare/control-plane/src/fleet_do.ts` | Wired `fleet_sessions` into handler chain |
| `cloudflare/control-plane/src/index.ts` | Added session API endpoints |
| `backend/scripts/lib/cmd_gateway.py` | **New** - Command gateway HTTP service |
| `backend/scripts/codespace-start.sh` | Added git auth, auto-update, gateway startup |
| `backend/app/services/tools.py` | Added `builtin:codespace_execute` tool |
| `.devcontainer/devcontainer.json` | Added ports 8765, 8001; documented GITHUB_ADMIN_TOKEN |

---

## 18. Support

For questions about this implementation:
- Check `agent.md` for current state and live URLs
- Check `CLOUDFLARE_MIGRATION_PLAN.md` for migration status
- Check `cloudflare/control-plane/README.md` for control plane runbook
- Check `cloudflare/edge-worker/README.md` for edge worker runbook
- Check `backend/README.md` for FastAPI runbook
- Check `flutter/README.md` for Flutter runbook