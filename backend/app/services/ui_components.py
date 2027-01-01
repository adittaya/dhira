"""Dynamic UI component registry: schemas + validation for AI-requested components.

This module is the protocol contract between the backend and the frontend
renderer. Every component type the AI may request through ``request_ui`` is
described here: a ``data`` schema (what the AI sends), an optional ``response``
schema (what the user sends back) and whether the component blocks the run.

The frontend mirrors this registry in
``flutter/lib/features/chat/dynamic_ui/component_registry.dart``; adding a
component means adding a ``ComponentSpec`` here plus a frontend widget.
"""
from __future__ import annotations

import re
from dataclasses import dataclass
from typing import Any

from ..errors import ApiError

_CALC_EXPRESSION = re.compile(r"^[A-Za-z0-9_.+\-*/(),%\s]+$")
_CALC_IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_CALC_FUNCTIONS = {"round", "floor", "ceil", "abs", "min", "max", "sqrt"}

FORM_FIELD_TYPES = (
    "text", "textarea", "number", "select", "radio", "checkbox",
    "boolean", "secret", "date", "file",
)

_FIELD_NAME_PATTERN = r"^[A-Za-z0-9_.-]{1,64}$"


@dataclass(slots=True)
class ComponentSpec:
    data_schema: dict[str, Any]
    response_schema: dict[str, Any] | None
    blocking_default: bool
    description: str


def _obj(required: tuple[str, ...], properties: dict[str, dict[str, Any]]) -> dict[str, Any]:
    return {"type": "object", "required": list(required), "properties": properties}


def _arr(items: dict[str, Any], min_items: int | None = None) -> dict[str, Any]:
    schema: dict[str, Any] = {"type": "array", "items": items}
    if min_items is not None:
        schema["minItems"] = min_items
    return schema


_STR = {"type": "string"}
_NUM = {"type": "number"}
_INT = {"type": "integer"}
_BOOL = {"type": "boolean"}
_ANY_OBJECT = {"type": "object"}


def _enum(values: tuple[str, ...]) -> dict[str, Any]:
    return {"type": "string", "enum": list(values)}


_FORM_FIELD = _obj(
    ("name", "label", "type"),
    {
        "name": {"type": "string", "pattern": _FIELD_NAME_PATTERN},
        "label": {"type": "string", "minLength": 1},
        "type": _enum(FORM_FIELD_TYPES),
        "required": _BOOL,
        "options": _arr({"type": "any"}),
        "placeholder": _STR,
        "help": _STR,
        "min": _NUM,
        "max": _NUM,
        "step": _NUM,
        "accept": _arr(_STR),
        "multiple": _BOOL,
        "default": {"type": "scalar"},
    },
)

_LABELED_VALUE = _obj(("label", "value"), {"label": _STR, "value": _STR})

