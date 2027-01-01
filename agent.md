# Agent.md — Dhira Project

## Current State (last completed work)

### Git / Repository
- Git repo initialized at `/home/limitlessjourney829/dhira` on branch `main`
- Remote: `origin` → `https://github.com/adittaya/dhira.git` (**PUBLIC**)
- All code committed and pushed
- **Actual variables folder `environmental-variable/environmental-variable/` is gitignored and NOT committed**
- **Real env files in workspace root are gitignored** (see below)
- Cloudflare CLI and Tigris CLI are already logged in

### DeepSeek Harness Inspection (reference, cloned to /tmp/opencode/deepseek-harness — TEMP only)
- **Location**: `/tmp/opencode/deepseek-harness` (temporary, NOT the project workspace)
- **Package manager**: pnpm v11.28.5, workspace
- **Runtime**: Node.js `^24.22.3 || >=26.13.1`, ESM, TypeScript
- **Framework**: Cordis (vendored plugin framework)
- **Apps**: `cli` (dsh bin), `web` (Vite frontend), `desktop` (Electron)
- **Key patterns**: Cordis Service base class, declaration merging, `ctx.effect()`/`ctx.on()`

### Build Status
- **TypeScript compiles successfully** (`pnpm run build`)
- Build output goes to `dist/` in each package (gitignored)

## Project Structure (workspace: /home/limitlessjourney829/dhira)

```
dhira/
├── agent.md                                  <-- this file (keep updated)
├── .gitignore                                <-- ignores env vars, dist/, node_modules/
├── .env.example                              <-- shared backend env placeholders
├── .env.render.example                       <-- Render-only env placeholders
├── .env.codespace.example                    <-- Codespace env placeholders
├── .env.cloudflare.example                   <-- Cloudflare OAuth env placeholders
├── render.yaml                               <-- Render deployment config
├── .devcontainer/devcontainer.json           <-- Codespace dev container config
├── package.json                              <-- root pnpm workspace
├── pnpm-workspace.yaml                       <-- workspace package globs
├── environmental-variable/
│   ├── environmental-variable/               <-- ACTUAL .env files (GITIGNORED)
│   └── environmental-variable-example/       <-- .env.example files (committed)
├── packages/
│   ├── dhira-brand/                          <-- Branded type utility
│   ├── dhira-cordis/                         <-- Minimal Cordis-compatible shim
│   ├── dhira-error/                          <-- HarnessError class
│   ├── dhira-shared/                         <-- Shared types, Supabase client, Tigris client
│   ├── dhira-worker-registry/                <-- Worker registry Cordis plugin
│   ├── dhira-health-monitor/                 <-- Health monitor Cordis plugin
│   ├── dhira-codespace-manager/              <-- Codespace lifecycle Cordis plugin
│   ├── dhira-traffic-router/                 <-- Traffic router Cordis plugin
│   └── dhira-tigris-storage/                 <-- Tigris storage Cordis plugin
├── apps/
│   ├── dhira-backend/                        <-- Main backend app (HTTP server + plugin composition)
│   └── dhira-web/                            <-- Vite + React frontend (DeepSeek Harness style + Dhira branding)
├── scripts/
│   └── build-frontend.sh                     <-- Frontend build script
├── functions/
│   └── _middleware.ts                        <-- Cloudflare Pages middleware
├── .github/
│   └── workflows/
│       └── codespace-url-update.yml          <-- GitHub Action for URL auto-sync
└── environmental-variable/
    └── environmental-variable-example/
        └── github-actions.env.example        <-- GitHub Actions secrets placeholders
```

## Rules (strict)

1. **Cloudflare CLI** — `wrangler` for Cloudflare work. Google OAuth only. `GOOGLE_CLIENT_ID`/`GOOGLE_CLIENT_SECRET` NEVER in Render or Codespaces.
2. **Tigris CLI** — storage provider. Already logged in. Direct browser-to-Tigris via presigned URLs preferred.
3. **Home disk space limited** — ALL builds, tests, artifacts in temp dir (`/tmp/opencode/...` or `mktemp -d`). Never build in home/workspace disk.
4. **Actual variables never commit** — `environmental-variable/environmental-variable/` stays gitignored. Only `.env.example` committed.
5. **Update agent.md** — whenever work progresses, update this file so it can continue from exactly where it stopped.
6. **No Python backend** — TypeScript/Node.js only, extending DeepSeek Harness patterns.
7. **Never commit real tokens or secrets** — `.env.example` with placeholders only.
8. **Supabase is central coordination DB** — worker registry, task queue, health, URLs, auth.
9. **Render is central controller + fallback backend** — manages Codespace fleet via GitHub API tokens.
10. **Admin token is precious** — `GITHUB_ADMIN_TOKEN` only for backend repo access (`adittaya/dhira`), NEVER for Codespace creation
11. **One Codespace per GitHub account** in production. Testing: unlimited OK. Finalize: delete unused Codespaces.
12. **Codespace URLs are dynamic** — change on restart/recreate. Must be synced via GitHub Action auto-sync.
13. **No collaboration between accounts** — each Codespace account has its own `dhira` repo copy
14. **Python scripts run in temp dir** — never in home/workspace disk
15. **Never print token values** — only variable names and IDs

