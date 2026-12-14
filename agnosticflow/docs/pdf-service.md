# Microservicio generador de PDF (E4)

Contenedor `pdf-generator` (Python 3.12 + FastAPI + WeasyPrint) que recibe los
datos de una transacción, genera el documento A4 de inscripción y lo guarda en
un volumen compartido. Saca de n8n el trabajo pesado de CPU (HU-02).

- **URL interna:** `http://pdf-generator:8000`. No publica puertos en el host:
  solo se llega desde la red `agnosticflow_network` (por ejemplo, desde n8n).
- **Volumen:** `pdf_data`, montado en `/data/pdfs` (lectura y escritura en
  `pdf-generator`, solo lectura en `n8n`).
- **Concurrencia:** `WEB_CONCURRENCY` procesos de uvicorn (variable
  `PDF_WORKERS` del `.env`, 2 por defecto). Dentro de cada proceso, el
  renderizado se ejecuta en un pool de hilos.

## `POST /generate`

Cabecera `Content-Type: application/json`. Cuerpo de hasta 64 KB.

| Campo | Tipo | Regla |
|---|---|---|
| `transaccion_id` | string (UUID) | Obligatorio. Da nombre al fichero. |
| `tenant_id` | string (UUID) | Obligatorio. Carpeta del tenant. |
| `datos.empresa` | string | 1–150 caracteres. Nombre del tenant (cabecera, firma y responsable RGPD). |
| `datos.nombre_completo` | string | 1–150 caracteres |
| `datos.dni_nie` | string | 1–20 caracteres. Se muestra en mayúsculas. |
| `datos.telefono` | string | `^\+?[0-9]{9,15}$` (ya normalizado por la ingesta) |
| `datos.email` | string | `usuario@dominio.tld`, hasta 255 caracteres |
| `datos.servicio` | string | 1–150 caracteres |
| `datos.numero_socio` | entero | ≥ 1. Se muestra con 6 cifras (`000042`). |
| `datos.fecha_alta` | string (fecha) | Opcional, `AAAA-MM-DD`. Si falta, la fecha del día. |

Los nombres de `datos` son los mismos que los del payload de ingesta
([`payload.md`](payload.md)). A los textos se les quitan los espacios del
principio y del final. Los campos que sobran se ignoran.

```json
{
  "transaccion_id": "a73fe407-ce27-4230-9e73-e88b63606b9d",
  "tenant_id": "11111111-1111-4111-8111-111111111111",
  "datos": {
    "empresa": "Gimnasio Peñalara S.L.",
    "nombre_completo": "Ana García López",
    "dni_nie": "12345678Z",
    "telefono": "+34600123456",
    "email": "ana.garcia@example.com",
    "servicio": "Inscripción anual",
    "numero_socio": 42
  }
}
```

### Respuestas

| Caso | HTTP | Cuerpo |
|---|---|---|
| PDF generado | `201 Created` | `{ "estado": "GENERADO", "transaccion_id": "…", "pdf_uri": "file:///data/pdfs/{tenant_id}/{transaccion_id}.pdf", "duracion_ms": 120 }` |
| JSON mal formado, cuerpo vacío, no es un objeto, campos que faltan o no válidos | `400 Bad Request` | `{ "estado": "RECHAZADO", "errores": [ { "campo": "datos.email", "mensaje": "Formato no válido" } ] }` |
| Error inesperado al generar | `500 Internal Server Error` | `{ "estado": "ERROR", "mensaje": "Error interno al generar el PDF" }` |

- El 400 tiene el mismo formato que el del webhook de ingesta y devuelve
  **todos** los errores a la vez. Nunca incluye los valores recibidos.
- Ni un 400 ni un 500 tiran el proceso: el contenedor sigue en marcha y no se reinicia.
- Si se repite la misma `transaccion_id`, el PDF se sobrescribe. El fichero se
  escribe en un temporal y se renombra, así que nunca se lee un PDF a medias.
- `pdf_uri` es válida tanto en `pdf-generator` como en `n8n`, porque los dos
  montan el volumen en `/data/pdfs`.

## `GET /health`

`200 {"estado": "OK"}` si se puede escribir en `/data/pdfs`; si no, `503`.
Lo usa el `HEALTHCHECK` de la imagen.

## Llamada desde n8n

Nodo **HTTP Request**: `POST http://pdf-generator:8000/generate`, cuerpo JSON
con los campos de arriba. Con `pdf_uri` de la respuesta se actualiza
`transacciones.pdf_uri`.

## Documento (AGNOSTIC-20)

A4 con diseño limpio: logotipo en la cabecera alineado a la derecha
(`pdf-service/app/static/logo.svg`, genérico hasta que en E7 sea configurable
por tenant), Número de Socio, datos del cliente y servicio contratado en el
centro, y en el pie dos huecos para firma (cliente y firma digital o sello de la
empresa) y el texto legal RGPD/LOPDGDD. La fuente DejaVu Sans cubre ñ, tildes y €.

Plantilla: `pdf-service/app/templates/documento.html` y `documento.css`.