COMPONENT_TYPES: dict[str, ComponentSpec] = {
    "form": ComponentSpec(
        data_schema=_obj(
            ("fields",),
            {
                "title": _STR,
                "fields": _arr(_FORM_FIELD, 1),
                "submitLabel": _STR,
                "layout": _enum(("single", "stacked")),
            },
        ),
        response_schema=_obj(("values",), {"values": _ANY_OBJECT}),
        blocking_default=True,
        description="Collect structured input (including radio/choice cards and secure credentials).",
    ),
    "card": ComponentSpec(
        data_schema=_obj(
            ("title", "body"),
            {
                "title": _STR,
                "body": _STR,
                "items": _arr(_LABELED_VALUE),
                "status": _STR,
                "tone": _enum(("neutral", "success", "warning", "danger")),
                "actions": _arr(_obj(("id", "label"), {"id": _STR, "label": _STR, "style": _STR})),
            },
        ),
        response_schema={"type": "object", "properties": {"action": _STR}},
        blocking_default=False,
        description="Contextual information or result panel with optional actions.",
    ),
    "confirmation": ComponentSpec(
        data_schema=_obj(
            ("title", "message"),
            {
                "title": _STR,
                "message": _STR,
                "confirmLabel": _STR,
                "denyLabel": _STR,
                "details": _STR,
                "tone": _STR,
            },
        ),
        response_schema=_obj(("approved",), {"approved": _BOOL, "note": _STR}),
        blocking_default=True,
        description="Approve/deny gate that pauses the run until the user decides.",
    ),
    "plan": ComponentSpec(
        data_schema=_obj(
            ("steps",),
            {
                "title": _STR,
                "steps": _arr(
                    _obj(
                        ("id", "label", "status"),
                        {
                            "id": _STR,
                            "label": _STR,
                            "status": _enum(("pending", "active", "done", "failed", "skipped")),
                            "detail": _STR,
                        },
                    ),
                    1,
                ),
                "summary": _STR,
            },
        ),
        response_schema=None,
        blocking_default=False,
        description="Task plan / checklist / progress timeline, live-updated via ui.update.",
    ),
    "activity": ComponentSpec(
        data_schema=_obj(
            ("title", "status"),
            {
                "title": _STR,
                "tool": _STR,
                "status": _enum(("pending", "running", "done", "failed")),
                "steps": _arr(_obj(("label", "status"), {"label": _STR, "status": _STR})),
                "detail": _STR,
            },
        ),
        response_schema=None,
        blocking_default=False,
        description="Tool/subagent execution card.",
    ),
    "table": ComponentSpec(
        data_schema=_obj(
            ("columns", "rows"),
            {
                "title": _STR,
                "columns": _arr(_obj(("key", "label"), {"key": _STR, "label": _STR}), 1),
                "rows": _arr(_ANY_OBJECT),
                "caption": _STR,
            },
        ),
        response_schema=None,
        blocking_default=False,
        description="Structured rows with typed columns.",
    ),
    "chart": ComponentSpec(
        data_schema=_obj(
            ("chartType", "labels", "series"),
            {
                "title": _STR,
                "chartType": _enum(("bar", "line", "pie")),
                "labels": _arr(_STR),
                "series": _arr(_obj(("name", "values"), {"name": _STR, "values": _arr(_NUM)}), 1),
                "xLabel": _STR,
                "yLabel": _STR,
                "unit": _STR,
            },
        ),
        response_schema=None,
        blocking_default=False,
        description="Bar, line or pie chart rendered without a chart library.",
    ),
    "preview": ComponentSpec(
        data_schema=_obj(
            ("mediaType", "url"),
            {
                "title": _STR,
                "mediaType": _enum(("image", "video", "audio", "document")),
                "url": _STR,
                "mimeType": _STR,
                "caption": _STR,
                "downloadName": _STR,
            },
        ),
        response_schema=None,
        blocking_default=False,
        description="Image/video/audio/document preview.",
    ),
    "file_input": ComponentSpec(
        data_schema=_obj(
            ("label",),
            {
                "title": _STR,
                "label": _STR,
                "accept": _arr(_STR),
                "multiple": _BOOL,
                "maxBytes": _INT,
                "hint": _STR,
            },
        ),
        response_schema=_obj(
            ("files",),
            {
                "files": _arr(_obj(("name",), {"name": _STR, "size": _INT, "url": _STR, "mime": _STR})),
                "note": _STR,
            },
        ),
        blocking_default=True,
        description="Upload interface; files are uploaded through the existing uploads endpoint.",
    ),
    "error": ComponentSpec(
        data_schema=_obj(
            ("title", "message"),
            {
                "title": _STR,
                "message": _STR,
                "canRetry": _BOOL,
                "retryLabel": _STR,
                "details": _STR,
                "tone": _STR,
            },
        ),
        response_schema=_obj(("action",), {"action": _enum(("retry", "dismiss", "continue"))}),
        blocking_default=False,
        description="Error / retry / intervention card.",
    ),
    "summary": ComponentSpec(
        data_schema=_obj(
            ("title", "sections"),
            {
                "title": _STR,
                "sections": _arr(_obj((), {"heading": _STR, "text": _STR, "items": _arr(_STR)}), 1),
                "footer": _STR,
                "meta": _arr(_LABELED_VALUE),
            },
        ),
        response_schema=None,
        blocking_default=False,
        description="Structured final result.",
    ),
    "calculator": ComponentSpec(
        data_schema=_obj(
            ("inputs", "outputs"),
            {
                "title": _STR,
                "resetLabel": _STR,
                "note": _STR,
                "inputs": _arr(
                    _obj(
                        ("id", "label"),
                        {
                            "id": {"type": "string", "pattern": _FIELD_NAME_PATTERN},
                            "label": _STR,
                            "min": _NUM,
                            "max": _NUM,
                            "step": _NUM,
                            "default": {"type": "scalar"},
                            "value": {"type": "scalar"},
                            "prefix": _STR,
                            "suffix": _STR,
                            "help": _STR,
                            "decimals": _INT,
                        },
                    ),
                    1,
                ),
                "outputs": _arr(
                    _obj(
                        ("label", "expression"),
                        {
                            "label": _STR,
                            "expression": _STR,
                            "prefix": _STR,
                            "suffix": _STR,
                            "help": _STR,
                            "tone": _enum(("neutral", "success", "warning", "danger")),
                            "decimals": _INT,
                        },
                    ),
                    1,
                ),
            },
        ),
        response_schema=None,
        blocking_default=False,
        description="Interactive sliders with live computed outputs (client-side safe math).",
    ),
    "checklist": ComponentSpec(
        data_schema=_obj(
            ("items",),
            {
                "title": _STR,
                "showProgress": _BOOL,
                "items": _arr(
                    _obj(
                        ("label",),
                        {"id": _STR, "label": _STR, "done": _BOOL, "detail": _STR},
                    ),
                    1,
                ),
            },
        ),
        response_schema=None,
        blocking_default=False,
        description="Interactive checklist with live progress percentage.",
    ),
    "workflow": ComponentSpec(
        data_schema=_obj(
            ("nodes", "edges"),
            {
                "title": _STR,
                "nodes": _arr(
                    _obj(("id", "label"), {"id": _STR, "label": _STR, "type": _STR, "status": _STR}), 1
                ),
                "edges": _arr(_obj(("from", "to"), {"from": _STR, "to": _STR})),
                "layout": _STR,
            },
        ),
        response_schema=None,
        blocking_default=False,
        description="Diagram / architecture visualization from nodes and edges.",
    ),
}