## Real Environment Variable Handling (secure)

### Real env files in workspace root (gitignored, never committed)
The following real env files exist in the workspace root and contain actual tokens/secrets.
They are **never read for their values** and **never committed**:

- `SUPABASE.env` — DATABASE_PASSWORD, NEXT_PUBLIC_SUPABASE_URL, NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY, SUPABASE_ACCESS_TOKEN
- `SUPABASE_CLI_ACCESS_TOKEN.env` — SUPABASE_ACCESS_TOKEN
- `TIGRIS_STORAGE.env` — TIGRIS_STORAGE_ACCESS_KEY_ID, TIGRIS_STORAGE_SECRET_ACCESS_KEY, TIGRIS_STORAGE_ENDPOINT
- `render_access_token.env` — RENDER_ACCESS_TOKEN
- `GITHUB_AND_CODESPACE.env` — GITHUB_ADMIN_TOKEN, CODESPACE_1_GITHUB_TOKEN, CODESPACE_2_GITHUB_TOKEN
- `CLOUDFLARE.env` — CLOUDFLARE_API_TOKEN, CLOUDFLARE_ACCOUNT_ID

All are covered by `*.env` in `.gitignore`.

### .env file (created locally, gitignored, permissions 600)
A `.env` file was created in the workspace root with real values filled in from the root env files.
It was created using a Python script that:
1. Reads real env files into memory (values never printed)
2. Maps real variable names to `.env.example` placeholder names
3. Writes `.env` with real values (file permissions set to `600` — owner read/write only)
4. Does NOT print any token values to stdout/stderr

`.env` is gitignored and will never be committed.

Variable name mapping used:
| Real env var | .env.example placeholder |
|-------------|-------------------------|
| NEXT_PUBLIC_SUPABASE_URL | SUPABASE_URL |
| NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY | SUPABASE_ANON_KEY |
| SUPABASE_ACCESS_TOKEN | SUPABASE_SERVICE_ROLE_KEY |
| TIGRIS_STORAGE_ACCESS_KEY_ID | TIGRIS_ACCESS_KEY_ID |
| TIGRIS_STORAGE_SECRET_ACCESS_KEY | TIGRIS_SECRET_ACCESS_KEY |
| TIGRIS_STORAGE_ENDPOINT | TIGRIS_ENDPOINT |
| RENDER_ACCESS_TOKEN | GITHUB_ADMIN_TOKEN |

---

# Codespace Environmental Variable Setup — Complete Working Guide

## Overview
Codespaces need environmental variables to authenticate git pull from the `adittaya/dhira` repo and to run the Dhira backend. This guide covers setting up all required Codespace secrets and creating new Codespaces.

## Prerequisites

Before creating Codespaces, all Codespace secrets must be set. Without them, `git pull` from the repo will fail during Codespace startup.

---

## Step 1: Verify Environmental Variable Files (6 files in root)

Run this Python command to check variable names only (**never values**):

```bash
python3 << 'PYEOF'
import os, glob
for env_file in sorted(glob.glob('/home/limitlessjourney829/dhira/*.env')):
    print(f"--- {os.path.basename(env_file)} ---")
    with open(env_file) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith('#') and '=' in line:
                print(f"  Variable: {line.split('=',1)[0].strip()}")
    print()
PYEOF
```

**Expected output (variable names only):**

