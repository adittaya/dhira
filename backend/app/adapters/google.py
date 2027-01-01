"""Google OAuth + Drive adapter.

Uses the non-sensitive `drive.file` scope: the app can only reach files the user
created through the app or explicitly picked in Google Picker. No broad Drive access.
"""
from __future__ import annotations

from urllib.parse import urlencode

import httpx

from ..config import Settings

DRIVE_FILE_SCOPE = "https://www.googleapis.com/auth/drive.file"
OAUTH_AUTH_URL = "https://accounts.google.com/o/oauth2/v2/auth"
OAUTH_TOKEN_URL = "https://oauth2.googleapis.com/token"
DRIVE_API = "https://www.googleapis.com/drive/v3"


class GoogleError(RuntimeError):
    pass


class GoogleAdapter:
    def __init__(self, settings: Settings):
        self.settings = settings
        self.client_id = settings.google_oauth_client_id
        self.client_secret = settings.secret("GOOGLE_OAUTH_CLIENT_SECRET")
        self.api_key = settings.secret("GOOGLE_DRIVE_API_KEY")

    @property
    def configured(self) -> bool:
        return bool(self.client_id and self.client_secret)

    def authorization_url(self, state: str, redirect_uri: str) -> str:
        if not self.configured:
            raise GoogleError("Google OAuth is not configured")
        params = {
            "client_id": self.client_id,
            "redirect_uri": redirect_uri,
            "response_type": "code",
            "scope": f"{DRIVE_FILE_SCOPE} openid email profile",
            "state": state,
            "access_type": "offline",
            "prompt": "consent",
        }
        return OAUTH_AUTH_URL + "?" + urlencode(params)

    def exchange_code(self, code: str, redirect_uri: str, code_verifier: str = "") -> dict:
        if not self.configured:
            raise GoogleError("Google OAuth is not configured")
        data = {
            "client_id": self.client_id,
            "client_secret": self.client_secret,
            "code": code,
            "grant_type": "authorization_code",
            "redirect_uri": redirect_uri,
        }
        if code_verifier:
            data["code_verifier"] = code_verifier
        with httpx.Client(timeout=20) as client:
            response = client.post(OAUTH_TOKEN_URL, data=data)
        if response.status_code >= 400:
            raise GoogleError("Google token exchange failed")
        return response.json()

    def _get(self, path: str, token: str, params: dict) -> dict:
        with httpx.Client(timeout=20) as client:
            response = client.get(
                DRIVE_API + path,
                params=params,
                headers={"Authorization": f"Bearer {token}"},
            )
        if response.status_code == 401:
            raise GoogleError("Google access token expired or revoked")
        if response.status_code >= 400:
            raise GoogleError(f"Google Drive request failed ({response.status_code})")
        return response.json()

    def list_selected_files(self, token: str, file_ids: list[str]) -> list[dict]:
        """Fetch metadata only for explicitly selected file IDs."""
        files = []
        for file_id in file_ids[:200]:
            try:
                data = self._get(
                    f"/files/{file_id}",
                    token,
                    {"fields": "id,name,mimeType,modifiedTime,webViewLink,trashed"},
                )
            except GoogleError:
                continue
            if data.get("trashed"):
                continue
            files.append({
                "external_id": data["id"],
                "title": data.get("name", "Untitled"),
                "mime_type": data.get("mimeType", "application/octet-stream"),
                "link": data.get("webViewLink"),
                "modified_time": data.get("modifiedTime"),
            })
        return files

    def profile_subject(self, token: str) -> str:
        """Stable opaque subject ID from Google's userinfo endpoint (never an ID token)."""
        with httpx.Client(timeout=20) as client:
            response = client.get(
                "https://openidconnect.googleapis.com/v1/userinfo",
                headers={"Authorization": f"Bearer {token}"},
            )
        if response.status_code >= 400:
            raise GoogleError("Could not read Google profile")
        subject = response.json().get("sub")
        if not subject:
            raise GoogleError("Google profile has no subject")
        return str(subject)[:200]

    def read_text(self, token: str, file_id: str, mime_type: str) -> str:
        if mime_type.startswith("application/vnd.google-apps."):
            export_mime = {
                "application/vnd.google-apps.document": "text/plain",
                "application/vnd.google-apps.spreadsheet": "text/csv",
            }.get(mime_type, "text/plain")
            with httpx.Client(timeout=30) as client:
                response = client.get(
                    f"{DRIVE_API}/files/{file_id}/export",
                    params={"mimeType": export_mime},
                    headers={"Authorization": f"Bearer {token}"},
                )
        else:
            with httpx.Client(timeout=30) as client:
                response = client.get(
                    f"{DRIVE_API}/files/{file_id}",
                    params={"alt": "media"},
                    headers={"Authorization": f"Bearer {token}"},
                )
        if response.status_code >= 400:
            raise GoogleError("Google Drive file could not be read")
        return response.text[:1_000_000]