def is_known(component_type: str) -> bool:
    return component_type in COMPONENT_TYPES


def _check(value: Any, schema: dict[str, Any], path: str, code: str) -> None:
    """Small recursive JSON-schema validator for the subset the registry uses."""
    kind = schema.get("type", "any")
    if kind == "any":
        return
    if kind == "object":
        if not isinstance(value, dict):
            raise ApiError(400, code, f"{path} must be an object")
        for key in schema.get("required", []):
            if key not in value:
                raise ApiError(400, code, f"{path} is missing required key '{key}'")
        for key, sub in (schema.get("properties") or {}).items():
            if key in value and isinstance(sub, dict):
                _check(value[key], sub, f"{path}.{key}", code)
        return
    if kind == "array":
        if not isinstance(value, list):
            raise ApiError(400, code, f"{path} must be an array")
        minimum = schema.get("minItems")
        if isinstance(minimum, int) and len(value) < minimum:
            raise ApiError(400, code, f"{path} must contain at least {minimum} item(s)")
        items = schema.get("items")
        if isinstance(items, dict):
            for index, item in enumerate(value):
                _check(item, items, f"{path}[{index}]", code)
        return
    if kind == "string":
        if not isinstance(value, str):
            raise ApiError(400, code, f"{path} must be a string")
        minimum = schema.get("minLength")
        if isinstance(minimum, int) and len(value) < minimum:
            raise ApiError(400, code, f"{path} must not be empty")
        pattern = schema.get("pattern")
        if isinstance(pattern, str) and not re.fullmatch(pattern, value):
            raise ApiError(400, code, f"{path} has an invalid format")
        enum = schema.get("enum")
        if isinstance(enum, list) and value not in enum:
            raise ApiError(400, code, f"{path} has an unsupported value")
        return
    if kind == "number":
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise ApiError(400, code, f"{path} must be a number")
        return
    if kind == "integer":
        if isinstance(value, bool) or not isinstance(value, int):
            raise ApiError(400, code, f"{path} must be an integer")
        return
    if kind == "boolean":
        if not isinstance(value, bool):
            raise ApiError(400, code, f"{path} must be a boolean")
        return
    if kind == "scalar":
        if value is None or isinstance(value, (dict, list)) or not isinstance(value, (str, bool, int, float)):
            raise ApiError(400, code, f"{path} must be a string, number or boolean")
        return
    raise ApiError(500, "internal_error", f"Unsupported schema type: {kind}")