| File | Variables |
|------|-----------|
| `CLOUDFLARE.env` | `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` |
| `GITHUB_AND_CODESPACE.env` | `GITHUB_ADMIN_TOKEN`, `CODESPACE_1_GITHUB_TOKEN`, `CODESPACE_2_GITHUB_TOKEN` |
| `SUPABASE.env` | `DATABASE_PASSWORD`, `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_ACCESS_TOKEN` |
| `SUPABASE_CLI_ACCESS_TOKEN.env` | `SUPABASE_ACCESS_TOKEN` |
| `TIGRIS_STORAGE.env` | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_ENDPOINT_URL_S3`, `AWS_ENDPOINT_URL_IAM`, `AWS_REGION`, `AWS_BUCKET_NAME` |
| `render_access_token.env` | `RENDER_ACCESS_TOKEN`, `SERVICE_ID`, `RENDER_BACKEND_URL` |

All files are gitignored (`*.env` pattern in `.gitignore`).

---

## Step 2: Set Codespace Secrets on Both Repos

### Required Codespace Secrets

Set these as **repository-level Codespace secrets** on both `rotarota990/dhira` and `ritamgaming829-spec/dhira`:

| Secret Name | Source File | Purpose |
|-------------|-------------|---------|
| `SUPABASE_URL` | `SUPABASE.env` | Supabase project URL |
| `SUPABASE_ANON_KEY` | `SUPABASE.env` | Supabase anon key |
| `SUPABASE_SERVICE_ROLE_KEY` | `SUPABASE.env` | Supabase service role key (server-side) |
| `TIGRIS_ENDPOINT` | `TIGRIS_STORAGE.env` | Tigris S3 endpoint |
| `TIGRIS_ACCESS_KEY_ID` | `TIGRIS_STORAGE.env` | Tigris access key ID |
| `TIGRIS_SECRET_ACCESS_KEY` | `TIGRIS_STORAGE.env` | Tigris secret access key |
| `TIGRIS_BUCKET` | `TIGRIS_STORAGE.env` | Tigris bucket name (`dhira-bucket`) |
| `TIGRIS_PRESIGNED_URL_EXPIRY_SECONDS` | `.env` | Presigned URL expiry (default: 900) |
| `ENVIRONMENT_TYPE` | `.env` | Set to `codespace` |
| `PORT` | `.env` | Set to `8001` |
| `HOST` | `.env` | Set to `0.0.0.0` |
| `APP_ENV` | `.env` | Set to `production` |
| `WORKER_HEARTBEAT_EXPIRY_MS` | `.env` | Worker heartbeat expiry (default: 180000) |
| `WORKER_HEALTH_CHECK_INTERVAL_MS` | `.env` | Health check interval (default: 30000) |
| `WORKER_LEASE_DURATION_MS` | `.env` | Worker lease duration (default: 300000) |
| `HEARTBEAT_INTERVAL_MS` | `.env` | Heartbeat interval (default: 30000) |
| `TRAFFIC_SELECTION_STRATEGY` | `.env` | Traffic selection strategy (default: `render-first`) |
| `PREFER_CODESPACES` | `.env` | Set to `true` |
| `GITHUB_REPOSITORY_OWNER` | `.env` | Set to `adittaya` |
| `GITHUB_REPOSITORY_NAME` | `.env` | Set to `dhira` |
| `GITHUB_REPOSITORY_URL` | `.env` | Set to `https://github.com/adittaya/dhira.git` |

### Python Command to Set Secrets (never prints token values)

Run this for **each Codespace account** (rotarota990 and ritamgaming829-spec):

