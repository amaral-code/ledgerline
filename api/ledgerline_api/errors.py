"""SQLSTATE -> HTTP. As regras moram no banco; a API só traduz o erro."""
from __future__ import annotations

import psycopg
from fastapi import Request
from fastapi.responses import JSONResponse

SQLSTATE_TO_HTTP: dict[str, int] = {
    "23514": 422,  # check_violation: saldo insuficiente, lançamento desbalanceado
    "LG409": 409,  # idempotency key reutilizada com payload diferente
    "23505": 409,  # unique_violation: estorno duplicado, conta com atributos diferentes
    "P0002": 404,  # no_data_found: conta/lançamento inexistente (ou de outro tenant)
    "22023": 400,  # invalid_parameter_value: payload malformado
    "22P02": 400,  # invalid_text_representation: uuid inválido etc.
    "42501": 403,  # insufficient_privilege: tenant ausente
}


async def db_error_handler(_: Request, exc: psycopg.Error) -> JSONResponse:
    code = exc.sqlstate or ""
    status = SQLSTATE_TO_HTTP.get(code, 500)
    diag = exc.diag
    body = {"error": {"sqlstate": code, "message": diag.message_primary if status != 500 else "internal error"}}
    if diag.message_detail and status != 500:
        body["error"]["detail"] = diag.message_detail
    return JSONResponse(status_code=status, content=body)