def _validate_form_fields(data: dict[str, Any]) -> None:
    seen: set[str] = set()
    for index, raw in enumerate(data.get("fields") or []):
        if not isinstance(raw, dict):
            continue
        name = str(raw.get("name") or "")
        if name in seen:
            raise ApiError(400, "invalid_component", f"data.fields[{index}].name is a duplicate: {name}")
        seen.add(name)
        if raw.get("type") in ("select", "radio", "checkbox"):
            options = raw.get("options")
            if not isinstance(options, list) or not options:
                raise ApiError(
                    400, "invalid_component",
                    f"data.fields[{index}] of type '{raw.get('type')}' requires a non-empty 'options' list",
                )
            for opt_index, option in enumerate(options):
                path = f"data.fields[{index}].options[{opt_index}]"
                if isinstance(option, str):
                    if not option.strip():
                        raise ApiError(400, "invalid_component", f"{path} must not be empty")
                    continue
                if not isinstance(option, dict):
                    raise ApiError(400, "invalid_component", f"{path} must be a string or object")
                label = option.get("label")
                value = option.get("value")
                if not isinstance(label, str) or not label.strip():
                    raise ApiError(400, "invalid_component", f"{path}.label must be a non-empty string")
                if value is not None and (not isinstance(value, str) or not value.strip()):
                    raise ApiError(400, "invalid_component", f"{path}.value must be a non-empty string")
                if option.get("description") is not None and not isinstance(option.get("description"), str):
                    raise ApiError(400, "invalid_component", f"{path}.description must be a string")


def _check_field_value(name: str, field_type: str, value: Any) -> None:
    path = f"response.values.{name}"
    if field_type in ("text", "textarea", "secret", "date", "select", "radio"):
        if not isinstance(value, str):
            raise ApiError(400, "invalid_response", f"{path} must be a string")
    elif field_type == "number":
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            raise ApiError(400, "invalid_response", f"{path} must be a number")
    elif field_type == "checkbox":
        if not isinstance(value, list) or not all(isinstance(item, str) for item in value):
            raise ApiError(400, "invalid_response", f"{path} must be an array of strings")
    elif field_type == "boolean":
        if not isinstance(value, bool):
            raise ApiError(400, "invalid_response", f"{path} must be a boolean")
    elif field_type == "file":
        if not isinstance(value, list):
            raise ApiError(400, "invalid_response", f"{path} must be an array")
        for index, item in enumerate(value):
            if not isinstance(item, dict) or not isinstance(item.get("name"), str):
                raise ApiError(400, "invalid_response", f"{path}[{index}] must be an object with a name")