```bash
python3 << 'PYEOF'
import os, subprocess, json, base64
from nacl.public import SealedBox, PublicKey
import nacl.encoding

def load_env_file(filename):
    values = {}
    path = os.path.join(os.getcwd(), filename)
    if not os.path.exists(path): return values
    with open(path) as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith('#') or '=' not in line: continue
            key, _, val = line.partition('=')
            values[key.strip()] = val.strip().strip('"').strip("'")
    return values

# Load env files
env = load_env_file('.env')                    # Runtime config values
github_env = load_env_file('GITHUB_AND_CODESPACE.env')  # GitHub tokens

codespace_token = github_env.get('CODESPACE_1_GITHUB_TOKEN', '')  # or CODESPACE_2_GITHUB_TOKEN
repo_owner = 'rotarota990'  # or 'ritamgaming829-spec'
repo_name = 'dhira'

if not codespace_token:
    raise SystemExit('CODESPACE token not found')

# Authenticate as the Codespace account owner
subprocess.run(['gh', 'auth', 'login', '--with-token'],
    input=codespace_token, capture_output=True, text=True)

# Step 1: Get repository public key
result = subprocess.run(
    ['gh', 'api', f'/repos/{repo_owner}/{repo_name}/codespaces/secrets/public-key'],
    capture_output=True, text=True,
    env={**os.environ, 'GH_TOKEN': codespace_token}
)
if result.returncode != 0:
    raise SystemExit(f'Failed to get public key: {result.stderr[:200]}')

pubkey_data = json.loads(result.stdout)
key_id = pubkey_data['key_id']
public_key_b64 = pubkey_data['key']

# Step 2: Encrypt each secret value using LibSodium SealedBox
public_key = PublicKey(public_key_b64.encode(), encoder=nacl.encoding.Base64Encoder)
sealed_box = SealedBox(public_key)

# Set each secret
secrets_to_set = {
    'SUPABASE_URL': env.get('SUPABASE_URL', ''),
    'SUPABASE_ANON_KEY': env.get('SUPABASE_ANON_KEY', ''),
    'SUPABASE_SERVICE_ROLE_KEY': env.get('SUPABASE_SERVICE_ROLE_KEY', ''),
    'TIGRIS_ENDPOINT': env.get('TIGRIS_ENDPOINT', ''),
    'TIGRIS_ACCESS_KEY_ID': env.get('TIGRIS_ACCESS_KEY_ID', ''),
    'TIGRIS_SECRET_ACCESS_KEY': env.get('TIGRIS_SECRET_ACCESS_KEY', ''),
    'TIGRIS_BUCKET': env.get('TIGRIS_BUCKET', ''),
    'ENVIRONMENT_TYPE': env.get('ENVIRONMENT_TYPE', 'codespace'),
    'PORT': env.get('PORT', '8001'),
    'HOST': env.get('HOST', '0.0.0.0'),
    'APP_ENV': env.get('APP_ENV', 'production'),
    'WORKER_HEARTBEAT_EXPIRY_MS': env.get('WORKER_HEARTBEAT_EXPIRY_MS', '180000'),
    'WORKER_HEALTH_CHECK_INTERVAL_MS': env.get('WORKER_HEALTH_CHECK_INTERVAL_MS', '30000'),
    'WORKER_LEASE_DURATION_MS': env.get('WORKER_LEASE_DURATION_MS', '300000'),
    'HEARTBEAT_INTERVAL_MS': env.get('HEARTBEAT_INTERVAL_MS', '30000'),
    'TRAFFIC_SELECTION_STRATEGY': env.get('TRAFFIC_SELECTION_STRATEGY', 'render-first'),
    'PREFER_CODESPACES': env.get('PREFER_CODESPACES', 'true'),
    'TIGRIS_PRESIGNED_URL_EXPIRY_SECONDS': env.get('TIGRIS_PRESIGNED_URL_EXPIRY_SECONDS', '900'),
    'GITHUB_REPOSITORY_OWNER': env.get('GITHUB_REPOSITORY_OWNER', 'adittaya'),
    'GITHUB_REPOSITORY_NAME': env.get('GITHUB_REPOSITORY_NAME', 'dhira'),
    'GITHUB_REPOSITORY_URL': env.get('GITHUB_REPOSITORY_URL', 'https://github.com/adittaya/dhira.git'),
}

for var_name, var_value in secrets_to_set.items():
    if not var_value:
        continue
    encrypted = sealed_box.encrypt(var_value.encode())
    encrypted_value = base64.b64encode(encrypted).decode()
    result = subprocess.run(
        ['gh', 'api', '-X', 'PUT',
         f'/repos/{repo_owner}/{repo_name}/codespaces/secrets/{var_name}',
         '-f', f'encrypted_value={encrypted_value}',
         '-f', f'key_id={key_id}'],
        capture_output=True, text=True,
        env={**os.environ, 'GH_TOKEN': codespace_token}
    )
    if result.returncode == 0:
        print(f'{repo_owner}/{repo_name}: {var_name} set')
    else:
        print(f'{repo_owner}/{repo_name}: {var_name} FAILED: {result.stderr[:100]}')

print(f'\nDone setting Codespace secrets on {repo_owner}/{repo_name}.')
PYEOF
```

**Run for both accounts:**
- Account 1: `repo_owner = 'rotarota990'`, use `CODESPACE_1_GITHUB_TOKEN`
- Account 2: `repo_owner = 'ritamgaming829-spec'`, use `CODESPACE_2_GITHUB_TOKEN`

**Verify secrets are set:**
```bash
# Authenticate as each account owner
gh auth login --with-token  # paste CODESPACE_1_GITHUB_TOKEN or CODESPACE_2_GITHUB_TOKEN

# List secrets
gh api /repos/rotarota990/dhira/codespaces/secrets
gh api /repos/ritamgaming829-spec/dhira/codespaces/secrets
```

**Expected:** Both repos show all secrets listed (20+ secrets each).

---

## Codespace Environmental Variable Setup — Complete Working Guide

## Overview
Codespaces need environmental variables to run the Dhira backend. Since the repository is **PUBLIC**, `git pull` works without authentication. The key requirement is setting all Supabase/Tigris/Runtime env vars as Codespace secrets so the backend can start properly.

---

## Step 1: Verify Environmental Variable Files (6 files in root)

Run this Python command to check variable names only (**never values**):

```bash
python3 << 'PYEOF'
import os, glob
for env_file in sorted(glob.glob('/home/limitlessjourney829/dhira/*.env')):
    print(f"--- {os.path.basename(env_file)} ---")
    with open(env_file) as f:
        for line in f:
            line = line.strip()
            if line and not line.startswith('#') and '=' in line:
                print(f"  Variable: {line.split('=',1)[0].strip()}")
    print()
PYEOF
```

**Expected output (variable names only):**

