"""Private file storage.

Backends, selected in order (or forced with STORAGE_BACKEND):
  tigris   — Tigris object storage (S3-compatible), when TIGRIS access keys are set
  supabase — Supabase Storage, when the service-role key is set
  local    — local filesystem for development and tests

`storage_key` values always use the LOGICAL bucket name ("uploads/<key>") so rows
stay portable across backends; Tigris maps them to a physical, globally unique
bucket via TIGRIS_BUCKET_PREFIX.
"""
from __future__ import annotations

import logging
import shutil
from pathlib import Path
from typing import Any

import httpx

from ..config import Settings, get_settings
from ..security import redact

log = logging.getLogger(__name__)


class StorageError(RuntimeError):
    pass


def _make_s3_client(settings: Settings, access_key: str, secret_key: str) -> Any:
    """Build a boto3 S3 client pointed at Tigris (lazy import keeps boto3 optional)."""
    try:
        import boto3
        from botocore.config import Config
    except ImportError as exc:  # pragma: no cover - dependency is declared
        raise StorageError("Tigris storage requires the boto3 package") from exc
    return boto3.client(
        "s3",
        endpoint_url=settings.tigris_endpoint,
        region_name=settings.tigris_region,
        aws_access_key_id=access_key,
        aws_secret_access_key=secret_key,
        config=Config(signature_version="s3v4", s3={"addressing_style": "virtual"}),
    )


def _error_code(exc: Exception) -> str:
    response = getattr(exc, "response", None)
    if isinstance(response, dict):
        return str((response.get("Error") or {}).get("Code") or "")
    return ""


