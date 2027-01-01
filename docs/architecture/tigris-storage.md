# DHIRA — Tigris Storage Integration

**Status:** Preserved (existing integration, verified zero-payment)
**Role:** Object storage for file bytes (not metadata)
**Zero-payment:** 5 GB storage/month, 10K Class A requests, 100K Class B requests — no card to start

---

## 1. Overview

Tigris is the existing object storage provider for DHIRA. It is preserved as-is — not replaced, not rebuilt. The integration is modular and continues to work unchanged after the infrastructure migration.

**What goes in Tigris (file bytes only):**
- User-uploaded files (chat attachments, knowledge documents)
- Generated media (images, audio, video from agent tasks)
- Agent artifacts (binary content)
- Documents and skill files
- Agent workspace files (Antigravity native storage)

**What does NOT go in Tigris:**
- Metadata, ownership, relationships (stored in Supabase)
- Application code or configuration
- Secrets or credentials

---

## 2. Existing Integration (Preserved)

### Storage Backend Selection (`backend/app/adapters/storage.py`)

Priority order:
1. `STORAGE_BACKEND=tigris` (explicit override) → Tigris
2. Auto: Tigris if `TIGRIS_ACCESS_KEY_ID` + `TIGRIS_SECRET_ACCESS_KEY` set
3. Supabase if `SUPABASE_SERVICE_ROLE_KEY` set
4. Local filesystem (development fallback)

**Tigris configuration (from config.py):**
- `TIGRIS_ENDPOINT` = `https://t3.storage.dev`
- `TIGRIS_REGION` = `auto`
- `TIGRIS_BUCKET_PREFIX` = `dhira-` (physical bucket prefix)
- `MAX_UPLOAD_BYTES` = 100 MB
- `UPLOAD_BUCKET` = `uploads`
- `STORAGE_QUOTA_BYTES` = 1 GB

### StorageAdapter Methods (preserved)

| Method | Purpose |
|--------|---------|
| `list(bucket, prefix)` | List objects under prefix |
| `put(bucket, key, data, content_type)` | Upload object (enforces max_upload_bytes) |
| `get(storage_key)` | Download object |
| `get_range(storage_key, start, length)` | Byte-range download |
| `delete(storage_key)` | Delete object |
| `signed_url(storage_key, expires_in)` | Short-lived GET presigned URL (Tigris/Supabase) |
| `presigned_upload(bucket, key, content_type, expires_in)` | Short-lived PUT presigned URL |
| `exists(storage_key)` | Check object existence |
| `safe_key(key)` | Path traversal prevention |

### Storage Key Format

`storage_key` values use LOGICAL bucket names (`uploads/<key>`). Tigris maps them to physical globally unique buckets via `TIGRIS_BUCKET_PREFIX` (`dhira-uploads`).

---

## 3. Upload Workflow (Client → Tigris Direct)

```
Client                          Backend                          Tigris
  │                               │                                 │
  │─── POST /uploads/presign ───►│                               │
  │                               │─── generate presigned PUT ──►│
  │◄─── presigned URL ───────────│                               │
  │                               │                                 │
  │────────────── PUT file ─────►│───────────────────────────────►│
  │                               │                                 │
  │─── POST /uploads/complete ──►│                               │
  │                               │─── verify object exists ─────►│
  │◄─── UploadedFileOut ─────────│                               │
  │                               │                                 │
```

**Steps:**
1. Client requests presigned upload URL from backend (`POST /workspaces/{ws}/uploads/presign`)
2. Backend creates `UploadedFile` row (status=pending), returns presigned URL
3. Client uploads file bytes directly to Tigris via presigned PUT (bypasses backend bandwidth)
4. Client calls `POST /uploads/{id}/complete` — backend verifies object exists in Tigris, flips status to active
5. Backend returns `UploadedFileOut` with storage_key metadata (stored in Supabase)

---

## 4. Download Workflow