| File | Variables |
|------|-----------|
| `CLOUDFLARE.env` | `CLOUDFLARE_API_TOKEN`, `CLOUDFLARE_ACCOUNT_ID` |
| `GITHUB_AND_CODESPACE.env` | `GITHUB_ADMIN_TOKEN`, `CODESPACE_1_GITHUB_TOKEN`, `CODESPACE_2_GITHUB_TOKEN` |
| `SUPABASE.env` | `DATABASE_PASSWORD`, `NEXT_PUBLIC_SUPABASE_URL`, `NEXT_PUBLIC_SUPABASE_PUBLISHABLE_KEY`, `SUPABASE_SERVICE_ROLE_KEY`, `SUPABASE_ACCESS_TOKEN` |
| `SUPABASE_CLI_ACCESS_TOKEN.env` | `SUPABASE_ACCESS_TOKEN` |
| `TIGRIS_STORAGE.env` | `AWS_ACCESS_KEY_ID`, `AWS_SECRET_ACCESS_KEY`, `AWS_ENDPOINT_URL_S3`, `AWS_ENDPOINT_URL_IAM`, `AWS_REGION`, `AWS_BUCKET_NAME` |
| `render_access_token.env` | `RENDER_ACCESS_TOKEN`, `SERVICE_ID`, `RENDER_BACKEND_URL` |

All files are gitignored (`*.env` pattern in `.gitignore`).

---

## Step 2: Set Codespace Secrets on Both Repos

### Required Codespace Secrets

Set these as **repository-level Codespace secrets** on both `rotarota990/dhira` and `ritamgaming829-spec/dhira`:

| Secret Name | Source File | Purpose |
|-------------|-------------|---------|
| `SUPABASE_URL` | `SUPABASE.env` | Supabase project URL |
| `SUPABASE_ANON_KEY` | `SUPABASE.env` | Supabase anon key |
| `SUPABASE_SERVICE_ROLE_KEY` | `SUPABASE.env` | Supabase service role key (server-side) |
| `TIGRIS_ENDPOINT` | `TIGRIS_STORAGE.env` | Tigris S3 endpoint |
| `TIGRIS_ACCESS_KEY_ID` | `TIGRIS_STORAGE.env` | Tigris access key ID |
| `TIGRIS_SECRET_ACCESS_KEY` | `TIGRIS_STORAGE.env` | Tigris secret access key |
| `TIGRIS_BUCKET` | `TIGRIS_STORAGE.env` | Tigris bucket name (`dhira-bucket`) |
| `TIGRIS_PRESIGNED_URL_EXPIRY_SECONDS` | `.env` | Presigned URL expiry (default: 900) |
| `ENVIRONMENT_TYPE` | `.env` | Set to `codespace` |
| `PORT` | `.env` | Set to `8001` |
| `HOST` | `.env` | Set to `0.0.0.0` |
| `APP_ENV` | `.env` | Set to `production` |
| `WORKER_HEARTBEAT_EXPIRY_MS` | `.env` | Worker heartbeat expiry (default: 180000) |
| `WORKER_HEALTH_CHECK_INTERVAL_MS` | `.env` | Health check interval (default: 30000) |
| `WORKER_LEASE_DURATION_MS` | `.env` | Worker lease duration (default: 300000) |
| `HEARTBEAT_INTERVAL_MS` | `.env` | Heartbeat interval (default: 30000) |
| `TRAFFIC_SELECTION_STRATEGY` | `.env` | Traffic selection strategy (default: `render-first`) |
| `PREFER_CODESPACES` | `.env` | Set to `true` |
| `GITHUB_REPOSITORY_OWNER` | `.env` | Set to `adittaya` |
| `GITHUB_REPOSITORY_NAME` | `.env` | Set to `dhira` |
| `GITHUB_REPOSITORY_URL` | `.env` | Set to `https://github.com/adittaya/dhira.git` |

### Python Command to Set Secrets (never prints token values)

Run this for **each Codespace account** (rotarota990 and ritamgaming829-spec):

