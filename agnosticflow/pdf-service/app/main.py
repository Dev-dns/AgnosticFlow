"""Microservicio generador de PDF (E4 · AGNOSTIC-18/19/21).

API interna, solo accesible desde la red de Docker:
  POST /generate  -> genera el PDF y devuelve su URI
  GET  /health    -> healthcheck de Docker
"""

import json
import logging
import os
import time
from pathlib import Path

from fastapi import FastAPI, Request
from fastapi.concurrency import run_in_threadpool
from fastapi.responses import JSONResponse
from pydantic import ValidationError

from .models import SolicitudPDF, traducir_errores
from .render import generar_pdf

PDF_DIR = Path(os.environ.get("PDF_DIR", "/data/pdfs"))
MAX_BYTES = 64 * 1024  # el payload real ocupa menos de 1 KB

log = logging.getLogger("pdf_service")
logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s %(message)s")
# WeasyPrint registra cada paso del renderizado en INFO: demasiado ruido.
logging.getLogger("weasyprint").setLevel(logging.WARNING)
logging.getLogger("fontTools").setLevel(logging.WARNING)

# Sin /docs ni /openapi.json: es una API interna y no necesita exponerlos.
app = FastAPI(title="AgnosticFlow PDF", docs_url=None, redoc_url=None, openapi_url=None)


def _rechazo(errores: list[dict[str, str]]) -> JSONResponse:
    return JSONResponse(status_code=400, content={"estado": "RECHAZADO", "errores": errores})


def _error_body(mensaje: str) -> JSONResponse:
    return _rechazo([{"campo": "body", "mensaje": mensaje}])


@app.exception_handler(Exception)
async def error_inesperado(request: Request, exc: Exception) -> JSONResponse:
    # Cualquier fallo no previsto se queda en esta petición: el worker sigue
    # vivo y el contenedor no se reinicia (AGNOSTIC-21).
    log.exception("Error inesperado en %s %s", request.method, request.url.path)
    return JSONResponse(
        status_code=500,
        content={"estado": "ERROR", "mensaje": "Error interno al generar el PDF"},
    )


@app.get("/health")
def health() -> JSONResponse:
    if not os.access(PDF_DIR, os.W_OK):
        return JSONResponse(
            status_code=503,
            content={"estado": "ERROR", "mensaje": f"No se puede escribir en {PDF_DIR}"},
        )
    return JSONResponse(content={"estado": "OK"})


@app.post("/generate")
async def generate(request: Request) -> JSONResponse:
    # El cuerpo se lee y valida a mano (no con un parámetro tipado de FastAPI)
    # para devolver siempre 400 con el formato del E3, también con JSON mal
    # formado, cuerpo vacío o sin Content-Type (FastAPI respondería 422).
    longitud = request.headers.get("content-length")
    if longitud and longitud.isdigit() and int(longitud) > MAX_BYTES:
        return _error_body(f"El cuerpo supera {MAX_BYTES // 1024} KB")
    cuerpo = await request.body()
    if len(cuerpo) > MAX_BYTES:
        return _error_body(f"El cuerpo supera {MAX_BYTES // 1024} KB")

    try:
        datos = json.loads(cuerpo)
    except ValueError:  # JSON mal formado, cuerpo vacío o UTF-8 inválido
        return _error_body("JSON mal formado")
    if not isinstance(datos, dict):
        return _error_body("El cuerpo debe ser un objeto JSON")

    try:
        solicitud = SolicitudPDF.model_validate(datos)
    except ValidationError as e:
        errores = traducir_errores(e)
        log.warning("Solicitud rechazada: %s", ", ".join(x["campo"] for x in errores))
        return _rechazo(errores)

    # tenant_id y transaccion_id ya son UUID validados: la ruta no puede
    # salirse de PDF_DIR.
    destino = PDF_DIR / str(solicitud.tenant_id) / f"{solicitud.transaccion_id}.pdf"
    inicio = time.perf_counter()
    # WeasyPrint es CPU y bloqueante: se ejecuta en el pool de hilos para no
    # parar el bucle de eventos mientras llegan otras peticiones.
    await run_in_threadpool(generar_pdf, solicitud, destino)
    duracion_ms = round((time.perf_counter() - inicio) * 1000)

    log.info(
        "PDF generado tenant=%s transaccion=%s en %d ms",
        solicitud.tenant_id, solicitud.transaccion_id, duracion_ms,
    )
    return JSONResponse(
        status_code=201,
        content={
            "estado": "GENERADO",
            "transaccion_id": str(solicitud.transaccion_id),
            "pdf_uri": destino.as_uri(),
            "duracion_ms": duracion_ms,
        },
    )