def _validate_form_response(response: dict[str, Any], data: dict[str, Any]) -> None:
    values = response.get("values")
    if not isinstance(values, dict):
        raise ApiError(400, "invalid_response", "response.values must be an object")
    fields = data.get("fields")
    if not isinstance(fields, list):
        return
    for raw in fields:
        if not isinstance(raw, dict):
            continue
        name = str(raw.get("name") or "")
        field_type = str(raw.get("type") or "")
        if name not in values:
            if raw.get("required"):
                raise ApiError(400, "invalid_response", f"response.values is missing required field '{name}'")
            continue
        value = values[name]
        if value is None:
            if raw.get("required"):
                raise ApiError(400, "invalid_response", f"response.values['{name}'] must not be null")
            continue
        _check_field_value(name, field_type, value)


def validate_data(component_type: str, data: Any) -> None:
    """Validate an AI-supplied component payload. Raises ApiError(400)."""
    spec = COMPONENT_TYPES.get(component_type)
    if spec is None:
        raise ApiError(400, "unknown_component", f"Unknown component type: {component_type}")
    if not isinstance(data, dict):
        raise ApiError(400, "invalid_component", "data must be an object")
    _check(data, spec.data_schema, "data", "invalid_component")
    if component_type == "form":
        _validate_form_fields(data)
    elif component_type == "calculator":
        input_ids: set[str] = set()
        for index, item in enumerate(data.get("inputs") or []):
            if not isinstance(item, dict):
                continue
            input_id = str(item.get("id") or "")
            if input_id in input_ids:
                raise ApiError(400, "invalid_component", f"data.inputs[{index}].id is a duplicate: {input_id}")
            input_ids.add(input_id)
            minimum = item.get("min")
            maximum = item.get("max")
            if isinstance(minimum, (int, float)) and isinstance(maximum, (int, float)) and minimum >= maximum:
                raise ApiError(400, "invalid_component", f"data.inputs[{index}].max must be greater than min")
            if isinstance(item.get("step"), (int, float)) and item["step"] <= 0:
                raise ApiError(400, "invalid_component", f"data.inputs[{index}].step must be greater than 0")
        for index, output in enumerate(data.get("outputs") or []):
            if not isinstance(output, dict):
                continue
            expression = output.get("expression")
            if not isinstance(expression, str) or not expression.strip() or len(expression) > 500:
                raise ApiError(400, "invalid_component", f"data.outputs[{index}].expression is invalid")
            if not _CALC_EXPRESSION.fullmatch(expression):
                raise ApiError(400, "invalid_component", f"data.outputs[{index}].expression contains unsupported characters")
            unknown = [
                name for name in _CALC_IDENTIFIER.findall(expression)
                if name not in input_ids and name not in _CALC_FUNCTIONS
            ]
            if unknown:
                raise ApiError(400, "invalid_component", f"data.outputs[{index}].expression references unknown '{unknown[0]}'")


def validate_response(component_type: str, response: Any, data: dict | None = None) -> None:
    """Validate a user-supplied response. Raises ApiError(400).

    ``data`` is the interaction's stored component payload; when provided,
    form responses are checked field-by-field (types + required presence).
    """
    spec = COMPONENT_TYPES.get(component_type)
    if spec is None:
        raise ApiError(400, "unknown_component", f"Unknown component type: {component_type}")
    schema = spec.response_schema
    if response is None:
        if schema is not None and schema.get("required"):
            raise ApiError(400, "invalid_response", f"{component_type} requires a response")
        return
    if schema is None:
        raise ApiError(400, "invalid_response", f"{component_type} does not accept a response")
    if not isinstance(response, dict):
        raise ApiError(400, "invalid_response", "response must be an object")
    _check(response, schema, "response", "invalid_response")
    if component_type == "form" and isinstance(data, dict):
        _validate_form_response(response, data)


def secret_fields(component_type: str, data: dict | None) -> list[str]:
    """Field names whose values must never be stored or exposed in plaintext."""
    if component_type != "form" or not isinstance(data, dict):
        return []
    fields = data.get("fields")
    if not isinstance(fields, list):
        return []
    return [
        str(field.get("name"))
        for field in fields
        if isinstance(field, dict) and field.get("type") == "secret" and isinstance(field.get("name"), str)
    ]
