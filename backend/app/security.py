"""Secrets encryption at rest and redaction helpers."""
from __future__ import annotations

import hashlib
import re
import secrets
from functools import lru_cache

from cryptography.fernet import Fernet, InvalidToken

from .config import get_settings

_SENSITIVE = re.compile(r"(token|secret|password|api_key|authorization|credential|private)", re.IGNORECASE)

API_KEY_PREFIX = "v365_"


def hash_api_key(key: str) -> str:
    """SHA-256 of a high-entropy API key. Irreversible, so the stored hash is safe at rest."""
    return hashlib.sha256(key.encode()).hexdigest()


def generate_api_key() -> tuple[str, str, str]:
    """Create a bearer API key. Returns ``(plaintext, display_prefix, hash)``.

    The plaintext is surfaced to the owner exactly once at creation; only the hash
    is persisted. 32 random bytes (256 bits) make the key infeasible to brute force.
    """
    plaintext = API_KEY_PREFIX + secrets.token_urlsafe(32)
    return plaintext, plaintext[:12], hash_api_key(plaintext)


def generate_backend_auth_token() -> str:
    """Generate a cryptographically random backend auth token.

    32 random bytes (256 bits) URL-safe base64 encoded. Issued by the
    control plane during the bootstrap handshake, short-lived and
    revocable.
    """
    return secrets.token_urlsafe(32)


def hash_token(token: str) -> str:
    """SHA-256 hash of a backend auth token for safe storage/comparison."""
    return hashlib.sha256(token.encode()).hexdigest()


@lru_cache(maxsize=1)
def _fernet(key: str) -> Fernet:
    return Fernet(key.encode() if isinstance(key, str) else key)


def encrypt_secret(value: str) -> str:
    if not value:
        return ""
    return _fernet(get_settings().encryption_key).encrypt(value.encode()).decode()


def decrypt_secret(value: str) -> str:
    if not value:
        return ""
    try:
        return _fernet(get_settings().encryption_key).decrypt(value.encode()).decode()
    except InvalidToken as exc:
        raise ValueError("Stored secret could not be decrypted (key may have rotated)") from exc


def redact(value: object) -> object:
    """Recursively redact secret-looking keys from metadata before storing/logging."""
    if isinstance(value, dict):
        return {
            k: ("[REDACTED]" if _SENSITIVE.search(str(k)) else redact(v))
            for k, v in value.items()
        }
    if isinstance(value, (list, tuple)):
        return [redact(v) for v in value]
    if isinstance(value, str) and len(value) > 64 and not value.startswith("[REDACTED]"):
        return "[REDACTED]"
    return value


def redact_tool_payload(value: object) -> object:
    """Redact sensitive keys in tool output while preserving previews and signed URLs.

    Tool results legitimately contain long text previews and signed download URLs.
    The generic metadata redactor masks every long string, which would strip the
    very file content and URLs the agent needs to perform work. Only redact values
    under secret-looking keys here.
    """
    if isinstance(value, dict):
        return {
            k: ("[REDACTED]" if _SENSITIVE.search(str(k)) else redact_tool_payload(v))
            for k, v in value.items()
        }
    if isinstance(value, (list, tuple)):
        return [redact_tool_payload(v) for v in value]
    return value
