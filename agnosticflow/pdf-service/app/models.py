"""Modelos de entrada de POST /generate (AGNOSTIC-21).

Los campos de `datos` siguen los nombres del payload de ingesta
(docs/payload.md), para que n8n los pase tal cual los lee de la BBDD.
"""

from datetime import date
from typing import Annotated
from uuid import UUID

from pydantic import BaseModel, ConfigDict, Field, StringConstraints, ValidationError


def _texto(max_length: int, **kwargs) -> type[str]:
    return Annotated[
        str,
        StringConstraints(strip_whitespace=True, min_length=1, max_length=max_length, **kwargs),
    ]


class DatosDocumento(BaseModel):
    """Variables de la plantilla del PDF."""

    model_config = ConfigDict(extra="ignore")

    empresa: _texto(150)
    nombre_completo: _texto(150)
    dni_nie: _texto(20, to_upper=True)
    telefono: _texto(16, pattern=r"^\+?[0-9]{9,15}$")
    email: _texto(255, pattern=r"^[^@\s]+@[^@\s]+\.[^@\s]+$")
    servicio: _texto(150)
    numero_socio: int = Field(ge=1)
    # Si no llega, se usa la fecha del día en que se genera el PDF.
    fecha_alta: date | None = None


class SolicitudPDF(BaseModel):
    model_config = ConfigDict(extra="ignore")

    transaccion_id: UUID
    tenant_id: UUID
    datos: DatosDocumento


_MENSAJES = {
    "missing": "Campo obligatorio",
    "uuid_parsing": "Debe ser un UUID válido",
    "uuid_type": "Debe ser un UUID válido",
    "string_type": "Debe ser texto",
    "string_too_short": "No puede estar vacío",
    "string_pattern_mismatch": "Formato no válido",
    "int_type": "Debe ser un número entero",
    "int_parsing": "Debe ser un número entero",
    "int_from_float": "Debe ser un número entero",
    "greater_than_equal": "Debe ser mayor o igual que 1",
    "date_type": "Debe ser una fecha con formato AAAA-MM-DD",
    "date_parsing": "Debe ser una fecha con formato AAAA-MM-DD",
    "date_from_datetime_parsing": "Debe ser una fecha con formato AAAA-MM-DD",
    "date_from_datetime_inexact": "Debe ser una fecha con formato AAAA-MM-DD",
    "model_type": "Debe ser un objeto JSON",
    "model_attributes_type": "Debe ser un objeto JSON",
}


def traducir_errores(error: ValidationError) -> list[dict[str, str]]:
    """Convierte los errores de Pydantic al formato de rechazo del E3:
    [{"campo": "datos.email", "mensaje": "..."}]. Nunca incluye el valor
    recibido, para no devolver ni registrar datos personales."""
    errores = []
    for e in error.errors(include_input=False, include_url=False):
        campo = ".".join(str(p) for p in e["loc"]) or "body"
        if e["type"] == "string_too_long":
            mensaje = f"Máximo {e['ctx']['max_length']} caracteres"
        else:
            mensaje = _MENSAJES.get(e["type"], "Valor no válido")
        errores.append({"campo": campo, "mensaje": mensaje})
    return errores