```bash
python3 << 'PYEOF'
import os, subprocess, json, base64
from nacl.public import SealedBox, PublicKey
import nacl.encoding

def load_env_file(filename):
    values = {}
    path = os.path.join(os.getcwd(), filename)
    if not os.path.exists(path): return values
    with open(path) as fh:
        for line in fh:
            line = line.strip()
            if not line or line.startswith('#') or '=' not in line: continue
            key, _, val = line.partition('=')
            values[key.strip()] = val.strip().strip('"').strip("'")
    return values

env = load_env_file('.env')
github_env = load_env_file('GITHUB_AND_CODESPACE.env')

codespace_token = github_env.get('CODESPACE_1_GITHUB_TOKEN', '')  # or CODESPACE_2_GITHUB_TOKEN
repo_owner = 'rotarota990'  # or 'ritamgaming829-spec'
repo_name = 'dhira'

if not codespace_token:
    raise SystemExit('CODESPACE token not found')

subprocess.run(['gh', 'auth', 'login', '--with-token'],
    input=codespace_token, capture_output=True, text=True)

result = subprocess.run(
    ['gh', 'api', f'/repos/{repo_owner}/{repo_name}/codespaces/secrets/public-key'],
    capture_output=True, text=True,
    env={**os.environ, 'GH_TOKEN': codespace_token}
)
if result.returncode != 0:
    raise SystemExit(f'Failed to get public key: {result.stderr[:200]}')

pubkey_data = json.loads(result.stdout)
key_id = pubkey_data['key_id']
public_key_b64 = pubkey_data['key']

public_key = PublicKey(public_key_b64.encode(), encoder=nacl.encoding.Base64Encoder)
sealed_box = SealedBox(public_key)

secrets_to_set = {
    'SUPABASE_URL': env.get('SUPABASE_URL', ''),
    'SUPABASE_ANON_KEY': env.get('SUPABASE_ANON_KEY', ''),
    'SUPABASE_SERVICE_ROLE_KEY': env.get('SUPABASE_SERVICE_ROLE_KEY', ''),
    'TIGRIS_ENDPOINT': env.get('TIGRIS_ENDPOINT', ''),
    'TIGRIS_ACCESS_KEY_ID': env.get('TIGRIS_ACCESS_KEY_ID', ''),
    'TIGRIS_SECRET_ACCESS_KEY': env.get('TIGRIS_SECRET_ACCESS_KEY', ''),
    'TIGRIS_BUCKET': env.get('TIGRIS_BUCKET', ''),
    'ENVIRONMENT_TYPE': env.get('ENVIRONMENT_TYPE', 'codespace'),
    'PORT': env.get('PORT', '8001'),
    'HOST': env.get('HOST', '0.0.0.0'),
    'APP_ENV': env.get('APP_ENV', 'production'),
    'WORKER_HEARTBEAT_EXPIRY_MS': env.get('WORKER_HEARTBEAT_EXPIRY_MS', '180000'),
    'WORKER_HEALTH_CHECK_INTERVAL_MS': env.get('WORKER_HEALTH_CHECK_INTERVAL_MS', '30000'),
    'WORKER_LEASE_DURATION_MS': env.get('WORKER_LEASE_DURATION_MS', '300000'),
    'HEARTBEAT_INTERVAL_MS': env.get('HEARTBEAT_INTERVAL_MS', '30000'),
    'TRAFFIC_SELECTION_STRATEGY': env.get('TRAFFIC_SELECTION_STRATEGY', 'render-first'),
    'PREFER_CODESPACES': env.get('PREFER_CODESPACES', 'true'),
    'TIGRIS_PRESIGNED_URL_EXPIRY_SECONDS': env.get('TIGRIS_PRESIGNED_URL_EXPIRY_SECONDS', '900'),
    'GITHUB_REPOSITORY_OWNER': env.get('GITHUB_REPOSITORY_OWNER', 'adittaya'),
    'GITHUB_REPOSITORY_NAME': env.get('GITHUB_REPOSITORY_NAME', 'dhira'),
    'GITHUB_REPOSITORY_URL': env.get('GITHUB_REPOSITORY_URL', 'https://github.com/adittaya/dhira.git'),
}

for var_name, var_value in secrets_to_set.items():
    if not var_value:
        continue
    encrypted = sealed_box.encrypt(var_value.encode())
    encrypted_value = base64.b64encode(encrypted).decode()
    result = subprocess.run(
        ['gh', 'api', '-X', 'PUT',
         f'/repos/{repo_owner}/{repo_name}/codespaces/secrets/{var_name}',
         '-f', f'encrypted_value={encrypted_value}',
         '-f', f'key_id={key_id}'],
        capture_output=True, text=True,
        env={**os.environ, 'GH_TOKEN': codespace_token}
    )
    if result.returncode == 0:
        print(f'{repo_owner}/{repo_name}: {var_name} set')
    else:
        print(f'{repo_owner}/{repo_name}: {var_name} FAILED: {result.stderr[:100]}')

print(f'\nDone setting Codespace secrets on {repo_owner}/{repo_name}.')
PYEOF
```

**Run for both accounts:**
- Account 1: `repo_owner = 'rotarota990'`, use `CODESPACE_1_GITHUB_TOKEN`
- Account 2: `repo_owner = 'ritamgaming829-spec'`, use `CODESPACE_2_GITHUB_TOKEN`

**Verify secrets are set:**
```bash
gh auth login --with-token  # paste CODESPACE_1_GITHUB_TOKEN or CODESPACE_2_GITHUB_TOKEN
gh api /repos/rotarota990/dhira/codespaces/secrets
gh api /repos/ritamgaming829-spec/dhira/codespaces/secrets
```

**Expected:** Both repos show all secrets listed (20+ secrets each).

---

## Step 3: Create New Codespaces

**After** all Codespace secrets are set, create new Codespaces:

