"""Content-block protocol: versioned structured AI response blocks.

The AI chooses the response format appropriate to the task (markdown, prompt, code,
table, chart, diagram, media, plan, confirmation …) by calling the ``respond_blocks``
built-in tool with a list of typed blocks. The backend validates every block against
its schema, stores the validated blocks as the assistant message's ``context.blocks``,
and emits a run event so the frontend can render each block with a dedicated native
component.

The renderer supports rich document blocks (markdown, prompt, code, diagram,
media, table, chart), structured layout blocks (message, metrics, progress,
checklist, calculator, sources, workflow, activity, plan, summary, error), and
interactive components (form, confirmation) delegated to the dynamic-UI system.

All model-supplied block content is validated (type, max length, required fields) —
never executed as HTML/JS. Unknown block types are rejected. The protocol is
versioned so new block types can be added without breaking older clients.
"""
from __future__ import annotations

import re
from typing import Any

# Content-block protocol version. Bump on breaking schema changes.
BLOCKS_PROTOCOL_VERSION = 1

MAX_BLOCKS = 20
MAX_TEXT_LENGTH = 200_000
MAX_ITEMS = 200
_CALC_INPUT_ID = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*$")
_CALC_EXPRESSION = re.compile(r"^[A-Za-z0-9_.+\-*/(),%\s]+$")
_CALC_IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z0-9_]*")
_CALC_FUNCTIONS = {"round", "floor", "ceil", "abs", "min", "max", "sqrt"}

BlockSpec = dict[str, Any]


def _text_field(required: bool = True, max_length: int = MAX_TEXT_LENGTH) -> dict[str, Any]:
    return {"type": "string", "required": required, "max_length": max_length}


def _str_list(field: str, max_items: int = MAX_ITEMS) -> dict[str, Any]:
    return {"field": field, "type": "list_of_string", "required": False, "max_items": max_items}


def _map_list(field: str, required: bool = True, max_items: int = MAX_ITEMS) -> dict[str, Any]:
    return {"field": field, "type": "list_of_map", "required": required, "max_items": max_items}


# Block type definitions: fields each block type requires/allows.
BLOCK_TYPES: dict[str, dict[str, Any]] = {
    # Render-only (new native widgets)
    "markdown": {
        "label": "Rich Markdown",
        "fields": {"content": _text_field()},
    },
    "prompt": {
        "label": "Prompt / Writing Block",
        "fields": {
            "content": _text_field(),
            "title": _text_field(required=False, max_length=200),
        },
    },
    "code": {
        "label": "Code Block",
        "fields": {
            "content": _text_field(),
            "language": _text_field(required=False, max_length=48),
            "title": _text_field(required=False, max_length=200),
        },
    },
    "diagram": {
        "label": "Diagram",
        "fields": {
            "content": _text_field(),
            "diagram_type": {"type": "string", "required": False, "max_length": 32},
            "title": _text_field(required=False, max_length=200),
        },
    },
    "media": {
        "label": "Media Preview",
        "fields": {
            "url": _text_field(max_length=4000),
            "media_type": {"type": "string", "required": False, "max_length": 32},
            "title": _text_field(required=False, max_length=200),
            "caption": _text_field(required=False, max_length=1000),
            "source": _text_field(required=False, max_length=200),
        },
    },
    "message": {
        "label": "Message Draft",
        "fields": {
            "content": _text_field(),
            "title": _text_field(required=False, max_length=200),
        },
    },
    "metrics": {
        "label": "Metric Cards",
        "fields": {
            "items": _map_list("items"),
            "title": _text_field(required=False, max_length=200),
        },
    },
    "progress": {
        "label": "Progress / Budget Bars",
        "fields": {
            "items": _map_list("items"),
            "title": _text_field(required=False, max_length=200),
            "subtitle": _text_field(required=False, max_length=1000),
            "badge": _text_field(required=False, max_length=120),
            "header_value": _text_field(required=False, max_length=120),
            "footer_label": _text_field(required=False, max_length=200),
            "footer_value": _text_field(required=False, max_length=120),
        },
    },
    "checklist": {
        "label": "Interactive Checklist",
        "fields": {
            "items": _map_list("items"),
            "title": _text_field(required=False, max_length=200),
            "show_progress": {"type": "boolean", "required": False},
        },
    },
    "calculator": {
        "label": "Interactive Calculator",
        "fields": {
            "inputs": _map_list("inputs"),
            "outputs": _map_list("outputs"),
            "title": _text_field(required=False, max_length=200),
            "reset_label": _text_field(required=False, max_length=80),
            "note": _text_field(required=False, max_length=1000),
        },
    },
    "sources": {
        "label": "Source Citations",
        "fields": {
            "items": _map_list("items"),
            "title": _text_field(required=False, max_length=200),
        },
    },
    # Interactive / structured (delegate to existing DynamicComponent widgets)
    "table": {
        "label": "Table",
        "fields": {
            "headers": _str_list("headers"),
            "rows": {"field": "rows", "type": "list_of_list", "required": True, "max_items": MAX_ITEMS},
            "title": _text_field(required=False, max_length=200),
        },
    },
    "chart": {
        "label": "Chart",
        "fields": {
            "chart_type": {"type": "string", "required": False, "max_length": 32},
            "labels": _str_list("labels"),
            "values": {"field": "values", "type": "list_of_number", "required": True, "max_items": MAX_ITEMS},
            "title": _text_field(required=False, max_length=200),
        },
    },
    "plan": {
        "label": "Task Plan",
        "fields": {
            "steps": {"field": "steps", "type": "list_of_map", "required": True, "max_items": MAX_ITEMS},
            "title": _text_field(required=False, max_length=200),
        },
    },
    "confirmation": {
        "label": "Confirmation",
        "fields": {
            "message": _text_field(),
            "action_label": _text_field(required=False, max_length=120),
        },
    },
    "error": {
        "label": "Error",
        "fields": {"message": _text_field()},
    },
    "summary": {
        "label": "Summary",
        "fields": {
            "items": {"field": "items", "type": "list_of_map", "required": True, "max_items": MAX_ITEMS},
            "title": _text_field(required=False, max_length=200),
        },
    },
    "workflow": {
        "label": "Workflow",
        "fields": {
            "steps": _map_list("steps"),
            "title": _text_field(required=False, max_length=200),
            "subtitle": _text_field(required=False, max_length=1000),
        },
    },
    "activity": {
        "label": "Activity",
        "fields": {
            "items": _map_list("items"),
            "title": _text_field(required=False, max_length=200),
        },
    },
    "form": {
        "label": "Form",
        "fields": {
            "fields": _map_list("fields"),
            "title": _text_field(required=False, max_length=200),
        },
    },
}