```
Client                          Backend                          Tigris
  │                               │                                 │
  │─── GET /uploads/{id}/download ─►│                               │
  │                               │─── generate signed GET ─────►│
  │◄─── signed URL (300s) ────────│                               │
  │                               │                                 │
  │──────────── GET file ────────►│───────────────────────────────►│
  │                               │                                 │
```

**Steps:**
1. Client requests signed download URL
2. Backend generates Tigris presigned GET URL (300s expiry)
3. Client downloads file bytes directly from Tigris

---

## 5. Security Model

| Requirement | Implementation |
|-------------|---------------|
| Private-by-default | Tigris buckets are private; no public read access |
| Short-lived presigned URLs | `signed_url` (300s), `presigned_upload` (300s) |
| Workspace ownership | `UploadedFile.workspace_id` in Supabase; authorization checked server-side |
| No permanent credentials to frontend | Presigned URLs only; Tigris keys never in client code |
| Path traversal protection | `safe_key()` strips `..`, `.`, leading slashes |
| Content-type preservation | `content_type` stored and served with object |
| CORS | Bucket CORS configured with allowed origins |

---

## 6. File Lifecycle & Cleanup

| Policy | Implementation |
|--------|---------------|
| Retention | `upload_retention_days` (default 7) per workspace |
| Expiry | `expires_at` computed per `UploadedFile` row |
| Pruning | Retention sweeps delete expired objects + rows |
| Quota | `storage_quota_bytes` (1 GB) enforced per workspace |
| Skill files | Count toward workspace quota |
| Large files | >5 MB use presigned direct upload; ≤5 MB inline |

---

## 7. Codespaces Integration

When the Python backend runs in Codespaces:

- `STORAGE_BACKEND=tigris` (explicit)
- `TIGRIS_ACCESS_KEY_ID` / `TIGRIS_SECRET_ACCESS_KEY` — injected as Codespaces secrets (not in `.env`)
- `TIGRIS_ENDPOINT=https://t3.storage.dev`
- `TIGRIS_BUCKET_PREFIX=dhira-`
- `UPLOAD_BUCKET=uploads`
- `MAX_UPLOAD_BYTES=104857600`
- `STORAGE_QUOTA_BYTES=1073741824`

**Not touched by lifecycle operations:** Tigris keys are persistent Codespaces runtime secrets configured outside the control plane; Codespace create/start/stop/delete operations never read, rotate or overwrite them. GitHub/Cloudflare control-plane credentials are never placed in the Codespace runtime env.

Sanitized infrastructure execution logs are stored separately from application uploads through the backend `StorageAdapter` (Tigris in production, local disk in development); downloads require an allowlisted admin and use short-lived private/signed URLs when Tigris is configured.

---

## 8. Zero-Payment Verification

| Aspect | Free Tier | Card Required? | Status |
|--------|-----------|----------------|--------|
| Storage | 5 GB/month | No ("no card to start") | VERIFIED_FREE |
| Class A requests (PUT/POST/LIST) | 10K/month | No | VERIFIED_FREE |
| Class B requests (GET) | 100K/month | No | VERIFIED_FREE |
| Egress | Unlimited ($0) | No | VERIFIED_FREE |

Sources: Tigris pricing page, hackceleration.com free tier comparison (2026/2027).

---

## 9. What Is NOT Changed

- Tigris remains the storage provider (not replaced by R2 or any other provider)
- Presigned direct PUT/GET workflow preserved
- `adapters/storage.py` interface preserved
- Bucket naming (`dhira-` prefix) preserved
- 100 MB upload limit, 7-day retention, 1 GB quota preserved

---

## 10. Risks & Mitigations

| Risk | Mitigation |
|------|------------|
| Tigris account required | Already integrated; owner-provided keys live in Codespaces secrets and are never managed by control-plane lifecycle operations |
| 5 GB storage limit | Retention pruning (7 days), quota enforcement (1 GB/workspace) |
| Presigned URL expiry too short | Configurable `expires_in`; client can request new URL |
| No multipart upload in current implementation | Single PUT up to 100 MB; sufficient for current use cases |
