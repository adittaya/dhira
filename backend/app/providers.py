"""Runtime model adapter dependency.

The admin-owned provider registry is the source of truth. The previous
process-wide NVIDIA singleton is gone: every run resolves the selected
provider/model from the database so admin changes take effect immediately.
Tests keep a simple override seam via `set_model_adapter`.
"""
from __future__ import annotations

from fastapi import Depends
from sqlalchemy.orm import Session

from .adapters.llm import ModelAdapter
from .config import Settings, get_settings
from .db import get_db
from .services.harness import AgentHarness, AntigravityHarness, InProcessHarness
from .services.model_management import build_runtime_adapter

_value_adapter: ModelAdapter | None = None
_value_harness: AgentHarness | None = None


def get_model_adapter(
    db: Session = Depends(get_db), settings: Settings = Depends(get_settings),
) -> ModelAdapter:
    if _value_adapter is not None:
        return _value_adapter
    return build_runtime_adapter(db, settings)


def set_model_adapter(adapter: ModelAdapter | None) -> None:
    global _value_adapter
    _value_adapter = adapter


def get_agent_harness(settings: Settings = Depends(get_settings)) -> AgentHarness:
    if _value_harness is not None:
        return _value_harness
    if settings.agent_harness == "antigravity":
        return AntigravityHarness()
    return InProcessHarness()


def set_agent_harness(harness: AgentHarness | None) -> None:
    global _value_harness
    _value_harness = harness