```bash
# Authenticate as the Codespace account owner
gh auth login --with-token  # paste CODESPACE_1_GITHUB_TOKEN or CODESPACE_2_GITHUB_TOKEN

# Create Codespace (under rotarota990/dhira)
gh codespace create -R rotarota990/dhira -b main -d "dhira-codespace-1" -m basicLinux32gb

# Create Codespace (under ritamgaming829-spec/dhira)
gh codespace create -R ritamgaming829-spec/dhira -b main -d "dhira-codespace-2" -m basicLinux32gb
```

**Wait for provisioning, then check status:**
```bash
gh codespace list --repo rotarota990/dhira
gh codespace list --repo ritamgaming829-spec/dhira
```

**Expected:** Both show `Available`.

---

## Step 4: What Happens During Codespace Startup

When a Codespace starts, the following runs automatically:

1. **`.devcontainer/setup.sh`** (runs once on creation):
   - `git pull --ff-only origin main` from `adittaya/dhira` (repo is public, no auth needed)
   - `pnpm install --frozen-lockfile`
   - `pnpm run build` (compiles TypeScript)

2. **`.devcontainer/codespace-start.sh`** (runs on every start):
   - `git pull --ff-only origin main` (gets latest code)
   - Rebuilds if commit SHA changed (`pnpm install` + `pnpm run build`)
   - Starts backend: `node apps/dhira-backend/dist/index.js` on port 3000
   - Writes deployment status to `/tmp/dhira-deploy-status.json`
   - Waits for `/health` endpoint to be ready

**Environment variables injected via `containerEnv` in devcontainer.json:**
```
ENVIRONMENT_TYPE=codespace
PORT=8001
HOST=0.0.0.0
APP_ENV=production
WORKER_HEARTBEAT_EXPIRY_MS=180000
WORKER_HEALTH_CHECK_INTERVAL_MS=30000
WORKER_LEASE_DURATION_MS=300000
HEARTBEAT_INTERVAL_MS=30000
TRAFFIC_SELECTION_STRATEGY=render-first
PREFER_CODESPACES=true
TIGRIS_PRESIGNED_URL_EXPIRY_SECONDS=900
GITHUB_REPOSITORY_URL=https://github.com/adittaya/dhira.git
GITHUB_REPOSITORY_OWNER=adittaya
GITHUB_REPOSITORY_NAME=dhira
```

Plus all Codespace secrets set in Step 2 are available as environment variables inside the Codespace.

---

## Codespace Testing Status (Current)

Both Codespaces created and Available:
- `dhira-codespace-1-9prgv47r79gf995w` (rotarota990/dhira) - Available
- `dhira-codespace-2-p7697v47rr95c646q` (ritamgaming829-spec/dhira) - Available

**Current Status:** Both Codespaces return `plain text "healthy"` on default port 443, but port 8001 does not respond. The backend process is not starting inside Codespaces. Possible causes:
1. Codespace created before devcontainer.json changes (SSH + port 8001) were applied
2. Backend `dist/index.js` not built inside Codespace
3. `codespace-start.sh` not executing properly
4. Port 8001 not forwarded publicly

**Debugging steps (when SSH is available):**
1. SSH into Codespace: `gh codespace ssh -c <codespace-name>`
2. Check deploy status: `cat /tmp/dhira-deploy-status.json`
3. Check backend log: `tail -30 /tmp/dhira-backend.log`
4. Check running processes: `ps aux | grep node`
5. Check port visibility: `gh codespace ports -c <codespace-name>`

---

## Step 6: Deployment Status Endpoint

## Step 6: Deployment Status Endpoint

Each Codespace backend exposes a `/deploy-status` endpoint that shows deployment progress with checkmarks:

```bash
curl https://dhira-codespace-1-xxx.github.dev/deploy-status
```

**Example response:**
```json
{
  "step": "health_check",
  "status": "completed",
  "message": "Backend health check passed",
  "timestamp": "2027-01-01T09:30:00Z",
  "all_completed": true,
  "step_status": {
    "git_auth": "✅ completed",
    "git_pull": "✅ completed",
    "npm_install": "✅ completed",
    "ts_build": "✅ completed",
    "backend_start": "✅ completed",
    "health_check": "✅ completed"
  }
}
```

Step status indicators: ✅ (completed), ⏳ (in_progress), ❌ (failed), ⏸️ (pending)

---

## Step 7: Codespace URL Auto-Sync (Event-Driven)

When a Codespace restarts and gets a new URL:

1. Codespace self-registers with Render: `POST /worker/register` (new URL)
2. Render detects URL changed vs Supabase record
3. Render triggers GitHub Action: `POST /repos/adittaya/dhira/dispatches` (`codespace-url-changed`)
4. GitHub Action updates Cloudflare Pages `VITE_API_BASE_URL` env var
5. Cloudflare Pages redeploys with new URL
6. Frontend reads `window.__DHIRA_API_BASE__` → calls new Codespace URL