def is_known_block_type(block_type: str) -> bool:
    return block_type in BLOCK_TYPES


def block_type_label(block_type: str) -> str:
    spec = BLOCK_TYPES.get(block_type)
    return spec["label"] if spec else block_type


def _validate_field(value: Any, spec: dict[str, Any], path: str, issues: list[str]) -> Any:
    """Validate and normalise a single field. Returns the cleaned value."""
    field_type = spec.get("type", "string")
    if field_type == "string":
        if not isinstance(value, str):
            issues.append(f"{path}: expected string")
            return None
        max_len = spec.get("max_length", MAX_TEXT_LENGTH)
        return value[:max_len]
    if field_type == "list_of_string":
        if not isinstance(value, list):
            issues.append(f"{path}: expected list of strings")
            return []
        result = [str(v)[:500] for v in value[: spec.get("max_items", MAX_ITEMS)]]
        return result
    if field_type == "list_of_number":
        if not isinstance(value, list):
            issues.append(f"{path}: expected list of numbers")
            return []
        result = []
        for v in value[: spec.get("max_items", MAX_ITEMS)]:
            if isinstance(v, (int, float)) and not isinstance(v, bool):
                result.append(v)
            elif isinstance(v, str):
                try:
                    result.append(float(v))
                except ValueError:
                    issues.append(f"{path}: invalid number '{v[:50]}'")
            else:
                issues.append(f"{path}: non-numeric value")
        return result
    if field_type == "list_of_list":
        if not isinstance(value, list):
            issues.append(f"{path}: expected list of lists")
            return []
        result = []
        for row in value[: spec.get("max_items", MAX_ITEMS)]:
            if isinstance(row, list):
                result.append([str(c)[:500] for c in row[:50]])
            else:
                result.append([str(row)[:500]])
        return result
    if field_type == "list_of_map":
        if not isinstance(value, list):
            issues.append(f"{path}: expected list of objects")
            return []
        result = []
        for item in value[: spec.get("max_items", MAX_ITEMS)]:
            if isinstance(item, dict):
                result.append({str(k)[:100]: v for k, v in item.items() if isinstance(v, (str, int, float, bool, list, dict))})
            else:
                issues.append(f"{path}: expected object, got {type(item).__name__}")
        return result
    if field_type == "number":
        if isinstance(value, bool) or not isinstance(value, (int, float)):
            issues.append(f"{path}: expected number")
            return None
        return value
    if field_type == "boolean":
        if not isinstance(value, bool):
            issues.append(f"{path}: expected boolean")
            return None
        return value
    issues.append(f"{path}: unknown field type {field_type}")
    return None


def _item_label(item: dict[str, Any]) -> str:
    return str(item.get("label") or item.get("title") or item.get("name") or "").strip()


