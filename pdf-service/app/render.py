"""Renderizado del documento A4 con Jinja2 + WeasyPrint (AGNOSTIC-20)."""

import os
import uuid
from datetime import date
from pathlib import Path

from jinja2 import Environment, FileSystemLoader, select_autoescape
from weasyprint import CSS, HTML

from .models import SolicitudPDF

_BASE = Path(__file__).parent
_PLANTILLAS = _BASE / "templates"
_ESTATICOS = _BASE / "static"

# Se cargan una sola vez por proceso: la plantilla y la hoja de estilos
# no cambian entre peticiones.
_entorno = Environment(
    loader=FileSystemLoader(_PLANTILLAS),
    autoescape=select_autoescape(["html"]),
)
_plantilla = _entorno.get_template("documento.html")
_estilos = CSS(filename=str(_PLANTILLAS / "documento.css"))


def renderizar_html(solicitud: SolicitudPDF) -> str:
    datos = solicitud.datos
    fecha = datos.fecha_alta or date.today()
    return _plantilla.render(
        d=datos,
        numero_socio=f"{datos.numero_socio:06d}",
        fecha=fecha.strftime("%d/%m/%Y"),
        transaccion_id=solicitud.transaccion_id,
    )


def generar_pdf(solicitud: SolicitudPDF, destino: Path) -> None:
    """Genera el PDF y lo deja en `destino`.

    Se escribe primero en un fichero temporal del mismo directorio y luego se
    renombra: quien lea `destino` nunca ve un PDF a medias, y dos peticiones
    de la misma transacción no se pisan a mitad de escritura.
    """
    destino.parent.mkdir(parents=True, exist_ok=True)
    temporal = destino.with_name(f".{destino.name}.{uuid.uuid4().hex}.tmp")
    try:
        HTML(string=renderizar_html(solicitud), base_url=str(_ESTATICOS)).write_pdf(
            temporal, stylesheets=[_estilos]
        )
        os.replace(temporal, destino)
    finally:
        temporal.unlink(missing_ok=True)