**Required secrets in `adittaya/dhira` GitHub repo** (Settings → Secrets → Actions):
- `CLOUDFLARE_API_TOKEN` — Cloudflare API token with Pages:Edit
- `CLOUDFLARE_ACCOUNT_ID` — Cloudflare account ID
- `CLOUDFLARE_PAGES_PROJECT` — Cloudflare Pages project name

---

## Important Rules

| Rule | Details |
|------|---------|
| **Never print token values** | Only variable names, never values |
| **Never commit `.env` files** | Only `.env.example` committed |
| **Set Codespace secrets BEFORE creating Codespaces** | Otherwise backend startup fails |
| **SSH feature enabled** | `ghcr.io/devcontainers/features/sshd:1` added to devcontainer.json for debugging |
| **Port 8001 public** | Backend runs on port 8001, must be publicly forwarded |
| **One Codespace per account in production** | Delete unused Codespaces |
| **Builds in `/tmp/opencode/`** | Never in home/workspace disk |
| **Google OAuth in Cloudflare only** | Never in Render or Codespaces |

---

## Debugging Codespace Issues

### Current Status (Codespace Backend Not Running)

Both Codespaces are `Available` but backend is NOT running on port 8001:
- `https://dhira-codespace-1-9prgv47r79gf995w.github.dev:8001/health` → Connection timed out
- `https://dhira-codespace-2-77xw7q6vggxw2x956.github.dev:8001/health` → Connection timed out
- Both return plain text "healthy" on default port 443 (NOT our backend JSON)

**Root Cause Hypothesis:** The `codespace-start.sh` script is not executing inside Codespaces, OR `dist/index.js` doesn't exist inside the Codespace workspace.

### Debugging Steps (when SSH is available)

1. **SSH into Codespace:** `gh codespace ssh -c <codespace-name>`
2. **Check deploy status:** `cat /tmp/dhira-deploy-status.json`
3. **Check backend log:** `tail -30 /tmp/dhira-backend.log`
4. **Check running processes:** `ps aux | grep node`
5. **Check port visibility:** `gh codespace ports -c <codespace-name>`
6. **Verify port 8001 forwarded:** `curl https://<codespace>.github.dev:8001/health`

### Diagnostic Commands to Run Inside Codespace

```bash
# 1. Check where we are
pwd
ls -la

# 2. Check devcontainer.json
cat .devcontainer/devcontainer.json 2>/dev/null || echo "MISSING devcontainer.json"

# 3. Check backend build output
ls -la apps/dhira-backend/dist/index.js 2>/dev/null || echo "MISSING dist/index.js"
ls -la apps/dhira-backend/dist/ 2>/dev/null || echo "dist folder missing"

# 4. Check if anything on 8001
ss -tlnp | grep 8001 || echo "NOTHING on port 8001"
ss -tlnp

# 5. Check codespace-start.sh exists
ls -la .devcontainer/codespace-start.sh 2>/dev/null || echo "MISSING codespace-start.sh"

# 6. Check env vars
echo "API_PORT=$API_PORT"
echo "ENVIRONMENT_TYPE=$ENVIRONMENT_TYPE"

# 7. Check health
curl -s -i http://localhost:8001/health 2>&1 | head -10

# 8. Check node/npm
which node && node --version
which pnpm && pnpm --version
```

### Fix Script to Run Inside Codespace

```bash
#!/usr/bin/env bash
set -e

echo "=== Fixing Dhira Backend on Codespace ==="
cd /workspaces/dhira

# Build if dist missing
if [[ ! -f "apps/dhira-backend/dist/index.js" ]]; then
  echo "Backend dist not found. Building..."
  pnpm install 2>&1 | tail -5
  pnpm run build 2>&1 | tail -10
fi

# Verify entry point
if [[ ! -f "apps/dhira-backend/dist/index.js" ]]; then
  echo "ERROR: dist/index.js still missing after build"
  exit 1
fi
echo "Backend entry point found"

# Set port
export API_PORT=8001

# Kill stale process
pkill -f "node apps/dhira-backend/dist/index.js" 2>/dev/null || true
pkill -f "dist/index.js" 2>/dev/null || true
sleep 1

# Start backend
echo "Starting backend on port 8001..."
nohup node apps/dhira-backend/dist/index.js > /tmp/dhira-backend.log 2>&1 &
BACKEND_PID=$!
echo $BACKEND_PID > /tmp/dhira-backend.pid

# Wait and test
sleep 5
echo "=== Testing /health ==="
curl -s -i http://localhost:8001/health 2>&1
echo ""
echo "=== Process check ==="
ss -tlnp | grep 8001
```

---

## Deferred (login/Google OAuth)


---

## Deferred (login/Google OAuth)

- User decision: implement login page at end of project
- DeepSeek Harness full web UI integration planned but not yet implemented
- Current frontend: Vite + React connecting to Dhira backend API