def _validate_semantics(
    block_type: str, data: dict[str, Any], index: int, issues: list[str]
) -> bool:
    """Validate required nested fields for the structured blocks."""
    path = f"blocks[{index}] ({block_type})"

    def require_items(field: str) -> list[dict[str, Any]] | None:
        raw = data.get(field)
        if not isinstance(raw, list) or not raw:
            issues.append(f"{path}: '{field}' must be a non-empty list")
            return None
        items = [item for item in raw if isinstance(item, dict)]
        if len(items) != len(raw):
            issues.append(f"{path}: '{field}' must contain only objects")
            return None
        return items

    if block_type in ("metrics", "progress", "checklist", "sources", "workflow", "activity"):
        field = "steps" if block_type in ("workflow",) else "items"
        items = require_items(field)
        if items is None:
            return False
        for j, item in enumerate(items):
            if not _item_label(item):
                issues.append(f"{path}.{field}[{j}]: requires a label/title")
                return False
            if block_type == "progress":
                value = item.get("value")
                if isinstance(value, bool) or not isinstance(value, (int, float)):
                    issues.append(f"{path}.{field}[{j}].value: expected number")
                    return False
        return True

    if block_type == "calculator":
        inputs = require_items("inputs")
        outputs = require_items("outputs")
        if inputs is None or outputs is None:
            return False
        input_ids: set[str] = set()
        for j, item in enumerate(inputs):
            input_id = str(item.get("id") or "").strip()
            if not _CALC_INPUT_ID.fullmatch(input_id):
                issues.append(f"{path}.inputs[{j}].id: must be a valid identifier")
                return False
            if input_id in input_ids:
                issues.append(f"{path}.inputs[{j}].id: duplicate identifier '{input_id}'")
                return False
            input_ids.add(input_id)
            if not _item_label(item):
                issues.append(f"{path}.inputs[{j}]: requires a label")
                return False
            for key in ("min", "max", "step", "value", "default"):
                if key in item and (
                    isinstance(item[key], bool) or not isinstance(item[key], (int, float))
                ):
                    issues.append(f"{path}.inputs[{j}].{key}: expected number")
                    return False
            if "min" in item and "max" in item and item["min"] >= item["max"]:
                issues.append(f"{path}.inputs[{j}]: max must be greater than min")
                return False
            if "step" in item and item["step"] <= 0:
                issues.append(f"{path}.inputs[{j}].step: must be greater than 0")
                return False
        for j, item in enumerate(outputs):
            if not _item_label(item):
                issues.append(f"{path}.outputs[{j}]: requires a label")
                return False
            expression = item.get("expression")
            if not isinstance(expression, str) or not expression.strip():
                issues.append(f"{path}.outputs[{j}].expression: required")
                return False
            if len(expression) > 500 or not _CALC_EXPRESSION.fullmatch(expression):
                issues.append(f"{path}.outputs[{j}].expression: contains unsupported characters")
                return False
            identifiers = _CALC_IDENTIFIER.findall(expression)
            unknown = [name for name in identifiers if name not in input_ids and name not in _CALC_FUNCTIONS]
            if unknown:
                issues.append(
                    f"{path}.outputs[{j}].expression: unknown identifier '{unknown[0]}'"
                )
                return False
        return True

    return True


def validate_blocks(blocks: Any) -> tuple[list[dict[str, Any]], list[str]]:
    """Validate a list of content blocks. Returns (clean_blocks, issues).

    Unknown block types and malformed fields are rejected (never passed through).
    """
    issues: list[str] = []
    if not isinstance(blocks, list):
        return [], ["blocks: expected a list of block objects"]
    if len(blocks) > MAX_BLOCKS:
        blocks = blocks[:MAX_BLOCKS]
    clean: list[dict[str, Any]] = []
    for i, block in enumerate(blocks):
        if not isinstance(block, dict):
            issues.append(f"blocks[{i}]: expected object")
            continue
        block_type = str(block.get("type") or "").strip().lower()
        if not is_known_block_type(block_type):
            issues.append(f"blocks[{i}]: unknown block type '{block_type[:60]}'")
            continue
        spec = BLOCK_TYPES[block_type]
        if block_type == "checklist" and isinstance(block.get("items"), list):
            block = dict(block)
            block["items"] = [
                {**item, "done": item["checked"]} if isinstance(item, dict)
                and "done" not in item and "checked" in item else item
                for item in block["items"]
            ]
        data: dict[str, Any] = {}
        for field_name, field_spec in spec.get("fields", {}).items():
            value = block.get(field_name)
            if value is None or (isinstance(value, str) and not value.strip()):
                if field_spec.get("required"):
                    issues.append(f"blocks[{i}] ({block_type}): missing required field '{field_name}'")
                continue
            cleaned = _validate_field(value, field_spec, f"blocks[{i}].{field_name}", issues)
            if cleaned is not None:
                data[field_name] = cleaned
        # Verify all required fields present
        for field_name, field_spec in spec.get("fields", {}).items():
            if field_spec.get("required") and field_name not in data:
                issues.append(f"blocks[{i}] ({block_type}): missing required field '{field_name}'")
        if not data:
            issues.append(f"blocks[{i}] ({block_type}): no valid fields")
            continue
        if not _validate_semantics(block_type, data, i, issues):
            continue
        clean.append({"type": block_type, "data": data})
    return clean, issues


def is_valid_blocks(blocks: Any) -> bool:
    clean, _ = validate_blocks(blocks)
    return len(clean) > 0