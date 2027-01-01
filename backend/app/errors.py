"""Uniform, safe error envelopes."""
from __future__ import annotations

import logging
import uuid
from typing import Any

from fastapi import Request
from fastapi.responses import JSONResponse
from starlette.exceptions import HTTPException as StarletteHTTPException

log = logging.getLogger(__name__)


class ApiError(Exception):
    def __init__(self, status: int, code: str, message: str, details: dict[str, Any] | None = None):
        super().__init__(message)
        self.status = status
        self.code = code
        self.message = message
        self.details = details or {}


def _correlation_id(request: Request) -> str:
    current = getattr(request.state, "correlation_id", None)
    if isinstance(current, str) and current:
        return current
    inbound = request.headers.get("X-Correlation-ID")
    correlation_id = inbound if inbound else str(uuid.uuid4())
    request.state.correlation_id = correlation_id
    return correlation_id


def _error_body(code: str, message: str, correlation_id: str, details: dict[str, Any] | None = None) -> dict[str, Any]:
    error: dict[str, Any] = {"code": code, "message": message, "correlation_id": correlation_id}
    if details:
        error["details"] = details
    return {"error": error}


async def api_error_handler(request: Request, exc: ApiError) -> JSONResponse:
    correlation_id = _correlation_id(request)
    return JSONResponse(
        status_code=exc.status,
        content=_error_body(exc.code, exc.message, correlation_id, exc.details),
        headers={"X-Correlation-ID": correlation_id},
    )


async def http_error_handler(request: Request, exc: StarletteHTTPException) -> JSONResponse:
    correlation_id = _correlation_id(request)
    codes = {
        400: "bad_request",
        401: "unauthorized",
        403: "forbidden",
        404: "not_found",
        405: "method_not_allowed",
        409: "conflict",
        422: "validation_error",
        429: "rate_limited",
    }
    code = codes.get(exc.status_code, "http_error")
    headers = dict(exc.headers or {})
    headers["X-Correlation-ID"] = correlation_id
    return JSONResponse(
        status_code=exc.status_code,
        content=_error_body(code, str(exc.detail), correlation_id),
        headers=headers,
    )


async def unexpected_error_handler(request: Request, exc: Exception) -> JSONResponse:
    correlation_id = _correlation_id(request)
    log.exception("Unhandled error", extra={"correlation_id": correlation_id})
    return JSONResponse(
        status_code=500,
        content=_error_body(
            "internal_error", "An unexpected error occurred.", correlation_id
        ),
        headers={"X-Correlation-ID": correlation_id},
    )