class StorageAdapter:
    def __init__(self, settings: Settings, s3_client: Any | None = None):
        self.settings = settings
        self.local_root = Path(settings.storage_local_dir)
        self.local_root.mkdir(parents=True, exist_ok=True)
        service_key = settings.secret("SUPABASE_SERVICE_ROLE_KEY")
        access_key = settings.secret("TIGRIS_ACCESS_KEY_ID")
        secret_key = settings.secret("TIGRIS_SECRET_ACCESS_KEY")

        backend = (settings.storage_backend or "").strip().lower()
        if backend in {"tigris", "supabase", "local"}:
            self._backend = backend
        elif access_key and secret_key:
            self._backend = "tigris"
        elif service_key:
            self._backend = "supabase"
        else:
            self._backend = "local"

        self._http = (
            httpx.Client(
                base_url=settings.supabase_url.rstrip("/") + "/storage/v1",
                headers={"Authorization": f"Bearer {service_key}", "apikey": service_key},
                timeout=30,
            )
            if self._backend == "supabase" and service_key
            else None
        )
        if self._backend == "tigris":
            if not (access_key and secret_key):
                raise StorageError("Tigris storage requires TIGRIS_ACCESS_KEY_ID and TIGRIS_SECRET_ACCESS_KEY")
            self._s3 = s3_client or _make_s3_client(settings, access_key, secret_key)
        else:
            self._s3 = None
        self._ready_buckets: set[str] = set()
        self._cors_ready_buckets: set[str] = set()

    @property
    def backend(self) -> str:
        return self._backend

    @staticmethod
    def safe_key(key: str) -> str:
        cleaned = Path(key).as_posix().lstrip("/")
        parts = [p for p in cleaned.split("/") if p not in ("", ".", "..")]
        if not parts:
            raise StorageError("Invalid storage key")
        return "/".join(parts)

    def _physical_bucket(self, bucket: str) -> str:
        if self._backend == "tigris" and self.settings.tigris_bucket_prefix:
            return f"{self.settings.tigris_bucket_prefix}{bucket}"
        return bucket

    def _ensure_bucket(self, bucket: str) -> None:
        """Create the Tigris bucket on first use (Tigris has no pre-provisioning step)."""
        if bucket in self._ready_buckets:
            return
        try:
            self._s3.head_bucket(Bucket=bucket)
        except Exception as exc:  # noqa: BLE001 - storage boundary; codes vary by provider
            if _error_code(exc) not in {"404", "NoSuchBucket", "NotFound"}:
                # Unknown error: try create anyway, then re-check below.
                pass
            try:
                self._s3.create_bucket(Bucket=bucket)
            except Exception as create_exc:  # noqa: BLE001
                code = _error_code(create_exc)
                if code not in {"BucketAlreadyOwnedByYou", "BucketAlreadyExists"}:
                    try:
                        self._s3.head_bucket(Bucket=bucket)
                    except Exception as verify_exc:
                        raise StorageError(
                            f"Could not prepare storage bucket ({create_exc.__class__.__name__})"
                        ) from verify_exc
        self._ready_buckets.add(bucket)
        self._ensure_cors(bucket)

    def _ensure_cors(self, bucket: str) -> None:
        if bucket in self._cors_ready_buckets or not hasattr(self._s3, "put_bucket_cors"):
            return
        origins = [origin.strip() for origin in self.settings.allowed_origins if origin.strip()]
        frontend = self.settings.frontend_url.strip()
        if frontend and frontend not in origins:
            origins.insert(0, frontend)
        config = {
            "CORSRules": [{
                "AllowedHeaders": ["*"],
                "AllowedMethods": ["GET", "HEAD", "PUT"],
                "AllowedOrigins": origins or ["*"],
                "ExposeHeaders": ["ETag"],
                "MaxAgeSeconds": 3600,
            }]
        }
        try:
            self._s3.put_bucket_cors(Bucket=bucket, CORSConfiguration=config)
            self._cors_ready_buckets.add(bucket)
        except Exception as exc:  # noqa: BLE001 - object-store CORS errors must not block other storage writes
            log.warning("Could not configure object storage CORS: %s", exc.__class__.__name__)

    def list(self, bucket: str, prefix: str = "") -> list[dict[str, Any]]:
        """List objects under a prefix: [{key, size, etag}], keys relative to the bucket."""
        prefix = prefix.lstrip("/")
        if self._backend == "tigris":
            physical = self._physical_bucket(bucket)
            items: list[dict[str, Any]] = []
            token: str | None = None
            while True:
                kwargs: dict[str, Any] = {"Bucket": physical, "Prefix": prefix, "MaxKeys": 1000}
                if token:
                    kwargs["ContinuationToken"] = token
                try:
                    page = self._s3.list_objects_v2(**kwargs)
                except Exception as exc:
                    raise StorageError(f"Storage list failed ({exc.__class__.__name__})") from exc
                for obj in page.get("Contents") or []:
                    key = str(obj.get("Key") or "")
                    if key and not key.endswith("/"):
                        items.append({
                            "key": key,
                            "size": int(obj.get("Size") or 0),
                            "etag": str(obj.get("ETag") or "").strip('"'),
                        })
                if not page.get("IsTruncated"):
                    break
                token = page.get("NextContinuationToken")
                if not token:
                    break
            return items
        if self._backend == "supabase":
            response = self._http.post(
                f"/object/list/{bucket}",
                json={"prefix": prefix, "limit": 1000, "offset": 0},
            )
            if response.status_code >= 400:
                raise StorageError(f"Storage list failed ({response.status_code})")
            items = []
            for entry in response.json() or []:
                name = str(entry.get("name") or "")
                if not name or entry.get("id") is None:  # folders have no id
                    continue
                key = f"{prefix}{name}"
                items.append({
                    "key": key,
                    "size": int((entry.get("metadata") or {}).get("size") or 0),
                    "etag": str(entry.get("updated_at") or ""),
                })
            return items
        root = self.local_root / bucket
        if not root.is_dir():
            return []
        items = []
        for path in sorted(root.rglob("*")):
            if path.is_file():
                rel = path.relative_to(root).as_posix()
                if rel.startswith(prefix):
                    items.append({"key": rel, "size": path.stat().st_size, "etag": ""})
        return items

    def put(self, bucket: str, key: str, data: bytes, content_type: str = "application/octet-stream") -> str:
        key = self.safe_key(key)
        if len(data) > self.settings.max_upload_bytes:
            raise StorageError(f"File exceeds {self.settings.max_upload_bytes} byte limit")
        if self._backend == "tigris":
            physical = self._physical_bucket(bucket)
            self._ensure_bucket(physical)
            try:
                self._s3.put_object(Bucket=physical, Key=key, Body=data, ContentType=content_type)
            except Exception as exc:
                raise StorageError(f"Storage upload failed ({exc.__class__.__name__})") from exc
            return f"{bucket}/{key}"
        if self._http:
            response = self._http.post(
                "/object",
                files={"file": (Path(key).name, data, content_type)},
                data={"bucketId": bucket, "objectName": key, "upsert": "true"},
            )
            if response.status_code >= 400:
                raise StorageError(f"Storage upload failed ({response.status_code})")
            return f"{bucket}/{key}"
        target = self.local_root / bucket / key
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_bytes(data)
        return f"{bucket}/{key}"

    def get(self, storage_key: str) -> bytes:
        bucket, _, key = storage_key.partition("/")
        key = self.safe_key(key)
        if self._backend == "tigris":
            physical = self._physical_bucket(bucket)
            try:
                obj = self._s3.get_object(Bucket=physical, Key=key)
                return obj["Body"].read()
            except Exception as exc:
                if _error_code(exc) in {"NoSuchKey", "404", "NotFound"}:
                    raise StorageError("File not found") from exc
                raise StorageError(f"Storage download failed ({exc.__class__.__name__})") from exc
        if self._http:
            response = self._http.get(f"/object/{bucket}/{key}")
            if response.status_code >= 400:
                raise StorageError(f"Storage download failed ({response.status_code})")
            return response.content
        target = self.local_root / bucket / key
        if not target.is_file():
            raise StorageError("File not found")
        return target.read_bytes()

    def get_range(self, storage_key: str, start: int = 0, length: int = 65536) -> bytes:
        if start < 0 or length <= 0:
            raise StorageError("Invalid byte range")
        bucket, _, key = storage_key.partition("/")
        key = self.safe_key(key)
        end = start + length - 1
        if self._backend == "tigris":
            physical = self._physical_bucket(bucket)
            try:
                obj = self._s3.get_object(
                    Bucket=physical, Key=key, Range=f"bytes={start}-{end}"
                )
                return obj["Body"].read()
            except Exception as exc:
                code = _error_code(exc)
                if code in {"NoSuchKey", "404", "NotFound"}:
                    raise StorageError("File not found") from exc
                if code in {"InvalidRange", "416"}:
                    return b""
                raise StorageError(f"Storage range download failed ({exc.__class__.__name__})") from exc
        if self._http:
            response = self._http.get(
                f"/object/{bucket}/{key}", headers={"Range": f"bytes={start}-{end}"}
            )
            if response.status_code == 416:
                return b""
            if response.status_code >= 400:
                raise StorageError(f"Storage range download failed ({response.status_code})")
            return response.content
        target = self.local_root / bucket / key
        if not target.is_file():
            raise StorageError("File not found")
        with target.open("rb") as handle:
            handle.seek(start)
            return handle.read(length)

    def delete(self, storage_key: str) -> None:
        bucket, _, key = storage_key.partition("/")
        key = self.safe_key(key)
        if self._backend == "tigris":
            physical = self._physical_bucket(bucket)
            try:
                self._s3.delete_object(Bucket=physical, Key=key)
            except Exception as exc:
                raise StorageError(f"Storage delete failed ({exc.__class__.__name__})") from exc
            return
        if self._http:
            self._http.delete(f"/object/{bucket}/{key}", json={"prefixes": [key]})
            return
        target = self.local_root / bucket / key
        if target.is_file():
            target.unlink()

    def signed_url(self, storage_key: str, expires_in: int = 300) -> str:
        bucket, _, key = storage_key.partition("/")
        key = self.safe_key(key)
        if self._backend == "tigris":
            try:
                return self._s3.generate_presigned_url(
                    "get_object",
                    Params={"Bucket": self._physical_bucket(bucket), "Key": key},
                    ExpiresIn=expires_in,
                )
            except Exception as exc:
                raise StorageError("Could not create signed URL") from exc
        if self._http:
            response = self._http.post(
                f"/object/sign/{bucket}/{key}", json={"expiresIn": expires_in}
            )
            if response.status_code >= 400:
                raise StorageError("Could not create signed URL")
            return self.settings.supabase_url.rstrip("/") + "/storage/v1" + response.json()["signedURL"]
        raise StorageError("Signed URLs require Tigris or Supabase Storage; use the authenticated download endpoint locally")

    def presigned_upload(
        self,
        bucket: str,
        key: str,
        content_type: str = "application/octet-stream",
        expires_in: int = 300,
    ) -> dict[str, Any]:
        key = self.safe_key(key)
        content_type = (content_type or "application/octet-stream")[:200]
        if self._backend == "tigris":
            physical = self._physical_bucket(bucket)
            self._ensure_bucket(physical)
            try:
                url = self._s3.generate_presigned_url(
                    "put_object",
                    Params={
                        "Bucket": physical,
                        "Key": key,
                        "ContentType": content_type,
                    },
                    ExpiresIn=expires_in,
                )
            except Exception as exc:
                raise StorageError("Could not create upload URL") from exc
            return {
                "url": url,
                "method": "PUT",
                "headers": {"Content-Type": content_type},
                "expires_in": expires_in,
            }
        if self._http:
            response = self._http.post(
                f"/object/upload/sign/{bucket}/{key}",
                headers={"x-upsert": "true"},
            )
            if response.status_code >= 400:
                raise StorageError(f"Could not create upload URL ({response.status_code})")
            payload = response.json() or {}
            path = str(payload.get("url") or "").strip()
            if not path:
                raise StorageError("Could not create upload URL (missing location)")
            if path.startswith(("http://", "https://")):
                url = path
            else:
                base = self.settings.supabase_url.rstrip("/") + "/storage/v1"
                url = base + (path if path.startswith("/") else "/" + path)
            return {
                "url": url,
                "method": "PUT",
                "headers": {"Content-Type": content_type},
                "expires_in": expires_in,
            }
        raise StorageError("Direct uploads require Tigris or Supabase Storage")

    def exists(self, storage_key: str) -> bool:
        bucket, _, key = storage_key.partition("/")
        key = self.safe_key(key)
        if self._backend == "tigris":
            try:
                self._s3.head_object(Bucket=self._physical_bucket(bucket), Key=key)
                return True
            except Exception as exc:
                code = _error_code(exc)
                if code in {"404", "NoSuchKey", "NotFound"}:
                    return False
                raise StorageError(f"Storage check failed ({exc.__class__.__name__})") from exc
        if self._http:
            response = self._http.head(f"/object/{bucket}/{key}")
            if response.status_code < 400:
                return True
            if response.status_code in {403, 404}:
                return False
            raise StorageError(f"Storage check failed ({response.status_code})")
        return (self.local_root / bucket / key).is_file()

    def wipe_local(self) -> None:  # pragma: no cover - maintenance helper
        if self.local_root.exists():
            shutil.rmtree(self.local_root)


_storage_instance: StorageAdapter | None = None


def get_storage() -> StorageAdapter:
    global _storage_instance
    if _storage_instance is None:
        _storage_instance = StorageAdapter(get_settings())
    return _storage_instance


def reset_storage() -> None:
    """Drop the cached adapter so the next call rebuilds it from current settings.

    Used by the credential broker after a rotation so storage credentials
    refresh without a process restart.
    """
    global _storage_instance
    _storage_instance = None


__all__ = ["StorageAdapter", "StorageError", "get_storage", "reset_storage", "redact"]
