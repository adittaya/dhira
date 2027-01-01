"""Test package.

Production authentication is Google-only and the app reads real deploy files.
Tests must stay hermetic: force a temporary SQLite database, clear real Supabase
secrets from the test config, and opt into the explicit dev identity gate.
"""
import os
import tempfile
from pathlib import Path

os.environ["DEV_AUTH_ENABLED"] = "true"
os.environ["DATABASE_URL_OVERRIDE"] = f"sqlite:///{Path(tempfile.gettempdir()) / 'dhira-tests.db'}"
os.environ["SUPABASE_JWT_SECRET"] = ""
os.environ["SUPABASE_SERVICE_ROLE_KEY"] = ""
