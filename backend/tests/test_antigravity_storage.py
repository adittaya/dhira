from __future__ import annotations

import asyncio
from pathlib import Path

from app.adapters.storage import StorageError
from app.config import Settings
from app.services import antigravity_storage as astore
from app.services import harness as harness_mod
from app.services.harness import AntigravityHarness


class FakeStorage:
    def __init__(self) -> None:
        self.objects: dict[str, bytes] = {}
        self.puts: list[str] = []
        self.deletes: list[str] = []

    def list(self, bucket: str, prefix: str = ""):
        out = []
        for path, data in sorted(self.objects.items()):
            b, key = path.split("/", 1)
            if b == bucket and key.startswith(prefix):
                out.append({"key": key, "size": len(data), "etag": ""})
        return out

    def get(self, path: str) -> bytes:
        if path not in self.objects:
            raise StorageError("not found")
        return self.objects[path]

    def put(self, bucket: str, key: str, data: bytes, content_type: str = "application/octet-stream") -> str:
        self.objects[f"{bucket}/{key}"] = data
        self.puts.append(key)
        return key

    def delete(self, path: str) -> None:
        if path not in self.objects:
            raise StorageError("not found")
        del self.objects[path]
        self.deletes.append(path)


def test_workspace_dir_uses_configured_root(tmp_path):
    settings = Settings(antigravity_workspace_root=str(tmp_path / "root"))
    path = astore.workspace_dir(settings, "ws-1")
    assert path == tmp_path / "root" / "ws-1"
    assert path.is_dir()


def test_sync_roundtrip_uploads_changes_and_deletes_removed(tmp_path):
    storage = FakeStorage()
    storage.objects["workspaces/ws-1/notes.md"] = b"hello"
    storage.objects["workspaces/ws-1/sub/data.txt"] = b"data"
    storage.objects["workspaces/ws-2/other.txt"] = b"other"
    local = tmp_path / "ws-1"

    snapshot = astore.sync_in(storage, "workspaces", "ws-1", local)
    assert (local / "notes.md").read_bytes() == b"hello"
    assert (local / "sub" / "data.txt").read_bytes() == b"data"
    assert not (local / "other.txt").exists()

    # unchanged files are not re-uploaded
    stats = astore.sync_out(storage, "workspaces", "ws-1", local, snapshot)
    assert stats["uploaded"] == 0 and stats["unchanged"] == 2
    assert storage.puts == []

    # agent edits one file, adds one, deletes one
    (local / "notes.md").write_bytes(b"hello edited")
    (local / "new.md").write_bytes(b"created by agent")
    (local / "sub" / "data.txt").unlink()

    stats = astore.sync_out(storage, "workspaces", "ws-1", local, snapshot)
    assert stats["uploaded"] == 2
    assert stats["deleted"] == 1
    assert storage.objects["workspaces/ws-1/notes.md"] == b"hello edited"
    assert storage.objects["workspaces/ws-1/new.md"] == b"created by agent"
    assert "workspaces/ws-1/sub/data.txt" not in storage.objects
    assert storage.objects["workspaces/ws-2/other.txt"] == b"other"


def test_sync_in_rejects_path_traversal_and_skips_internal_dirs(tmp_path):
    storage = FakeStorage()
    storage.objects["workspaces/ws-1/../escape.txt"] = b"bad"
    storage.objects["workspaces/ws-1/__pycache__/x.pyc"] = b"cache"
    local = tmp_path / "ws-1"

    astore.sync_in(storage, "workspaces", "ws-1", local)
    assert not (tmp_path / "escape.txt").exists()
    assert not (local / "escape.txt").exists()

    (local / "__pycache__").mkdir(parents=True, exist_ok=True)
    (local / "__pycache__" / "y.pyc").write_bytes(b"cache")
    snapshot = astore.sync_in(storage, "workspaces", "ws-1", local)
    stats = astore.sync_out(storage, "workspaces", "ws-1", local, snapshot)
    assert stats["uploaded"] == 0
    assert "workspaces/ws-1/__pycache__/y.pyc" not in storage.objects


def test_config_enables_native_file_tools_workspace_and_policy(db, tmp_path):
    harness = AntigravityHarness()
    sdk = harness._sdk()
    settings = Settings(antigravity_backend="openai", gateway_model="default", antigravity_native_storage=True)
    ws = str(tmp_path / "ws-1")
    config = harness._config(sdk, settings, "system prompt", [], [], [], db, workspace_path=ws)
    enabled = list(config.capabilities.enabled_tools)
    assert sdk["BuiltinTools"].VIEW_FILE in enabled
    assert sdk["BuiltinTools"].CREATE_FILE in enabled
    assert sdk["BuiltinTools"].EDIT_FILE in enabled
    assert sdk["BuiltinTools"].RUN_COMMAND not in enabled
    assert sdk["BuiltinTools"].LIST_DIR not in enabled
    assert sdk["BuiltinTools"].SEARCH_DIR not in enabled
    assert sdk["BuiltinTools"].FIND_FILE not in enabled
    assert list(config.workspaces) == [ws]
    names = [p.name for p in config.policies]
    assert names.count("workspace_only") == 3
    assert "allow_all" in names


def test_config_disables_native_file_tools_when_flag_off(db, tmp_path):
    harness = AntigravityHarness()
    sdk = harness._sdk()
    settings = Settings(antigravity_backend="openai", gateway_model="default", antigravity_native_storage=False)
    config = harness._config(sdk, settings, "system prompt", [], [], [], db)
    enabled = list(config.capabilities.enabled_tools)
    assert sdk["BuiltinTools"].VIEW_FILE not in enabled
    assert sdk["BuiltinTools"].RUN_COMMAND not in enabled
    assert all(p.name != "workspace_only" for p in getattr(config, "policies", []))
    assert str(tmp_path / "ws") not in [str(w) for w in getattr(config, "workspaces", [])]


def test_harness_run_syncs_workspace_in_and_out(db, tmp_path, monkeypatch):
    storage = FakeStorage()
    storage.objects["workspaces/ws-1/existing.md"] = b"from storage"
    monkeypatch.setattr(harness_mod, "get_storage", lambda: storage)
    settings = Settings(
        antigravity_native_storage=True,
        antigravity_workspace_root=str(tmp_path / "wsroot"),
    )

    class FakeRun:
        workspace_id = "ws-1"

    seen: dict[str, str] = {}

    async def fake_inner(self, db_, run_, specs_, adapter_, settings_, workspace_path):
        seen["workspace"] = workspace_path
        path = Path(workspace_path)
        assert (path / "existing.md").read_bytes() == b"from storage"
        (path / "existing.md").write_bytes(b"updated")
        (path / "output.md").write_bytes(b"agent output")
        return "done"

    monkeypatch.setattr(AntigravityHarness, "_run_inner", fake_inner)
    outcome = asyncio.run(AntigravityHarness().run(db, FakeRun(), [], None, settings))
    assert outcome == "done"
    assert seen["workspace"] == str(tmp_path / "wsroot" / "ws-1")
    assert storage.objects["workspaces/ws-1/existing.md"] == b"updated"
    assert storage.objects["workspaces/ws-1/output.md"] == b"agent output"
